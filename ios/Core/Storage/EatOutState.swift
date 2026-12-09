import Foundation
import NutritionCore

/// 自己给一家店的评分，存在手机上。上传与否由用户选。
struct LocalPlaceRating: Codable, Equatable {
    var source: PlaceSource
    var placeID: String
    var stars: Int
    var tags: [PlaceRatingTag]
    var cuisineID: String
    var date: Date
    /// 已经传到服务器。
    var shared: Bool
}

/// 点过“就去这家”、还没评分的一次。下次打开应用时问“吃得怎么样”。
struct PendingVisit: Codable, Equatable {
    var source: PlaceSource
    var placeID: String
    /// 只有苹果地图的店名留在手机上；Google 的店名按条款不保存，用菜系称呼。
    var appleName: String?
    var cuisineID: String
    var dishIDs: [String]
    var mealType: MealType
    var date: Date
}

/// 出去吃的设置和历史。单独存一份，读不出来时回到默认值，不影响别的数据。
struct EatOutState: Codable, Equatable {
    var source: PlaceSource = .apple
    /// 是否同意把（取整后的）位置发给 Google。为空表示还没问过；撤回后为 false。
    var googleConsent: Bool?
    var googleConsentDate: Date?
    /// 评分是否上传、和其他用户共享。为空表示还没问过。
    var shareRatings: Bool?
    var radiusMeters: Double = 800
    var history = EatOutHistory()
    /// 来源:店铺编号 → 评分。
    var ratings: [String: LocalPlaceRating] = [:]
    var pendingVisit: PendingVisit?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = (try? c.decodeIfPresent(PlaceSource.self, forKey: .source)) ?? .apple
        googleConsent = try? c.decodeIfPresent(Bool.self, forKey: .googleConsent)
        googleConsentDate = try? c.decodeIfPresent(Date.self, forKey: .googleConsentDate)
        shareRatings = try? c.decodeIfPresent(Bool.self, forKey: .shareRatings)
        radiusMeters = (try? c.decodeIfPresent(Double.self, forKey: .radiusMeters)) ?? 800
        history = (try? c.decodeIfPresent(EatOutHistory.self, forKey: .history)) ?? EatOutHistory()
        ratings = (try? c.decodeIfPresent([String: LocalPlaceRating].self, forKey: .ratings)) ?? [:]
        pendingVisit = try? c.decodeIfPresent(PendingVisit.self, forKey: .pendingVisit)
    }

    var usesGoogle: Bool { source == .google && googleConsent == true }

    func rating(_ source: PlaceSource, _ placeID: String) -> LocalPlaceRating? {
        ratings[EatOutHistory.placeKey(source, placeID)]
    }
}

extension PendingVisit: Identifiable {
    var id: String { "\(source.rawValue):\(placeID):\(date.timeIntervalSince1970)" }
}
