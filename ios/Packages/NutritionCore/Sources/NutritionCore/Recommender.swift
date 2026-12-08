import Foundation

/// “今天吃什么”的一次请求。
public struct DecideContext: Sendable {
    public var profile: Profile
    public var states: Set<BodyState>
    public var mealType: MealType
    /// 可用时间（分钟）；空表示不限。
    public var minutesAvailable: Int?
    /// 这一次临时压低的辣度上限，例如用户说“太辣”。
    public var maxSpicy: Int?
    /// 今天已经吃进去的。
    public var eatenToday: Nutrients
    /// 最近三天做过或吃过的食谱。
    public var recentRecipeIDs: Set<String>
    /// 这一轮已经给过、用户要求换掉的。
    public var excludedRecipeIDs: Set<String>
    public var now: Date

    public init(profile: Profile, states: Set<BodyState> = [], mealType: MealType, minutesAvailable: Int? = nil,
                maxSpicy: Int? = nil, eatenToday: Nutrients = .zero, recentRecipeIDs: Set<String> = [],
                excludedRecipeIDs: Set<String> = [], now: Date = Date()) {
        self.profile = profile
        self.states = states
        self.mealType = mealType
        self.minutesAvailable = minutesAvailable
        self.maxSpicy = maxSpicy
        self.eatenToday = eatenToday
        self.recentRecipeIDs = recentRecipeIDs
        self.excludedRecipeIDs = excludedRecipeIDs
        self.now = now
    }
}

/// 一个候选方案，附一句与画像相关的理由。
public struct Candidate: Identifiable, Codable, Equatable, Sendable {
    public var id: String { recipeID }
    public let recipeID: String
    public let name: String
    public let reason: String
    public let nutrients: Nutrients
    public let minutes: Int
    public let score: Double
}

/// 本机的规则推荐引擎。没有接入后端时由它给方案；接入后也用它做兜底和复核。
public struct LocalAdvisor: Sendable {
    public static let engineName = "local-rules-v1"

    public let db: FoodDatabase
    public let library: RecipeLibrary

    public init(db: FoodDatabase = .seed, library: RecipeLibrary = .seed) {
        self.db = db
        self.library = library
    }

    private struct Reason {
        let priority: Int
        let text: String
    }

    /// 这一餐的热量额度：按餐次比例分，且不超过今天剩下的。
    public func mealBudget(_ ctx: DecideContext) -> Double {
        let target = Double(ctx.profile.goals.kcalTarget)
        let share = target * ctx.mealType.kcalShare
        let remaining = target - ctx.eatenToday.kcal
        return max(min(share, remaining), share * 0.6)
    }

    public func decide(_ ctx: DecideContext, count: Int = 3) -> [Candidate] {
        let profile = ctx.profile
        let budget = mealBudget(ctx)
        let proteinGap = Double(profile.goals.proteinTarget) - ctx.eatenToday.protein
        let dayKey = Int(ctx.now.timeIntervalSince1970 / 86_400)

        var scored: [(recipe: Recipe, candidate: Candidate)] = []
        for recipe in library.recipes {
            // 硬性过滤：忌口、厨具、时间、餐次、明确不喜欢的、这一轮换掉的。
            guard ConstraintChecker.isAllowed(recipe: recipe, constraints: profile.constraints, db: db) else { continue }
            guard !ctx.excludedRecipeIDs.contains(recipe.id), !profile.taste.dislikedRecipeIDs.contains(recipe.id) else { continue }
            guard allowedMealTypes(for: ctx.mealType).contains(where: recipe.mealTypes.contains) else { continue }
            if let minutes = ctx.minutesAvailable, recipe.minutes > minutes { continue }
            if let cap = ctx.maxSpicy, recipe.spicy > cap { continue }
            if !profile.kitchen.equipment.isEmpty, !recipe.equipment.isSubset(of: profile.kitchen.equipment) { continue }

            let n = NutritionCalculator.nutrients(recipe: recipe, db: db)
            var score = 0.0
            var reasons: [Reason] = []

            // 口味
            let spicyDiff = abs(recipe.spicy - profile.taste.spicy)
            score -= 0.8 * Double(spicyDiff)
            if recipe.spicy > profile.taste.spicy + 1 { score -= 2 }
            if recipe.spicy > 0, spicyDiff == 0 {
                reasons.append(Reason(priority: 3, text: "正好是你习惯的\(TastePreferences.spicyLabels[min(recipe.spicy, 3)])"))
            }
            score -= 0.6 * Double(abs(recipe.richness - profile.taste.richness))
            if profile.taste.likedCuisines.contains(recipe.cuisine) {
                score += 1
                reasons.append(Reason(priority: 4, text: "你偏好\(recipe.cuisine.label)口味"))
            }
            if profile.taste.likedRecipeIDs.contains(recipe.id) { score += 0.8 }
            if ctx.recentRecipeIDs.contains(recipe.id) { score -= 3 }
            if recipe.difficulty > profile.kitchen.skill {
                score -= 1.5 * Double(recipe.difficulty - profile.kitchen.skill)
            }

            // 当下状态
            let gentle = recipe.tags.contains(.gentle)
            let light = recipe.tags.contains(.light)
            let soup = recipe.tags.contains(.soup)
            for state in ctx.states {
                switch state {
                case .tired:
                    if recipe.minutes <= 20 {
                        score += 2
                        reasons.append(Reason(priority: 0, text: "你说有点累，这道 \(recipe.minutes) 分钟就能做完"))
                    } else if recipe.minutes > 40 {
                        score -= 2
                    }
                    if recipe.difficulty == 1 { score += 0.5 }
                case .postWorkout:
                    if n.protein >= 30 {
                        score += 2.5
                        reasons.append(Reason(priority: 0, text: "运动后补蛋白质，这道约有 \(Int(n.protein.rounded())) 克"))
                    } else if n.protein < 20 {
                        score -= 1
                    }
                case .upsetStomach:
                    if recipe.spicy > 0 { score -= 5 }
                    if recipe.richness == 2 { score -= 2.5 }
                    if gentle {
                        score += 3
                        reasons.append(Reason(priority: 0, text: "肠胃不舒服，选了温和好消化的"))
                    }
                case .cold:
                    if recipe.spicy >= 2 { score -= 2 }
                    if soup {
                        score += 2.5
                        reasons.append(Reason(priority: 0, text: "感冒时来点热乎的汤粥"))
                    }
                case .lateNight:
                    if recipe.richness == 2 { score -= 1.5 }
                    if light {
                        score += 1.5
                        reasons.append(Reason(priority: 0, text: "熬夜后吃清淡些，负担小"))
                    }
                case .afterDrinking:
                    if recipe.spicy >= 2 { score -= 2 }
                    if recipe.richness == 2 { score -= 1.5 }
                    if soup || gentle {
                        score += 2
                        reasons.append(Reason(priority: 0, text: "酒后选温和的汤粥类"))
                    }
                case .noAppetite:
                    if recipe.tags.contains(.appetizing) {
                        score += 2.5
                        reasons.append(Reason(priority: 0, text: "没胃口时，酸甜开胃的更容易吃下"))
                    } else if light {
                        score += 1
                    }
                    if recipe.richness == 2 { score -= 1 }
                case .treat:
                    if recipe.tags.contains(.treat) {
                        score += 3
                        reasons.append(Reason(priority: 0, text: "想吃点好的，这道值得花点时间"))
                    }
                }
            }

            // 当天的摄入：记录直接进入推荐。
            score -= 2 * min(1, abs(n.kcal - budget) / max(budget, 1))
            if proteinGap >= 20 {
                score += min(2, n.protein / 20)
                let alreadyAboutProtein = ctx.states.contains(.postWorkout) && n.protein >= 30
                if n.protein >= 25, !alreadyAboutProtein {
                    reasons.append(Reason(priority: 1, text: "今天还差 \(Int(proteinGap.rounded())) 克蛋白质，这道约有 \(Int(n.protein.rounded())) 克"))
                }
            }
            if profile.goals.goal == .loseFat, n.kcal <= budget {
                reasons.append(Reason(priority: 2, text: "热量在这一餐的额度内"))
            }
            if ctx.minutesAvailable != nil, recipe.minutes <= 15, !ctx.states.contains(.tired) {
                reasons.append(Reason(priority: 3, text: "\(recipe.minutes) 分钟能做完"))
            }

            // 分数接近时按日期轮换，避免每天都是同样三道。
            score += Double(stableHash("\(recipe.id)#\(dayKey)") % 100) / 100 * 0.6

            let top = reasons.sorted { $0.priority < $1.priority }.prefix(2).map(\.text)
            let reason = top.isEmpty ? "符合你的口味和忌口" : top.joined(separator: "；")
            scored.append((recipe, Candidate(recipeID: recipe.id, name: recipe.name, reason: reason,
                                             nutrients: n, minutes: recipe.minutes, score: score)))
        }

        scored.sort { $0.candidate.score != $1.candidate.score ? $0.candidate.score > $1.candidate.score : $0.recipe.id < $1.recipe.id }

        // 三个方案的主料尽量不重复。
        var picked: [(recipe: Recipe, candidate: Candidate)] = []
        var usedMains = Set<String>()
        for entry in scored where picked.count < count {
            let main = entry.recipe.ingredients.first?.foodID ?? entry.recipe.id
            if usedMains.insert(main).inserted { picked.append(entry) }
        }
        for entry in scored where picked.count < count {
            if !picked.contains(where: { $0.recipe.id == entry.recipe.id }) { picked.append(entry) }
        }

        // 返回前再用规则复核一遍，任何违反忌口的都不放出去。
        return picked
            .filter { ConstraintChecker.isAllowed(recipe: $0.recipe, constraints: profile.constraints, db: db) }
            .map { $0.candidate }
    }

    private func allowedMealTypes(for mealType: MealType) -> [MealType] {
        // 加餐时也可以给早餐类的轻食。
        mealType == .snack ? [.snack, .breakfast] : [mealType]
    }

    /// 跨进程稳定的哈希（FNV-1a）。
    private func stableHash(_ s: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
