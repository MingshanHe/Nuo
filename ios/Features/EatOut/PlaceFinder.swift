import CoreLocation
import Foundation
import MapKit
import NutritionCore

/// 找店时的问题，每种都有可走的路。
enum PlaceSearchError: Error, Equatable {
    /// 没给位置权限：手动输入一个地点。
    case locationDenied
    /// 只给了模糊位置：精度不够找步行范围内的店。
    case approximateLocation
    case locationUnavailable
    case noResults
    /// Google 不能用（超过上限、没配置、出错），改用苹果地图。原因给用户看。
    case googleUnavailable(String)
    case network(String)

    var message: String {
        switch self {
        case .locationDenied: return "没有位置权限。可以在下面输入一个地点，或者到系统设置里允许“使用 App 期间”访问位置。"
        case .approximateLocation: return "现在只有模糊位置，误差可能有几公里，找不准附近的店。可以在系统设置里打开“精确位置”，或者输入一个地点。"
        case .locationUnavailable: return "暂时拿不到位置，请稍后再试，或者输入一个地点。"
        case .noResults: return "这个范围里没找到合适的店。可以把范围放大，或者换一个地点。"
        case .googleUnavailable(let reason): return reason
        case .network(let reason): return reason
        }
    }
}

/// 找店时用的位置。手动输入的地点没有定位精度的问题。
struct SearchOrigin: Equatable {
    var coordinate: CLLocationCoordinate2D
    var label: String?

    static func == (a: SearchOrigin, b: SearchOrigin) -> Bool {
        a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude && a.label == b.label
    }

    var location: CLLocation { CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude) }
}

/// 只在找店时取一次位置，“使用 App 期间”的权限，不做后台定位。
@MainActor
enum LocationProvider {
    static func current() async throws -> CLLocation {
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        let manager = CLLocationManager()
        return try await withThrowingTaskGroup(of: CLLocation.self) { group in
            group.addTask {
                for try await update in CLLocationUpdate.liveUpdates() {
                    if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
                        throw PlaceSearchError.locationDenied
                    }
                    if let location = update.location {
                        return location
                    }
                }
                throw PlaceSearchError.locationUnavailable
            }
            group.addTask {
                try await Task.sleep(for: .seconds(12))
                throw PlaceSearchError.locationUnavailable
            }
            defer { group.cancelAll() }
            guard let location = try await group.next() else { throw PlaceSearchError.locationUnavailable }
            if manager.accuracyAuthorization == .reducedAccuracy || location.horizontalAccuracy > 1_000 {
                throw PlaceSearchError.approximateLocation
            }
            return location
        }
    }

    /// 手动输入的地点。在手机上用苹果地图查，不经过我们的服务器。
    static func geocode(_ query: String, near: CLLocationCoordinate2D?) async throws -> SearchOrigin {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.address, .pointOfInterest]
        if let near {
            request.region = MKCoordinateRegion(center: near, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else { throw PlaceSearchError.noResults }
        return SearchOrigin(coordinate: item.placemark.coordinate, label: item.name ?? query)
    }
}

/// 一次找店的结果。苹果地图的店保留系统的店铺对象，用来打开店铺卡片和导航。
struct PlaceSearchResult {
    var places: [NearbyPlace]
    var appleItems: [String: MKMapItem] = [:]
    /// 今天还能用 Google 找几次。
    var googleRemaining: Int?
}

@MainActor
enum PlaceFinder {
    /// 苹果地图：每个菜系搜一次，合并去重。位置只在手机和苹果之间。
    static func apple(origin: SearchOrigin, radius: Double, cuisines: [GuideCuisine]) async -> PlaceSearchResult {
        var places: [NearbyPlace] = []
        var items: [String: MKMapItem] = [:]
        let region = MKCoordinateRegion(center: origin.coordinate, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        await withTaskGroup(of: (GuideCuisine, [MKMapItem]).self) { group in
            for cuisine in cuisines {
                group.addTask { @MainActor in
                    let request = MKLocalSearch.Request()
                    request.naturalLanguageQuery = cuisine.appleQuery
                    request.region = region
                    request.resultTypes = .pointOfInterest
                    request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.restaurant, .cafe, .bakery, .foodMarket])
                    let response = try? await MKLocalSearch(request: request).start()
                    return (cuisine, response?.mapItems ?? [])
                }
            }
            for await (cuisine, found) in group {
                for item in found {
                    guard let id = item.identifier?.rawValue, items[id] == nil else { continue }
                    let coordinate = item.placemark.coordinate
                    let distance = origin.location.distance(from: CLLocation(latitude: coordinate.latitude,
                                                                             longitude: coordinate.longitude))
                    guard distance <= radius * 1.25 else { continue }
                    items[id] = item
                    places.append(NearbyPlace(placeID: id, source: .apple, name: item.name ?? cuisine.name,
                                              cuisineID: cuisine.id, distanceMeters: distance,
                                              latitude: coordinate.latitude, longitude: coordinate.longitude,
                                              address: item.placemark.thoroughfare))
                }
            }
        }
        return PlaceSearchResult(places: places, appleItems: items)
    }

    /// Google 地图：位置先取整到约 100 米，经后端请求一次。结果不保存。
    static func google(origin: SearchOrigin, radius: Double, cuisines: [GuideCuisine], guide: DishGuide,
                       client: APIClient) async throws -> PlaceSearchResult {
        var types = cuisines.flatMap(\.googleTypes)
        if cuisines.contains(where: { $0.googleTypes.isEmpty }) { types.append("chinese_restaurant") }
        let unique = Array(NSOrderedSet(array: types).array.compactMap { $0 as? String }.prefix(20))
        let body = NearbyBody(latitude: (origin.coordinate.latitude * 1000).rounded() / 1000,
                              longitude: (origin.coordinate.longitude * 1000).rounded() / 1000,
                              radiusMeters: min(max(radius, 100), 5000), includedTypes: unique)
        let result: NearbyResult
        do {
            result = try await client.nearbyGoogle(body)
        } catch let error as APIError {
            if error.code?.hasPrefix("places_") == true || error.status == 429 || error.status == 503 {
                throw PlaceSearchError.googleUnavailable(error.message)
            }
            throw PlaceSearchError.network(error.message)
        }
        let places = result.places.compactMap { raw -> NearbyPlace? in
            guard let cuisine = guide.classify(name: raw.name, types: raw.types) else { return nil }
            let distance = origin.location.distance(from: CLLocation(latitude: raw.latitude, longitude: raw.longitude))
            return NearbyPlace(placeID: raw.placeID, source: .google, name: raw.name, cuisineID: cuisine.id,
                               distanceMeters: distance, latitude: raw.latitude, longitude: raw.longitude,
                               address: raw.address, rating: raw.rating, ratingCount: raw.ratingCount,
                               priceLevel: raw.priceLevel, openNow: raw.openNow,
                               mapsURL: raw.mapsURL.flatMap { URL(string: $0) })
        }
        return PlaceSearchResult(places: places, googleRemaining: result.remainingToday)
    }

    /// Google 地图的导航链接。装了 Google 地图时由它打开，没装时用浏览器。
    static func googleDirections(_ place: NearbyPlace) -> URL? {
        var components = URLComponents(string: "https://www.google.com/maps/dir/")
        components?.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "destination", value: "\(place.latitude),\(place.longitude)"),
            URLQueryItem(name: "destination_place_id", value: place.placeID),
            URLQueryItem(name: "travelmode", value: "walking"),
        ]
        return components?.url
    }
}
