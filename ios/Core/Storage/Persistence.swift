import Foundation
import NutritionCore

struct WaterReminderSettings: Codable, Equatable {
    var enabled = false
    var startHour = 9
    var endHour = 21
    var intervalMinutes = 120
}

struct AppSettings: Codable, Equatable {
    /// 不显示热量数字的模式，面向不适合盯着数字的用户。
    var hideCalories = false
    var healthSyncEnabled = false
    var waterReminder = WaterReminderSettings()
    var cupML = 250
    var bottleML = 500
    /// 游客模式下本机生成的匿名标识；登录时用来把本机数据并入账户。
    var guestID = UUID().uuidString
    /// 拍照后要不要自动上传识别。还没问过用户时为空。
    var photoRecognition: Bool?
    /// 已经请求过一次商店评分。可选，旧数据里没有这一项。
    var reviewRequested: Bool?
}

/// 本机保存的全部数据，也用于导出。
struct StoreSnapshot: Codable {
    var profile = Profile()
    var settings = AppSettings()
    var meals: [MealEntry] = []
    var waters: [WaterEntry] = []
    var weights: [WeightEntry] = []
    var states: [StateEntry] = []
    var recommendations: [RecommendationEntry] = []
    var feedback: [FeedbackEntry] = []
    var consents: [ConsentEntry] = []
    /// 出去吃的设置、历史和自己的评分。
    var eatOut: EatOutState?
}

/// 本地存储的接口。记录先写入本机；接入后端后再由同步层上传。
@MainActor
protocol Persistence: AnyObject {
    func load() -> StoreSnapshot
    func save(profile: Profile)
    func save(settings: AppSettings)
    func save(eatOut: EatOutState)
    func upsert(meal: MealEntry)
    func delete(mealID: UUID)
    func upsert(water: WaterEntry)
    func delete(waterID: UUID)
    func upsert(weight: WeightEntry)
    func delete(weightID: UUID)
    func insert(state: StateEntry)
    func deleteAllStates()
    func insert(recommendation: RecommendationEntry)
    func insert(feedback: FeedbackEntry)
    func insert(consent: ConsentEntry)
    func deleteAll()
}

/// 只在内存里的存储，用于界面测试和演示。
@MainActor
final class InMemoryPersistence: Persistence {
    private var snapshot = StoreSnapshot()

    func load() -> StoreSnapshot { snapshot }
    func save(profile: Profile) { snapshot.profile = profile }
    func save(settings: AppSettings) { snapshot.settings = settings }
    func save(eatOut: EatOutState) { snapshot.eatOut = eatOut }

    func upsert(meal: MealEntry) {
        snapshot.meals.removeAll { $0.id == meal.id }
        snapshot.meals.append(meal)
    }

    func delete(mealID: UUID) { snapshot.meals.removeAll { $0.id == mealID } }

    func upsert(water: WaterEntry) {
        snapshot.waters.removeAll { $0.id == water.id }
        snapshot.waters.append(water)
    }

    func delete(waterID: UUID) { snapshot.waters.removeAll { $0.id == waterID } }

    func upsert(weight: WeightEntry) {
        snapshot.weights.removeAll { $0.id == weight.id }
        snapshot.weights.append(weight)
    }

    func delete(weightID: UUID) { snapshot.weights.removeAll { $0.id == weightID } }
    func insert(state: StateEntry) { snapshot.states.append(state) }
    func deleteAllStates() { snapshot.states.removeAll() }
    func insert(recommendation: RecommendationEntry) { snapshot.recommendations.append(recommendation) }
    func insert(feedback: FeedbackEntry) { snapshot.feedback.append(feedback) }
    func insert(consent: ConsentEntry) { snapshot.consents.append(consent) }
    func deleteAll() { snapshot = StoreSnapshot() }
}
