import Foundation

public enum MealType: String, Codable, CaseIterable, Sendable, Identifiable {
    case breakfast, lunch, dinner, snack
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .breakfast: return "早餐"
        case .lunch: return "午餐"
        case .dinner: return "晚餐"
        case .snack: return "加餐"
        }
    }

    /// 这一餐占全天热量的大致比例。
    public var kcalShare: Double {
        switch self {
        case .breakfast: return 0.25
        case .lunch: return 0.35
        case .dinner: return 0.30
        case .snack: return 0.10
        }
    }

    public static func suggested(at date: Date, calendar: Calendar = .current) -> MealType {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 4..<10: return .breakfast
        case 10..<15: return .lunch
        case 15..<17: return .snack
        case 17..<21: return .dinner
        default: return .snack
        }
    }
}

public enum MealSource: String, Codable, Sendable {
    case photo, manual, recipe
    public var label: String {
        switch self {
        case .photo: return "拍照"
        case .manual: return "手动"
        case .recipe: return "食谱"
        }
    }
}

public struct MealItemEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var foodID: String
    public var name: String
    public var grams: Double
    public var method: CookingMethod
    public var oilLevel: OilLevel
    /// 识别的把握程度，0 到 1；手动添加时为空。
    public var confidence: Double?
    /// 用户是否改过这一行。修改记录用来校正以后的份量估计。
    public var userEdited: Bool

    public init(id: UUID = UUID(), foodID: String, name: String, grams: Double,
                method: CookingMethod = .asIs, oilLevel: OilLevel = .normal,
                confidence: Double? = nil, userEdited: Bool = false) {
        self.id = id
        self.foodID = foodID
        self.name = name
        self.grams = grams
        self.method = method
        self.oilLevel = oilLevel
        self.confidence = confidence
        self.userEdited = userEdited
    }
}

public struct MealEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var mealType: MealType
    public var source: MealSource
    public var photoFile: String?
    public var recipeID: String?
    public var title: String
    public var items: [MealItemEntry]

    public init(id: UUID = UUID(), date: Date = Date(), mealType: MealType, source: MealSource,
                photoFile: String? = nil, recipeID: String? = nil, title: String = "", items: [MealItemEntry] = []) {
        self.id = id
        self.date = date
        self.mealType = mealType
        self.source = source
        self.photoFile = photoFile
        self.recipeID = recipeID
        self.title = title
        self.items = items
    }

    public func nutrients(db: FoodDatabase) -> Nutrients {
        NutritionCalculator.nutrients(items: items, db: db)
    }

    public var displayTitle: String {
        if !title.isEmpty { return title }
        let names = items.prefix(3).map(\.name).joined(separator: "、")
        return names.isEmpty ? mealType.label : names + (items.count > 3 ? " 等" : "")
    }

    /// 按食谱做的菜一键记录：用量已知，是最准的一种记录。
    public static func fromRecipe(_ recipe: Recipe, servings: Double, mealType: MealType, date: Date, db: FoodDatabase) -> MealEntry {
        let items = recipe.ingredients.compactMap { ing -> MealItemEntry? in
            guard let food = db.food(ing.foodID) else { return nil }
            // 食谱里的油已单列，所以每样食材都按“直接吃”记，不再另加隐形油。
            return MealItemEntry(foodID: ing.foodID, name: food.name, grams: ing.grams * servings, method: .asIs)
        }
        return MealEntry(date: date, mealType: mealType, source: .recipe, recipeID: recipe.id, title: recipe.name, items: items)
    }
}

public enum DrinkType: String, Codable, CaseIterable, Sendable, Identifiable {
    case water, tea, coffee, sugary
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .water: return "水"
        case .tea: return "茶"
        case .coffee: return "咖啡"
        case .sugary: return "含糖饮料"
        }
    }
    /// 每 100 毫升的热量。含糖饮料同时计入热量。
    public var kcalPer100ML: Double { self == .sugary ? 43 : 0 }
    public var carbsPer100ML: Double { self == .sugary ? 10.6 : 0 }
}

public struct WaterEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var ml: Int
    public var drink: DrinkType

    public init(id: UUID = UUID(), date: Date = Date(), ml: Int, drink: DrinkType = .water) {
        self.id = id
        self.date = date
        self.ml = ml
        self.drink = drink
    }

    public var nutrients: Nutrients {
        let k = Double(ml) / 100
        return Nutrients(kcal: drink.kcalPer100ML * k, protein: 0, fat: 0, carbs: drink.carbsPer100ML * k)
    }
}

public struct WeightEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var kg: Double
    public var fromHealth: Bool

    public init(id: UUID = UUID(), date: Date = Date(), kg: Double, fromHealth: Bool = false) {
        self.id = id
        self.date = date
        self.kg = kg
        self.fromHealth = fromHealth
    }
}

public enum BodyState: String, Codable, CaseIterable, Sendable, Identifiable {
    case tired, postWorkout, upsetStomach, cold, lateNight, afterDrinking, noAppetite, treat
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .tired: return "疲惫"
        case .postWorkout: return "运动后"
        case .upsetStomach: return "肠胃不舒服"
        case .cold: return "感冒"
        case .lateNight: return "熬夜后"
        case .afterDrinking: return "饮酒后"
        case .noAppetite: return "没胃口"
        case .treat: return "想吃点好的"
        }
    }
}

public struct StateEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var states: [BodyState]

    public init(id: UUID = UUID(), date: Date = Date(), states: [BodyState]) {
        self.id = id
        self.date = date
        self.states = states
    }
}

public struct RecommendationEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var mealType: MealType
    public var candidates: [Candidate]
    /// 生成推荐的引擎或模型名，对应后端的“所用模型”。
    public var engine: String

    public init(id: UUID = UUID(), date: Date = Date(), mealType: MealType, candidates: [Candidate], engine: String) {
        self.id = id
        self.date = date
        self.mealType = mealType
        self.candidates = candidates
        self.engine = engine
    }
}

public enum FeedbackAction: String, Codable, Sendable {
    case adopted, skipped, disliked, liked
}

public struct FeedbackEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var date: Date
    public var recommendationID: UUID?
    public var recipeID: String
    public var action: FeedbackAction
    public var reason: String?

    public init(id: UUID = UUID(), date: Date = Date(), recommendationID: UUID? = nil, recipeID: String,
                action: FeedbackAction, reason: String? = nil) {
        self.id = id
        self.date = date
        self.recommendationID = recommendationID
        self.recipeID = recipeID
        self.action = action
        self.reason = reason
    }
}

public struct ConsentEntry: Identifiable, Codable, Equatable, Sendable {
    public static let healthData = "health_data"
    /// 把数据交给第三方 AI 模型（Anthropic）的单独同意。
    public static let aiSharing = "ai_sharing"
    public static let currentVersion = "2026-12"

    public var id: UUID
    public var date: Date
    public var item: String
    public var version: String
    public var granted: Bool

    public init(id: UUID = UUID(), date: Date = Date(), item: String, version: String = ConsentEntry.currentVersion, granted: Bool) {
        self.id = id
        self.date = date
        self.item = item
        self.version = version
        self.granted = granted
    }
}

// MARK: - 每日汇总

public struct DaySummary: Equatable, Sendable {
    public var day: Date
    public var intake: Nutrients
    public var waterML: Int
    public var mealCount: Int
    public var lastDinnerTime: Date?

    public init(day: Date, intake: Nutrients = .zero, waterML: Int = 0, mealCount: Int = 0, lastDinnerTime: Date? = nil) {
        self.day = day
        self.intake = intake
        self.waterML = waterML
        self.mealCount = mealCount
        self.lastDinnerTime = lastDinnerTime
    }
}

public enum Summaries {
    public static func summary(for day: Date, meals: [MealEntry], waters: [WaterEntry], db: FoodDatabase,
                               calendar: Calendar = .current) -> DaySummary {
        var s = DaySummary(day: calendar.startOfDay(for: day))
        for meal in meals where calendar.isDate(meal.date, inSameDayAs: day) {
            s.intake += meal.nutrients(db: db)
            s.mealCount += 1
            if meal.mealType == .dinner, meal.date > (s.lastDinnerTime ?? .distantPast) {
                s.lastDinnerTime = meal.date
            }
        }
        for water in waters where calendar.isDate(water.date, inSameDayAs: day) {
            s.waterML += water.ml
            s.intake += water.nutrients
        }
        return s
    }

    /// 从 `end` 往前数 `count` 天，按时间正序返回。
    public static func summaries(endingAt end: Date, count: Int, meals: [MealEntry], waters: [WaterEntry],
                                 db: FoodDatabase, calendar: Calendar = .current) -> [DaySummary] {
        (0..<count).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: end) else { return nil }
            return summary(for: day, meals: meals, waters: waters, db: db, calendar: calendar)
        }
    }

    /// 一段时间里吃得最多的食物（按出现次数）。
    public static func topFoods(meals: [MealEntry], limit: Int = 5) -> [FoodCount] {
        var counts: [String: Int] = [:]
        for meal in meals {
            for name in Set(meal.items.map(\.name)) {
                counts[name, default: 0] += 1
            }
        }
        let skip: Set<String> = ["食用油", "橄榄油", "香油", "酱油", "白糖", "淀粉", "醋"]
        return counts.filter { !skip.contains($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map { FoodCount(name: $0.key, count: $0.value) }
    }
}

public struct FoodCount: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let count: Int
}
