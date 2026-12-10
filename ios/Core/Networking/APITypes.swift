import Foundation
import NutritionCore

/// 后端返回的错误。message 可以直接给用户看。
struct APIError: LocalizedError, Equatable {
    var status: Int
    var code: String?
    var message: String

    var errorDescription: String? { message }

    static let offline = APIError(status: 0, code: "offline", message: "连不上服务器，请检查网络后再试。")
    static let signedOut = APIError(status: 401, code: "signed_out", message: "登录已失效，请重新登录。")
    static let noAIConsent = APIError(status: 0, code: "ai_consent", message: "没有同意使用 AI 功能。可以在“我 › 隐私与数据”里打开。")

    var isQuotaExceeded: Bool { status == 429 }
}

/// 后端签发的令牌。只存在钥匙串里。
struct AuthTokens: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresIn: Int
    var userID: String
    var plan: String
    var isGuest: Bool
}

/// App 启动时从后端取的配置：功能开关和限额。
struct ServerConfig: Codable, Equatable {
    struct Features: Codable, Equatable {
        var decide: Bool
        var cookQA: Bool
        var photo: Bool
        var weeklyReview: Bool
        /// 服务端配置了 Google 地图的密钥。旧后端没有这一项。
        var googlePlaces: Bool?
        /// 服务端可以确认 App Store 的订阅。旧后端没有这一项。
        var subscriptions: Bool?
    }

    var region: String
    var plan: String
    var features: Features
    /// 订阅（Nuo Pro）有效时为真，到期时间在 paidUntil。plan 仍是账户类型。旧后端没有这两项。
    var subscribed: Bool?
    var paidUntil: Date?
    var dailyLimit: Int
    var usedToday: Int
    var authProviders: [String]
    var consentVersion: String
    /// 后端在用内置的演示模型时为真，界面上要如实标注。
    var demoModels: Bool
    /// 最低可用版本。当前 App 低于它时挡住界面、提示更新。旧后端没有这一项。
    var minAppVersion: String?
    /// 提示更新时打开的地址。
    var appStoreURL: String?
}

// MARK: - 订阅

struct VerifyPurchaseBody: Encodable, Sendable {
    var signedTransaction: String
}

struct SubscriptionStatus: Decodable, Sendable {
    var plan: String
    var paidUntil: Date?
    var productID: String?
    var dailyLimit: Int
}

// MARK: - 今天吃什么

struct DecideBody: Encodable, Sendable {
    var mealType: MealType
    var minutesAvailable: Int?
    var maxSpicy: Int?
    var states: [BodyState]?
    var excludedRecipeIDs: [String]
    var rerollReason: String?
    var tzOffsetMinutes: Int
}

struct DecideDone: Decodable, Sendable {
    var recommendationID: UUID
    var date: Date
    var mealType: MealType
    var engine: String
    var aiGenerated: Bool
    /// 今天的模型请求次数用完了，这一次由规则给出。
    var limited: Bool
}

enum DecideEvent: Sendable {
    case status(String)
    case candidate(Candidate)
    case done(DecideDone)
}

// MARK: - 做菜问答、拍照识别、每周回顾

struct CookAskBody: Encodable {
    var recipeID: String
    var stepIndex: Int
    var servings: Double
    var question: String
}

struct CookAnswer: Decodable, Equatable {
    var answer: String
    var engine: String
    var aiGenerated: Bool
}

/// 拍照识别返回的待确认卡片。
struct PhotoDraft: Decodable {
    struct Option: Decodable, Hashable {
        var foodID: String
        var name: String
    }

    struct Item: Decodable, Identifiable {
        var id = UUID()
        /// 模型给出的名称。
        var name: String
        /// 对到成分表上的食物；对不上时为空，由用户来选。
        var foodID: String?
        var foodName: String?
        var grams: Double
        var method: CookingMethod
        var oilLevel: OilLevel
        var confidence: Double
        var alternatives: [Option]
        var warning: String?

        private enum CodingKeys: String, CodingKey {
            case name, foodID, foodName, grams, method, oilLevel, confidence, alternatives, warning
        }
    }

    var isFood: Bool
    var items: [Item]
    var engine: String
    var aiGenerated: Bool
}

struct WeeklyReview: Decodable, Equatable {
    var sentences: [String]
    var engine: String
    var aiGenerated: Bool
}

// MARK: - 同步

/// 一条变更。deleted 为真时没有 value。
struct Change<Value: Codable>: Codable {
    var id: UUID
    var updatedAt: Date
    var deleted: Bool
    var value: Value?
}

struct ChangeSet: Codable {
    var meals: [Change<MealEntry>] = []
    var waters: [Change<WaterEntry>] = []
    var weights: [Change<WeightEntry>] = []
    var states: [Change<StateEntry>] = []
    var recommendations: [Change<RecommendationEntry>] = []
    var feedback: [Change<FeedbackEntry>] = []
    var consents: [Change<ConsentEntry>] = []

    var isEmpty: Bool {
        meals.isEmpty && waters.isEmpty && weights.isEmpty && states.isEmpty && recommendations.isEmpty
            && feedback.isEmpty && consents.isEmpty
    }
}

struct ProfileEnvelope: Codable {
    var value: Profile
    var updatedAt: Date
}

struct SyncRequest: Encodable {
    var since: Int
    var changes: ChangeSet
    var profile: ProfileEnvelope?
}

struct SyncResponse: Decodable {
    var cursor: Int
    var changes: ChangeSet
    var profile: ProfileEnvelope?
    var more: Bool
}

// MARK: - 出去吃

/// Google 找店。位置在手机上先取整到约 100 米。
struct NearbyBody: Encodable, Sendable {
    var latitude: Double
    var longitude: Double
    var radiusMeters: Double
    var includedTypes: [String]
    var language = "zh-CN"
}

struct GooglePlace: Decodable, Sendable {
    var placeID: String
    var name: String
    var types: [String]
    var primaryType: String?
    var latitude: Double
    var longitude: Double
    var rating: Double?
    var ratingCount: Int?
    var priceLevel: Int?
    var openNow: Bool?
    var mapsURL: String?
    var address: String?
}

struct NearbyResult: Decodable, Sendable {
    var places: [GooglePlace]
    var remainingToday: Int
}

struct RatingLookupBody: Encodable, Sendable {
    var source: String
    var placeIDs: [String]
}

struct RemoteRating: Decodable, Sendable {
    struct Mine: Decodable, Sendable {
        var stars: Int
        var tags: [String]
    }
    struct Community: Decodable, Sendable {
        var average: Double
        var count: Int
        var tagShares: [String: Double]
    }
    var placeID: String
    var mine: Mine?
    var community: Community?
}

struct RatingLookupResult: Decodable, Sendable {
    var ratings: [RemoteRating]
    var minCount: Int
}

struct RatingBody: Encodable, Sendable {
    var stars: Int
    var tags: [String]
}

struct PlaceReportBody: Encodable, Sendable {
    var source: String
    var placeID: String
    var reason: String
}

/// 写理由时只发菜系、距离和菜式编号，不发店名和坐标。
struct EatOutReasonsBody: Encodable, Sendable {
    struct Place: Encodable, Sendable {
        var key: String
        var cuisine: String
        var distanceMeters: Int
        var dishIDs: [String]
    }
    var mealType: MealType
    var places: [Place]
    var tzOffsetMinutes: Int
}

struct EatOutReasons: Decodable, Sendable {
    var reasons: [String: String]
    var engine: String
    var aiGenerated: Bool
}

// MARK: - 意见反馈

struct FeedbackBody: Encodable, Sendable {
    var text: String
    var appVersion: String
}
