import Foundation

/// 一条忌口违规：哪样食物，违反了什么。
public struct Violation: Equatable, Sendable {
    public let foodID: String
    public let foodName: String
    public let reason: String
}

/// 忌口校验。纯代码，不依赖模型；推荐结果和食谱在展示前都要过这里。
public enum ConstraintChecker {
    /// 每个被禁的标签对应一句原因。
    public static func forbiddenTags(_ c: HardConstraints) -> [FoodTag: String] {
        var result: [FoodTag: String] = [:]
        for tag in c.avoidedTags.sorted(by: { $0.rawValue < $1.rawValue }) {
            result[tag] = "你不吃\(tag.label)"
        }
        for rule in c.dietRules.sorted(by: { $0.rawValue < $1.rawValue }) {
            for tag in rule.forbiddenTags {
                result[tag] = "不符合“\(rule.label)”"
            }
        }
        // 过敏的优先级最高，最后写入以覆盖前面的原因。
        for allergen in c.allergens.sorted(by: { $0.rawValue < $1.rawValue }) {
            result[allergen.tag] = "含过敏原：\(allergen.label)"
        }
        return result
    }

    public static func violations(foodIDs: [String], constraints: HardConstraints, db: FoodDatabase) -> [Violation] {
        guard !constraints.isEmpty else {
            // 没有约束时，仍然不放过查不到的食材。
            return foodIDs.filter { db.food($0) == nil }.map {
                Violation(foodID: $0, foodName: $0, reason: "食材不在成分表里，无法校验")
            }
        }
        let forbidden = forbiddenTags(constraints)
        var result: [Violation] = []
        var seen = Set<String>()
        for id in foodIDs where seen.insert(id).inserted {
            guard let food = db.food(id) else {
                result.append(Violation(foodID: id, foodName: id, reason: "食材不在成分表里，无法校验"))
                continue
            }
            if constraints.avoidedFoodIDs.contains(id) {
                result.append(Violation(foodID: id, foodName: food.name, reason: "你不吃\(food.name)"))
                continue
            }
            // 过敏原先报。
            let hit = food.tags.sorted { a, b in
                let aa = constraints.allergens.contains { $0.tag == a }
                let bb = constraints.allergens.contains { $0.tag == b }
                if aa != bb { return aa }
                return a.rawValue < b.rawValue
            }.first { forbidden[$0] != nil }
            if let hit, let reason = forbidden[hit] {
                result.append(Violation(foodID: id, foodName: food.name, reason: reason))
            }
        }
        return result
    }

    public static func violations(recipe: Recipe, constraints: HardConstraints, db: FoodDatabase) -> [Violation] {
        violations(foodIDs: recipe.ingredients.map(\.foodID), constraints: constraints, db: db)
    }

    public static func isAllowed(recipe: Recipe, constraints: HardConstraints, db: FoodDatabase) -> Bool {
        violations(recipe: recipe, constraints: constraints, db: db).isEmpty
    }
}
