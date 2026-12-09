import Foundation
import SwiftData
import NutritionCore

// 本机数据表，与后端的表一一对应：meal_logs（含 meal_items）、water_logs、weight_logs、
// state_logs、recommendations、feedback、consents；画像和设置各存一行。

@Model
final class SDBlob {
    @Attribute(.unique) var key: String
    var data: Data

    init(key: String, data: Data) {
        self.key = key
        self.data = data
    }
}

@Model
final class SDMeal {
    @Attribute(.unique) var id: UUID
    var date: Date
    var mealType: String
    var source: String
    var photoFile: String?
    var recipeID: String?
    var title: String
    var itemsData: Data

    init(id: UUID, date: Date, mealType: String, source: String, photoFile: String?, recipeID: String?, title: String, itemsData: Data) {
        self.id = id
        self.date = date
        self.mealType = mealType
        self.source = source
        self.photoFile = photoFile
        self.recipeID = recipeID
        self.title = title
        self.itemsData = itemsData
    }
}

@Model
final class SDWater {
    @Attribute(.unique) var id: UUID
    var date: Date
    var ml: Int
    var drink: String

    init(id: UUID, date: Date, ml: Int, drink: String) {
        self.id = id
        self.date = date
        self.ml = ml
        self.drink = drink
    }
}

@Model
final class SDWeight {
    @Attribute(.unique) var id: UUID
    var date: Date
    var kg: Double
    var fromHealth: Bool

    init(id: UUID, date: Date, kg: Double, fromHealth: Bool) {
        self.id = id
        self.date = date
        self.kg = kg
        self.fromHealth = fromHealth
    }
}

@Model
final class SDState {
    @Attribute(.unique) var id: UUID
    var date: Date
    /// 状态标签，逗号分隔。
    var states: String

    init(id: UUID, date: Date, states: String) {
        self.id = id
        self.date = date
        self.states = states
    }
}

@Model
final class SDRecommendation {
    @Attribute(.unique) var id: UUID
    var date: Date
    var mealType: String
    var engine: String
    var candidatesData: Data

    init(id: UUID, date: Date, mealType: String, engine: String, candidatesData: Data) {
        self.id = id
        self.date = date
        self.mealType = mealType
        self.engine = engine
        self.candidatesData = candidatesData
    }
}

@Model
final class SDFeedback {
    @Attribute(.unique) var id: UUID
    var date: Date
    var recommendationID: UUID?
    var recipeID: String
    var action: String
    var reason: String?

    init(id: UUID, date: Date, recommendationID: UUID?, recipeID: String, action: String, reason: String?) {
        self.id = id
        self.date = date
        self.recommendationID = recommendationID
        self.recipeID = recipeID
        self.action = action
        self.reason = reason
    }
}

@Model
final class SDConsent {
    @Attribute(.unique) var id: UUID
    var date: Date
    var item: String
    var version: String
    var granted: Bool

    init(id: UUID, date: Date, item: String, version: String, granted: Bool) {
        self.id = id
        self.date = date
        self.item = item
        self.version = version
        self.granted = granted
    }
}

@MainActor
final class SwiftDataPersistence: Persistence {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var blobs: [String: SDBlob] = [:]
    private var meals: [UUID: SDMeal] = [:]
    private var waters: [UUID: SDWater] = [:]
    private var weights: [UUID: SDWeight] = [:]

    private static let profileKey = "profile"
    private static let settingsKey = "settings"
    private static let eatOutKey = "eatOut"

    init(inMemory: Bool = false) throws {
        let schema = Schema([
            SDBlob.self, SDMeal.self, SDWater.self, SDWeight.self,
            SDState.self, SDRecommendation.self, SDFeedback.self, SDConsent.self,
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        container = try ModelContainer(for: schema, configurations: [configuration])
    }

    /// 打不开磁盘上的库时退回内存库，保证 App 能启动。
    static func makeDefault() -> Persistence {
        if let store = try? SwiftDataPersistence() { return store }
        if let store = try? SwiftDataPersistence(inMemory: true) { return store }
        return InMemoryPersistence()
    }

    private func fetchAll<T: PersistentModel>(_ type: T.Type) -> [T] {
        (try? context.fetch(FetchDescriptor<T>())) ?? []
    }

    private func commit() {
        try? context.save()
    }

    func load() -> StoreSnapshot {
        var snapshot = StoreSnapshot()

        blobs = Dictionary(fetchAll(SDBlob.self).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        if let data = blobs[Self.profileKey]?.data, let profile = try? decoder.decode(Profile.self, from: data) {
            snapshot.profile = profile
        }
        if let data = blobs[Self.settingsKey]?.data, let settings = try? decoder.decode(AppSettings.self, from: data) {
            snapshot.settings = settings
        }
        if let data = blobs[Self.eatOutKey]?.data, let eatOut = try? decoder.decode(EatOutState.self, from: data) {
            snapshot.eatOut = eatOut
        }

        let mealRows = fetchAll(SDMeal.self)
        meals = Dictionary(mealRows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        snapshot.meals = mealRows.map { row in
            MealEntry(
                id: row.id, date: row.date,
                mealType: MealType(rawValue: row.mealType) ?? .snack,
                source: MealSource(rawValue: row.source) ?? .manual,
                photoFile: row.photoFile, recipeID: row.recipeID, title: row.title,
                items: (try? decoder.decode([MealItemEntry].self, from: row.itemsData)) ?? []
            )
        }

        let waterRows = fetchAll(SDWater.self)
        waters = Dictionary(waterRows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        snapshot.waters = waterRows.map {
            WaterEntry(id: $0.id, date: $0.date, ml: $0.ml, drink: DrinkType(rawValue: $0.drink) ?? .water)
        }

        let weightRows = fetchAll(SDWeight.self)
        weights = Dictionary(weightRows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        snapshot.weights = weightRows.map {
            WeightEntry(id: $0.id, date: $0.date, kg: $0.kg, fromHealth: $0.fromHealth)
        }

        snapshot.states = fetchAll(SDState.self).map { row in
            StateEntry(id: row.id, date: row.date,
                       states: row.states.split(separator: ",").compactMap { BodyState(rawValue: String($0)) })
        }
        snapshot.recommendations = fetchAll(SDRecommendation.self).map { row in
            RecommendationEntry(
                id: row.id, date: row.date,
                mealType: MealType(rawValue: row.mealType) ?? .snack,
                candidates: (try? decoder.decode([Candidate].self, from: row.candidatesData)) ?? [],
                engine: row.engine
            )
        }
        snapshot.feedback = fetchAll(SDFeedback.self).map { row in
            FeedbackEntry(id: row.id, date: row.date, recommendationID: row.recommendationID, recipeID: row.recipeID,
                          action: FeedbackAction(rawValue: row.action) ?? .skipped, reason: row.reason)
        }
        snapshot.consents = fetchAll(SDConsent.self).map {
            ConsentEntry(id: $0.id, date: $0.date, item: $0.item, version: $0.version, granted: $0.granted)
        }
        return snapshot
    }

    private func saveBlob<T: Encodable>(_ value: T, key: String) {
        guard let data = try? encoder.encode(value) else { return }
        if let row = blobs[key] {
            row.data = data
        } else {
            let row = SDBlob(key: key, data: data)
            context.insert(row)
            blobs[key] = row
        }
        commit()
    }

    func save(profile: Profile) { saveBlob(profile, key: Self.profileKey) }
    func save(settings: AppSettings) { saveBlob(settings, key: Self.settingsKey) }
    func save(eatOut: EatOutState) { saveBlob(eatOut, key: Self.eatOutKey) }

    func upsert(meal: MealEntry) {
        let itemsData = (try? encoder.encode(meal.items)) ?? Data()
        if let row = meals[meal.id] {
            row.date = meal.date
            row.mealType = meal.mealType.rawValue
            row.source = meal.source.rawValue
            row.photoFile = meal.photoFile
            row.recipeID = meal.recipeID
            row.title = meal.title
            row.itemsData = itemsData
        } else {
            let row = SDMeal(id: meal.id, date: meal.date, mealType: meal.mealType.rawValue, source: meal.source.rawValue,
                             photoFile: meal.photoFile, recipeID: meal.recipeID, title: meal.title, itemsData: itemsData)
            context.insert(row)
            meals[meal.id] = row
        }
        commit()
    }

    func delete(mealID: UUID) {
        guard let row = meals.removeValue(forKey: mealID) else { return }
        context.delete(row)
        commit()
    }

    func upsert(water: WaterEntry) {
        if let row = waters[water.id] {
            row.date = water.date
            row.ml = water.ml
            row.drink = water.drink.rawValue
        } else {
            let row = SDWater(id: water.id, date: water.date, ml: water.ml, drink: water.drink.rawValue)
            context.insert(row)
            waters[water.id] = row
        }
        commit()
    }

    func delete(waterID: UUID) {
        guard let row = waters.removeValue(forKey: waterID) else { return }
        context.delete(row)
        commit()
    }

    func upsert(weight: WeightEntry) {
        if let row = weights[weight.id] {
            row.date = weight.date
            row.kg = weight.kg
            row.fromHealth = weight.fromHealth
        } else {
            let row = SDWeight(id: weight.id, date: weight.date, kg: weight.kg, fromHealth: weight.fromHealth)
            context.insert(row)
            weights[weight.id] = row
        }
        commit()
    }

    func delete(weightID: UUID) {
        guard let row = weights.removeValue(forKey: weightID) else { return }
        context.delete(row)
        commit()
    }

    func insert(state: StateEntry) {
        context.insert(SDState(id: state.id, date: state.date, states: state.states.map(\.rawValue).joined(separator: ",")))
        commit()
    }

    func deleteAllStates() {
        for row in fetchAll(SDState.self) { context.delete(row) }
        commit()
    }

    func insert(recommendation: RecommendationEntry) {
        let data = (try? encoder.encode(recommendation.candidates)) ?? Data()
        context.insert(SDRecommendation(id: recommendation.id, date: recommendation.date,
                                        mealType: recommendation.mealType.rawValue, engine: recommendation.engine,
                                        candidatesData: data))
        commit()
    }

    func insert(feedback: FeedbackEntry) {
        context.insert(SDFeedback(id: feedback.id, date: feedback.date, recommendationID: feedback.recommendationID,
                                  recipeID: feedback.recipeID, action: feedback.action.rawValue, reason: feedback.reason))
        commit()
    }

    func insert(consent: ConsentEntry) {
        context.insert(SDConsent(id: consent.id, date: consent.date, item: consent.item, version: consent.version,
                                 granted: consent.granted))
        commit()
    }

    func deleteAll() {
        for row in fetchAll(SDBlob.self) { context.delete(row) }
        for row in fetchAll(SDMeal.self) { context.delete(row) }
        for row in fetchAll(SDWater.self) { context.delete(row) }
        for row in fetchAll(SDWeight.self) { context.delete(row) }
        for row in fetchAll(SDState.self) { context.delete(row) }
        for row in fetchAll(SDRecommendation.self) { context.delete(row) }
        for row in fetchAll(SDFeedback.self) { context.delete(row) }
        for row in fetchAll(SDConsent.self) { context.delete(row) }
        blobs.removeAll()
        meals.removeAll()
        waters.removeAll()
        weights.removeAll()
        commit()
    }
}
