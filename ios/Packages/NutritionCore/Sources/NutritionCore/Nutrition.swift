import Foundation

public struct Nutrients: Codable, Equatable, Sendable {
    public var kcal: Double
    public var protein: Double
    public var fat: Double
    public var carbs: Double

    public init(kcal: Double = 0, protein: Double = 0, fat: Double = 0, carbs: Double = 0) {
        self.kcal = kcal
        self.protein = protein
        self.fat = fat
        self.carbs = carbs
    }

    public static let zero = Nutrients()

    public static func + (a: Nutrients, b: Nutrients) -> Nutrients {
        Nutrients(kcal: a.kcal + b.kcal, protein: a.protein + b.protein, fat: a.fat + b.fat, carbs: a.carbs + b.carbs)
    }

    public static func += (a: inout Nutrients, b: Nutrients) { a = a + b }

    public func scaled(_ k: Double) -> Nutrients {
        Nutrients(kcal: kcal * k, protein: protein * k, fat: fat * k, carbs: carbs * k)
    }

    /// 热量是估算值，界面上显示区间而不是单一数字。区间取上下各 20%，之后按评测结果调整。
    public var kcalRange: ClosedRange<Int> {
        let low = Int((kcal * (1 - Nutrients.rangeMargin) / 10).rounded()) * 10
        let high = Int((kcal * (1 + Nutrients.rangeMargin) / 10).rounded()) * 10
        return low...max(low, high)
    }

    public static let rangeMargin = 0.2
}

public enum CookingMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case asIs, boiled, stirFried, panFried, braised, deepFried
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .asIs: return "直接吃"
        case .boiled: return "水煮或蒸"
        case .stirFried: return "炒"
        case .panFried: return "煎或烤"
        case .braised: return "红烧或炖"
        case .deepFried: return "油炸"
        }
    }

    /// 每克食物默认带进去的油（克）。看不见的油按常见用量计入，不按零计算。
    public var oilPerGram: Double {
        switch self {
        case .asIs, .boiled: return 0
        case .stirFried: return 0.05
        case .panFried: return 0.03
        case .braised: return 0.03
        case .deepFried: return 0.10
        }
    }

    public var usesOil: Bool { oilPerGram > 0 }
}

public enum OilLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case light, normal, heavy
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .light: return "少油"
        case .normal: return "正常"
        case .heavy: return "多油"
        }
    }
    public var factor: Double {
        switch self {
        case .light: return 0.5
        case .normal: return 1
        case .heavy: return 1.6
        }
    }
}

/// 营养数值一律由成分表加代码算出，不让模型估算。
public enum NutritionCalculator {
    public static let oilFoodID = "oil"

    public static func nutrients(foodID: String, grams: Double, db: FoodDatabase) -> Nutrients {
        guard let food = db.food(foodID), grams > 0 else { return .zero }
        let k = grams / 100
        return Nutrients(kcal: food.kcal * k, protein: food.protein * k, fat: food.fat * k, carbs: food.carbs * k)
    }

    /// 烹调带进去的油。成品、油脂、调味和饮品不再另算。
    public static func hiddenOilGrams(food: Food, grams: Double, method: CookingMethod, level: OilLevel) -> Double {
        switch food.category {
        case .dish, .oil, .condiment, .drink: return 0
        default: return grams * method.oilPerGram * level.factor
        }
    }

    public static func nutrients(item: MealItemEntry, db: FoodDatabase) -> Nutrients {
        guard let food = db.food(item.foodID) else { return .zero }
        var total = nutrients(foodID: item.foodID, grams: item.grams, db: db)
        let oil = hiddenOilGrams(food: food, grams: item.grams, method: item.method, level: item.oilLevel)
        if oil > 0 {
            total += nutrients(foodID: oilFoodID, grams: oil, db: db)
        }
        return total
    }

    public static func nutrients(items: [MealItemEntry], db: FoodDatabase) -> Nutrients {
        items.reduce(.zero) { $0 + nutrients(item: $1, db: db) }
    }

    /// 一人份的食谱营养。食谱里的油已经写在食材里，用量是已知的。
    public static func nutrients(recipe: Recipe, db: FoodDatabase) -> Nutrients {
        recipe.ingredients.reduce(.zero) { $0 + nutrients(foodID: $1.foodID, grams: $1.grams, db: db) }
    }
}
