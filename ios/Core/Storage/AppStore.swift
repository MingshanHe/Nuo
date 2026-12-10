import Foundation
import Observation
import NutritionCore

/// 可以同步的记录种类。名字与后端接口里的一致。
enum SyncKind: String, CaseIterable {
    case meals, waters, weights, states, recommendations, feedback, consents
}

/// 本机数据的一次改动。同步层据此知道要上传什么。
enum LocalChange {
    case upsert(SyncKind, UUID)
    case delete(SyncKind, UUID)
    case profile
    /// 本机数据被整个清空。
    case reset
}

/// 界面的数据中枢。内存里的数组是界面的数据来源，每次改动同时写入本机存储。
@MainActor
@Observable
final class AppStore {
    let db = FoodDatabase.seed
    let library = RecipeLibrary.seed
    let advisor = LocalAdvisor()
    let health = HealthKitService()
    private let persistence: Persistence

    /// 同步层在这里登记：本机的每次改动都会通知它。从云端取回的改动不通知。
    @ObservationIgnored var onLocalChange: ((LocalChange) -> Void)?

    private var profileStorage: Profile
    private var settingsStorage: AppSettings
    private var eatOutStorage: EatOutState

    private(set) var meals: [MealEntry]
    private(set) var waters: [WaterEntry]
    private(set) var weights: [WeightEntry]
    private(set) var states: [StateEntry]
    private(set) var recommendations: [RecommendationEntry]
    private(set) var feedback: [FeedbackEntry]
    private(set) var consents: [ConsentEntry]

    init(persistence: Persistence) {
        self.persistence = persistence
        let snapshot = persistence.load()
        profileStorage = snapshot.profile
        settingsStorage = snapshot.settings
        meals = snapshot.meals.sorted { $0.date < $1.date }
        waters = snapshot.waters.sorted { $0.date < $1.date }
        weights = snapshot.weights.sorted { $0.date < $1.date }
        states = snapshot.states.sorted { $0.date < $1.date }
        recommendations = snapshot.recommendations.sorted { $0.date < $1.date }
        feedback = snapshot.feedback
        consents = snapshot.consents.sorted { $0.date < $1.date }
        eatOutStorage = snapshot.eatOut ?? EatOutState()
    }

    // MARK: 画像与设置

    var profile: Profile {
        get { profileStorage }
        set {
            guard newValue != profileStorage else { return }
            profileStorage = newValue
            persistence.save(profile: newValue)
            onLocalChange?(.profile)
        }
    }

    /// 出去吃的设置、历史和自己的评分。只在手机上。
    var eatOut: EatOutState {
        get { eatOutStorage }
        set {
            guard newValue != eatOutStorage else { return }
            eatOutStorage = newValue
            persistence.save(eatOut: newValue)
        }
    }

    var settings: AppSettings {
        get { settingsStorage }
        set {
            guard newValue != settingsStorage else { return }
            let reminderChanged = newValue.waterReminder != settingsStorage.waterReminder
            settingsStorage = newValue
            persistence.save(settings: newValue)
            if reminderChanged { refreshWaterReminders() }
        }
    }

    func completeOnboarding(with draft: Profile, healthConsent: Bool?) {
        var finished = draft
        finished.onboardingDone = true
        if let healthConsent { setHealthConsent(healthConsent) }
        if !healthConsentGranted { finished.body = BodyInfo() }
        if !finished.goals.isCustom {
            finished.goals = TargetCalculator.goals(goal: finished.goals.goal, body: finished.body)
        }
        profile = finished
        if let kg = finished.body.weightKG, weights.isEmpty {
            addWeight(kg: kg)
        }
    }

    /// 按当前的身体信息和目标重新估算每日目标。
    func recalculateGoals() {
        var updated = profile
        updated.goals = TargetCalculator.goals(goal: updated.goals.goal, body: updated.body)
        profile = updated
    }

    // MARK: AI 数据共享的单独同意

    /// 为空表示还没问过；以最近一条为准。
    var aiConsent: Bool? {
        consents.last { $0.item == ConsentEntry.aiSharing }?.granted
    }

    var aiConsentGranted: Bool { aiConsent == true }

    func setAIConsent(_ granted: Bool) {
        let entry = ConsentEntry(item: ConsentEntry.aiSharing, granted: granted)
        consents.append(entry)
        persistence.insert(consent: entry)
        onLocalChange?(.upsert(.consents, entry.id))
    }

    /// 用户采纳过的推荐次数（开始做或直接记录）。用来决定什么时候请求一次商店评分。
    var adoptedCount: Int {
        feedback.filter { $0.action == .adopted }.count
    }

    // MARK: 健康信息的单独同意

    var healthConsentGranted: Bool {
        consents.last { $0.item == ConsentEntry.healthData }?.granted ?? false
    }

    /// 撤回同意时，同时清除身体信息和状态记录。
    func setHealthConsent(_ granted: Bool) {
        let entry = ConsentEntry(item: ConsentEntry.healthData, granted: granted)
        consents.append(entry)
        persistence.insert(consent: entry)
        onLocalChange?(.upsert(.consents, entry.id))
        guard !granted else { return }
        states.removeAll()
        persistence.deleteAllStates()
        var updated = profile
        updated.body = BodyInfo()
        if !updated.goals.isCustom {
            updated.goals = TargetCalculator.goals(goal: updated.goals.goal, body: updated.body)
        }
        profile = updated
    }

    // MARK: 当下状态

    var todayStates: Set<BodyState> {
        guard healthConsentGranted, let last = states.last, Calendar.current.isDateInToday(last.date) else { return [] }
        return Set(last.states)
    }

    func setTodayStates(_ newStates: Set<BodyState>) {
        guard healthConsentGranted else { return }
        let ordered = BodyState.allCases.filter(newStates.contains)
        let entry = StateEntry(states: ordered)
        states.append(entry)
        persistence.insert(state: entry)
        onLocalChange?(.upsert(.states, entry.id))
    }

    // MARK: 饮食记录

    func save(meal: MealEntry) {
        if let index = meals.firstIndex(where: { $0.id == meal.id }) {
            meals[index] = meal
        } else {
            meals.append(meal)
        }
        meals.sort { $0.date < $1.date }
        persistence.upsert(meal: meal)
        onLocalChange?(.upsert(.meals, meal.id))
        if settings.healthSyncEnabled {
            let nutrients = meal.nutrients(db: db)
            Task { await health.save(mealID: meal.id, date: meal.date, nutrients: nutrients) }
        }
    }

    func delete(meal: MealEntry) {
        meals.removeAll { $0.id == meal.id }
        persistence.delete(mealID: meal.id)
        onLocalChange?(.delete(.meals, meal.id))
        if let photo = meal.photoFile { PhotoStore.delete(photo) }
        if settings.healthSyncEnabled {
            Task { await health.deleteSamples(recordID: meal.id) }
        }
    }

    func isSaved(_ meal: MealEntry) -> Bool {
        meals.contains { $0.id == meal.id }
    }

    /// 按食谱做的菜一键记录。
    @discardableResult
    func logRecipe(_ recipe: Recipe, servings: Double, date: Date = Date()) -> MealEntry {
        let meal = MealEntry.fromRecipe(recipe, servings: servings, mealType: MealType.suggested(at: date), date: date, db: db)
        save(meal: meal)
        return meal
    }

    // MARK: 饮水

    func addWater(ml: Int, drink: DrinkType = .water, date: Date = Date()) {
        let entry = WaterEntry(date: date, ml: ml, drink: drink)
        waters.append(entry)
        waters.sort { $0.date < $1.date }
        persistence.upsert(water: entry)
        onLocalChange?(.upsert(.waters, entry.id))
        if settings.healthSyncEnabled {
            Task { await health.save(water: entry) }
        }
        refreshWaterReminders()
    }

    func delete(water: WaterEntry) {
        waters.removeAll { $0.id == water.id }
        persistence.delete(waterID: water.id)
        onLocalChange?(.delete(.waters, water.id))
        if settings.healthSyncEnabled {
            Task { await health.deleteSamples(recordID: water.id) }
        }
        refreshWaterReminders()
    }

    func refreshWaterReminders() {
        let reminder = settings.waterReminder
        let reached = todaySummary.waterML >= profile.goals.waterTargetML
        Task { await WaterReminderScheduler.reschedule(settings: reminder, reachedGoalToday: reached) }
    }

    // MARK: 体重

    func addWeight(kg: Double, date: Date = Date()) {
        let entry = WeightEntry(date: date, kg: kg)
        weights.append(entry)
        weights.sort { $0.date < $1.date }
        persistence.upsert(weight: entry)
        onLocalChange?(.upsert(.weights, entry.id))
        if healthConsentGranted, Calendar.current.isDateInToday(date) {
            var updated = profile
            updated.body.weightKG = kg
            profile = updated
        }
    }

    func delete(weight: WeightEntry) {
        weights.removeAll { $0.id == weight.id }
        persistence.delete(weightID: weight.id)
        onLocalChange?(.delete(.weights, weight.id))
    }

    /// 从 Apple 健康读体重，替换之前同步来的那些。
    func syncWeightsFromHealth() async -> Int {
        let samples = await health.recentWeights(days: 180)
        guard !samples.isEmpty else { return 0 }
        for old in weights where old.fromHealth {
            persistence.delete(weightID: old.id)
            onLocalChange?(.delete(.weights, old.id))
        }
        weights.removeAll { $0.fromHealth }
        let calendar = Calendar.current
        var added = 0
        for sample in samples {
            // 同一天已有手动记录时，以手动的为准。
            if weights.contains(where: { !$0.fromHealth && calendar.isDate($0.date, inSameDayAs: sample.date) }) { continue }
            let entry = WeightEntry(date: sample.date, kg: sample.kg, fromHealth: true)
            weights.append(entry)
            persistence.upsert(weight: entry)
            onLocalChange?(.upsert(.weights, entry.id))
            added += 1
        }
        weights.sort { $0.date < $1.date }
        return added
    }

    // MARK: 汇总

    func summary(for day: Date) -> DaySummary {
        Summaries.summary(for: day, meals: meals, waters: waters, db: db)
    }

    var todaySummary: DaySummary { summary(for: Date()) }

    func summaries(days: Int, endingAt end: Date = Date()) -> [DaySummary] {
        Summaries.summaries(endingAt: end, count: days, meals: meals, waters: waters, db: db)
    }

    func meals(on day: Date) -> [MealEntry] {
        meals.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }

    func waters(on day: Date) -> [WaterEntry] {
        waters.filter { Calendar.current.isDate($0.date, inSameDayAs: day) }
    }

    func meals(inLast days: Int) -> [MealEntry] {
        guard let start = Calendar.current.date(byAdding: .day, value: -(days - 1), to: Calendar.current.startOfDay(for: Date())) else { return [] }
        return meals.filter { $0.date >= start }
    }

    func weeklyReview() -> [String] {
        WeeklyReviewer.review(days: summaries(days: 7), goals: profile.goals, hideCalories: settings.hideCalories,
                              constraints: profile.constraints, db: db)
    }

    // MARK: 今天吃什么

    /// 最近三天做过的食谱，推荐时避开。
    var recentRecipeIDs: Set<String> {
        let cutoff = Date().addingTimeInterval(-3 * 86_400)
        return Set(meals.filter { $0.date >= cutoff }.compactMap(\.recipeID))
    }

    var latestRecommendationToday: RecommendationEntry? {
        guard let last = recommendations.last, Calendar.current.isDateInToday(last.date) else { return nil }
        return last
    }

    func decide(mealType: MealType, minutesAvailable: Int?, maxSpicy: Int?, excluded: Set<String>) -> RecommendationEntry {
        let context = DecideContext(
            profile: profile, states: todayStates, mealType: mealType,
            minutesAvailable: minutesAvailable, maxSpicy: maxSpicy,
            eatenToday: todaySummary.intake, recentRecipeIDs: recentRecipeIDs,
            excludedRecipeIDs: excluded, now: Date()
        )
        let entry = RecommendationEntry(mealType: mealType, candidates: advisor.decide(context), engine: LocalAdvisor.engineName)
        if !entry.candidates.isEmpty {
            recommendations.append(entry)
            persistence.insert(recommendation: entry)
            onLocalChange?(.upsert(.recommendations, entry.id))
        }
        return entry
    }

    func violations(for recipe: Recipe) -> [Violation] {
        ConstraintChecker.violations(recipe: recipe, constraints: profile.constraints, db: db)
    }

    func record(_ action: FeedbackAction, recipeID: String, recommendationID: UUID? = nil, reason: String? = nil) {
        let entry = FeedbackEntry(recommendationID: recommendationID, recipeID: recipeID, action: action, reason: reason)
        feedback.append(entry)
        persistence.insert(feedback: entry)
        onLocalChange?(.upsert(.feedback, entry.id))
        var updated = profile
        switch action {
        case .liked:
            updated.taste.likedRecipeIDs.insert(recipeID)
            updated.taste.dislikedRecipeIDs.remove(recipeID)
        case .disliked:
            updated.taste.dislikedRecipeIDs.insert(recipeID)
            updated.taste.likedRecipeIDs.remove(recipeID)
        case .adopted, .skipped:
            break
        }
        profile = updated
    }

    // MARK: 导出与删除

    func exportData() -> Data {
        let snapshot = StoreSnapshot(profile: profile, settings: settings, meals: meals, waters: waters, weights: weights,
                                     states: states, recommendations: recommendations, feedback: feedback, consents: consents,
                                     eatOut: eatOut)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(snapshot)) ?? Data()
    }

    /// 删除本机的全部数据，回到首次启动的状态。
    func deleteAllData() {
        persistence.deleteAll()
        PhotoStore.deleteAll()
        let fresh = StoreSnapshot()
        meals = []
        waters = []
        weights = []
        states = []
        recommendations = []
        feedback = []
        consents = []
        settingsStorage = fresh.settings
        profileStorage = fresh.profile
        eatOutStorage = EatOutState()
        persistence.save(settings: fresh.settings)
        refreshWaterReminders()
        onLocalChange?(.reset)
    }

    // MARK: 云同步

    /// 后端给出的推荐。云端已经有这条记录，不用再上传。
    func adopt(recommendation entry: RecommendationEntry) {
        guard !entry.candidates.isEmpty, !recommendations.contains(where: { $0.id == entry.id }) else { return }
        recommendations.append(entry)
        recommendations.sort { $0.date < $1.date }
        persistence.insert(recommendation: entry)
    }

    /// 写入从云端取回的改动。这些改动不再通知同步层。
    func applyRemote(_ changes: ChangeSet, profile remoteProfile: Profile?) {
        // 同意记录先处理：它决定健康信息能不能留。
        for change in changes.consents {
            guard !change.deleted, let value = change.value, !consents.contains(where: { $0.id == value.id }) else { continue }
            consents.append(value)
            persistence.insert(consent: value)
        }
        consents.sort { $0.date < $1.date }

        for change in changes.meals {
            let existing = meals.first { $0.id == change.id }
            if !change.deleted, var value = change.value {
                // 照片只在拍下它的那台设备上。
                value.photoFile = existing?.photoFile
                meals.removeAll { $0.id == value.id }
                meals.append(value)
                persistence.upsert(meal: value)
            } else if let existing {
                meals.removeAll { $0.id == existing.id }
                persistence.delete(mealID: existing.id)
                if let photo = existing.photoFile { PhotoStore.delete(photo) }
            }
        }
        meals.sort { $0.date < $1.date }

        for change in changes.waters {
            let known = waters.contains { $0.id == change.id }
            if !change.deleted, let value = change.value {
                waters.removeAll { $0.id == value.id }
                waters.append(value)
                persistence.upsert(water: value)
            } else if known {
                waters.removeAll { $0.id == change.id }
                persistence.delete(waterID: change.id)
            }
        }
        waters.sort { $0.date < $1.date }

        for change in changes.weights {
            let known = weights.contains { $0.id == change.id }
            if !change.deleted, let value = change.value {
                weights.removeAll { $0.id == value.id }
                weights.append(value)
                persistence.upsert(weight: value)
            } else if known {
                weights.removeAll { $0.id == change.id }
                persistence.delete(weightID: change.id)
            }
        }
        weights.sort { $0.date < $1.date }

        if healthConsentGranted {
            for change in changes.states {
                guard !change.deleted, let value = change.value, !states.contains(where: { $0.id == value.id }) else { continue }
                states.append(value)
                persistence.insert(state: value)
            }
            states.sort { $0.date < $1.date }
        } else if !states.isEmpty || profileStorage.body != BodyInfo() {
            // 在另一台设备上撤回了同意：这里的身体信息和状态记录也清掉。
            states.removeAll()
            persistence.deleteAllStates()
            profileStorage.body = BodyInfo()
            persistence.save(profile: profileStorage)
        }

        for change in changes.recommendations {
            guard !change.deleted, let value = change.value, !recommendations.contains(where: { $0.id == value.id }) else { continue }
            recommendations.append(value)
            persistence.insert(recommendation: value)
        }
        recommendations.sort { $0.date < $1.date }

        for change in changes.feedback {
            guard !change.deleted, let value = change.value, !feedback.contains(where: { $0.id == value.id }) else { continue }
            feedback.append(value)
            persistence.insert(feedback: value)
        }

        if var remote = remoteProfile {
            if !healthConsentGranted {
                remote.body = BodyInfo()
            } else if remote.body == BodyInfo() {
                // 云端当时还没有单独同意，没有保存身体信息：保留本机的。
                remote.body = profileStorage.body
            }
            if remote != profileStorage {
                profileStorage = remote
                persistence.save(profile: remote)
            }
        }
        refreshWaterReminders()
    }
}
