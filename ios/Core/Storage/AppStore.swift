import Foundation
import Observation
import NutritionCore

/// 界面的数据中枢。内存里的数组是界面的数据来源，每次改动同时写入本机存储。
@MainActor
@Observable
final class AppStore {
    let db = FoodDatabase.seed
    let library = RecipeLibrary.seed
    let advisor = LocalAdvisor()
    let health = HealthKitService()
    private let persistence: Persistence

    private var profileStorage: Profile
    private var settingsStorage: AppSettings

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
    }

    // MARK: 画像与设置

    var profile: Profile {
        get { profileStorage }
        set {
            guard newValue != profileStorage else { return }
            profileStorage = newValue
            persistence.save(profile: newValue)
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

    // MARK: 健康信息的单独同意

    var healthConsentGranted: Bool {
        consents.last { $0.item == ConsentEntry.healthData }?.granted ?? false
    }

    /// 撤回同意时，同时清除身体信息和状态记录。
    func setHealthConsent(_ granted: Bool) {
        let entry = ConsentEntry(item: ConsentEntry.healthData, granted: granted)
        consents.append(entry)
        persistence.insert(consent: entry)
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
        if settings.healthSyncEnabled {
            let nutrients = meal.nutrients(db: db)
            Task { await health.save(mealID: meal.id, date: meal.date, nutrients: nutrients) }
        }
    }

    func delete(meal: MealEntry) {
        meals.removeAll { $0.id == meal.id }
        persistence.delete(mealID: meal.id)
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
        if settings.healthSyncEnabled {
            Task { await health.save(water: entry) }
        }
        refreshWaterReminders()
    }

    func delete(water: WaterEntry) {
        waters.removeAll { $0.id == water.id }
        persistence.delete(waterID: water.id)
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
        if healthConsentGranted, Calendar.current.isDateInToday(date) {
            var updated = profile
            updated.body.weightKG = kg
            profile = updated
        }
    }

    func delete(weight: WeightEntry) {
        weights.removeAll { $0.id == weight.id }
        persistence.delete(weightID: weight.id)
    }

    /// 从 Apple 健康读体重，替换之前同步来的那些。
    func syncWeightsFromHealth() async -> Int {
        let samples = await health.recentWeights(days: 180)
        guard !samples.isEmpty else { return 0 }
        for old in weights where old.fromHealth {
            persistence.delete(weightID: old.id)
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
        WeeklyReviewer.review(days: summaries(days: 7), goals: profile.goals, hideCalories: settings.hideCalories)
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
                                     states: states, recommendations: recommendations, feedback: feedback, consents: consents)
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
        persistence.save(settings: fresh.settings)
        refreshWaterReminders()
    }
}
