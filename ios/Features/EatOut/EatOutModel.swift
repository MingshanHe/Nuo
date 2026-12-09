import CoreLocation
import Foundation
import MapKit
import NutritionCore
import Observation

/// 出去吃的一次会话：找店、排序、取评分、补理由、换掉某家。
@MainActor
@Observable
final class EatOutModel {
    enum Phase: Equatable {
        case idle
        case locating
        case searching
        case done
    }

    var phase: Phase = .idle
    var cards: [EatOutCard] = []
    var error: PlaceSearchError?
    /// 这一次没用 Google 的原因（超过上限等），列表顶部说明。
    var fallbackNotice: String?
    var origin: SearchOrigin?
    var aiReasons = false
    var googleRemaining: Int?

    @ObservationIgnored private var ranked: [EatOutCard] = []
    @ObservationIgnored private(set) var appleItems: [String: MKMapItem] = [:]
    @ObservationIgnored private var excluded: Set<String> = []
    /// 同一次打开期间，位置没怎么变、范围没变，就不重复请求 Google。
    @ObservationIgnored private var googleCache: (origin: CLLocation, radius: Double, result: PlaceSearchResult)?
    @ObservationIgnored private var task: Task<Void, Never>?

    let advisor = EatOutAdvisor()

    func cancel() {
        task?.cancel()
        task = nil
    }

    func reset() {
        cancel()
        phase = .idle
        cards = []
        ranked = []
        error = nil
        fallbackNotice = nil
        excluded = []
        aiReasons = false
    }

    func context(store: AppStore, mealType: MealType) -> EatOutContext {
        let state = store.eatOut
        var ratings: [String: PlaceRatingSummary] = [:]
        for rating in state.ratings.values where rating.source == state.source {
            ratings[rating.placeID] = PlaceRatingSummary(myStars: rating.stars)
        }
        return EatOutContext(profile: store.profile, mealType: mealType, eatenToday: store.todaySummary.intake,
                             radiusMeters: state.radiusMeters, history: state.history, ratings: ratings,
                             excludedPlaceIDs: excluded, hideCalories: store.settings.hideCalories)
    }

    /// manualQuery 不为空时用手动输入的地点，不取定位。
    func search(store: AppStore, backend: Backend, mealType: MealType, manualQuery: String?) {
        cancel()
        error = nil
        fallbackNotice = nil
        cards = []
        ranked = []
        excluded = []
        aiReasons = false
        task = Task {
            do {
                let origin = try await resolveOrigin(manualQuery: manualQuery)
                self.origin = origin
                phase = .searching
                try await run(store: store, backend: backend, mealType: mealType, origin: origin)
            } catch is CancellationError {
                phase = .idle
            } catch let failure as PlaceSearchError {
                error = failure
                phase = .done
            } catch {
                self.error = .network((error as? APIError)?.message ?? "这次没找到店，请稍后再试。")
                phase = .done
            }
        }
    }

    private func resolveOrigin(manualQuery: String?) async throws -> SearchOrigin {
        if let query = manualQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            phase = .searching
            return try await LocationProvider.geocode(query, near: origin?.coordinate)
        }
        phase = .locating
        let location = try await LocationProvider.current()
        return SearchOrigin(coordinate: location.coordinate, label: nil)
    }

    private func run(store: AppStore, backend: Backend, mealType: MealType, origin: SearchOrigin) async throws {
        let state = store.eatOut
        let radius = state.radiusMeters
        let ctx = context(store: store, mealType: mealType)
        let cuisines = advisor.chooseCuisines(ctx)
        var result: PlaceSearchResult
        var source = state.usesGoogle && backend.googlePlacesAvailable ? PlaceSource.google : .apple
        if state.usesGoogle && !backend.googlePlacesAvailable {
            fallbackNotice = backend.isEnabled ? "Google 地图找店暂时不可用，这次用苹果地图。" : "没有连上服务器，这次用苹果地图。"
        }
        if source == .google, let client = backend.client {
            do {
                if let cache = googleCache, cache.radius == radius, cache.origin.distance(from: origin.location) < 300 {
                    result = cache.result
                } else {
                    result = try await PlaceFinder.google(origin: origin, radius: radius, cuisines: cuisines,
                                                          guide: advisor.guide, client: client)
                    googleCache = (origin.location, radius, result)
                }
                googleRemaining = result.googleRemaining
            } catch let failure as PlaceSearchError {
                guard case .googleUnavailable(let reason) = failure else { throw failure }
                fallbackNotice = reason
                source = .apple
                result = await PlaceFinder.apple(origin: origin, radius: radius, cuisines: cuisines)
            }
        } else {
            result = await PlaceFinder.apple(origin: origin, radius: radius, cuisines: cuisines)
        }
        try Task.checkCancellation()
        appleItems = result.appleItems
        var rankCtx = ctx
        // 自己和其他用户的评分。连不上服务器时只用手机上自己的。
        if let client = backend.client, !result.places.isEmpty {
            let ids = Array(result.places.map(\.placeID).prefix(60))
            if let lookup = try? await client.lookupRatings(source: source, placeIDs: ids) {
                for rating in lookup.ratings {
                    var summary = rankCtx.ratings[rating.placeID] ?? PlaceRatingSummary()
                    if summary.myStars == nil { summary.myStars = rating.mine?.stars }
                    summary.communityAverage = rating.community?.average
                    summary.communityCount = rating.community?.count ?? 0
                    rankCtx.ratings[rating.placeID] = summary
                }
            }
        }
        try Task.checkCancellation()
        ratings = rankCtx.ratings
        ranked = advisor.rank(result.places, rankCtx, count: 12)
        cards = Array(ranked.prefix(5))
        phase = .done
        if cards.isEmpty {
            error = .noResults
            return
        }
        await fillReasons(store: store, backend: backend, mealType: mealType)
    }

    /// 店铺编号 → 评分，卡片上显示。
    var ratings: [String: PlaceRatingSummary] = [:]

    /// 模型写的理由。只发菜系、距离和菜式编号。没连上或次数用完时保留规则写的理由。
    private func fillReasons(store: AppStore, backend: Backend, mealType: MealType) async {
        if let family = backend.family {
            // 家用版：手机直接请模型写，只发菜系、距离和菜式，不发位置和店名。
            let asked = cards
            let reasons = await family.eatOutReasons(cards: asked, mealType: mealType)
            guard !Task.isCancelled else { return }
            for card in asked {
                guard let reason = reasons[card.id], let position = cards.firstIndex(where: { $0.id == card.id }) else { continue }
                cards[position].reason = reason
                cards[position].aiReason = true
            }
            aiReasons = cards.contains { $0.aiReason }
            return
        }
        guard backend.canDecide, let client = backend.client, !cards.isEmpty else { return }
        let keyed = Array(cards.enumerated())
        let body = EatOutReasonsBody(
            mealType: mealType,
            places: keyed.map { index, card in
                .init(key: "p\(index)", cuisine: card.cuisine.id, distanceMeters: Int(card.place.distanceMeters),
                      dishIDs: card.dishes.map(\.id))
            },
            tzOffsetMinutes: TimeZone.current.secondsFromGMT() / 60)
        guard let response = try? await client.eatOutReasons(body), !Task.isCancelled else { return }
        for (index, card) in keyed {
            guard let reason = response.reasons["p\(index)"],
                  let position = cards.firstIndex(where: { $0.id == card.id }) else { continue }
            cards[position].reason = reason
            cards[position].aiReason = true
        }
        aiReasons = cards.contains { $0.aiReason }
    }

    /// 换掉一家：原因进入历史，影响之后的排序；空出来的位置由排在后面的店补上。
    func replace(_ card: EatOutCard, reason: EatOutRerollReason, store: AppStore) {
        var state = store.eatOut
        state.history.record(reason, place: card.place)
        store.eatOut = state
        excluded.insert(card.place.placeID)
        let shown = Set(cards.map(\.id))
        cards.removeAll { $0.id == card.id || (reason == .notThisCuisine && $0.cuisine.id == card.cuisine.id) }
        let remaining = ranked.filter { candidate in
            !shown.contains(candidate.id) && !excluded.contains(candidate.place.placeID)
                && !(reason == .notThisCuisine && candidate.cuisine.id == card.cuisine.id)
                && !(reason == .tooFar && candidate.place.distanceMeters >= card.place.distanceMeters)
        }
        for candidate in remaining where cards.count < 5 {
            cards.append(candidate)
        }
        if cards.isEmpty { error = .noResults }
    }

    /// 就去这家：记下来，下次打开应用时问“吃得怎么样”。
    func choose(_ card: EatOutCard, mealType: MealType, store: AppStore) {
        var state = store.eatOut
        state.history.recordVisit(cuisine: card.cuisine.id)
        state.pendingVisit = PendingVisit(source: card.place.source, placeID: card.place.placeID,
                                          appleName: card.place.source == .apple ? card.place.name : nil,
                                          cuisineID: card.cuisine.id, dishIDs: card.dishes.map(\.id),
                                          mealType: mealType, date: Date())
        store.eatOut = state
    }
}
