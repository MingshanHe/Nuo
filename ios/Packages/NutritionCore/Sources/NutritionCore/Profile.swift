import Foundation

// MARK: - 硬约束

public enum Allergen: String, Codable, CaseIterable, Sendable, Identifiable {
    case peanut, treeNut, shellfish, fish, egg, dairy, gluten, soy, sesame
    public var id: String { rawValue }

    public var tag: FoodTag {
        switch self {
        case .peanut: return .peanut
        case .treeNut: return .treeNut
        case .shellfish: return .shellfish
        case .fish: return .fish
        case .egg: return .egg
        case .dairy: return .dairy
        case .gluten: return .gluten
        case .soy: return .soy
        case .sesame: return .sesame
        }
    }

    public var label: String {
        switch self {
        case .peanut: return "花生"
        case .treeNut: return "坚果"
        case .shellfish: return "虾蟹贝类"
        case .fish: return "鱼"
        case .egg: return "鸡蛋"
        case .dairy: return "牛奶"
        case .gluten: return "麸质（小麦）"
        case .soy: return "大豆"
        case .sesame: return "芝麻"
        }
    }
}

public enum DietRule: String, Codable, CaseIterable, Sendable, Identifiable {
    case vegetarian, vegan, noPorkNoAlcohol, noPork, noBeef, noLamb, noAlcohol
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .vegetarian: return "蛋奶素"
        case .vegan: return "纯素"
        case .noPorkNoAlcohol: return "不含猪肉和酒精"
        case .noPork: return "不吃猪肉"
        case .noBeef: return "不吃牛肉"
        case .noLamb: return "不吃羊肉"
        case .noAlcohol: return "不含酒精"
        }
    }

    public var forbiddenTags: Set<FoodTag> {
        switch self {
        case .vegetarian: return FoodTag.meat.union(FoodTag.seafood)
        case .vegan: return FoodTag.animal
        case .noPorkNoAlcohol: return [.pork, .alcohol]
        case .noPork: return [.pork]
        case .noBeef: return [.beef]
        case .noLamb: return [.lamb]
        case .noAlcohol: return [.alcohol]
        }
    }
}

/// 画像里的硬约束。规则校验只读这一个结构，任何推荐都不得违反。
public struct HardConstraints: Codable, Equatable, Sendable {
    public var allergens: Set<Allergen>
    public var dietRules: Set<DietRule>
    /// 用户明确不吃的类别，例如香菜、内脏。
    public var avoidedTags: Set<FoodTag>
    /// 用户明确不吃的具体食物。
    public var avoidedFoodIDs: Set<String>

    public init(allergens: Set<Allergen> = [], dietRules: Set<DietRule> = [],
                avoidedTags: Set<FoodTag> = [], avoidedFoodIDs: Set<String> = []) {
        self.allergens = allergens
        self.dietRules = dietRules
        self.avoidedTags = avoidedTags
        self.avoidedFoodIDs = avoidedFoodIDs
    }

    public var isEmpty: Bool {
        allergens.isEmpty && dietRules.isEmpty && avoidedTags.isEmpty && avoidedFoodIDs.isEmpty
    }
}

/// 问答里“不吃的食材”的一个选项，对应一个标签或几种具体食物。
public struct AvoidOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let tags: Set<FoodTag>
    public let foodIDs: Set<String>

    public static let all: [AvoidOption] = [
        AvoidOption(id: "cilantro", label: "香菜", tags: [.cilantro], foodIDs: []),
        AvoidOption(id: "offal", label: "内脏", tags: [.offal], foodIDs: []),
        AvoidOption(id: "spicy", label: "辣椒", tags: [.spicy], foodIDs: []),
        AvoidOption(id: "lamb", label: "羊肉", tags: [.lamb], foodIDs: []),
        AvoidOption(id: "seafood", label: "海鲜", tags: [.fish, .shellfish], foodIDs: []),
        AvoidOption(id: "eggplant", label: "茄子", tags: [], foodIDs: ["eggplant"]),
        AvoidOption(id: "bitter_melon", label: "苦瓜", tags: [], foodIDs: ["bitter_melon"]),
        AvoidOption(id: "celery", label: "芹菜", tags: [], foodIDs: ["celery"]),
        AvoidOption(id: "carrot", label: "胡萝卜", tags: [], foodIDs: ["carrot"]),
        AvoidOption(id: "green_pepper", label: "青椒", tags: [], foodIDs: ["green_pepper"]),
        AvoidOption(id: "mushroom", label: "菌菇", tags: [], foodIDs: ["button_mushroom", "shiitake", "wood_ear"]),
        AvoidOption(id: "onion", label: "洋葱", tags: [], foodIDs: ["onion"]),
    ]

    public func isSelected(in c: HardConstraints) -> Bool {
        tags.isSubset(of: c.avoidedTags) && foodIDs.isSubset(of: c.avoidedFoodIDs)
    }

    public func toggle(in c: inout HardConstraints) {
        if isSelected(in: c) {
            c.avoidedTags.subtract(tags)
            c.avoidedFoodIDs.subtract(foodIDs)
        } else {
            c.avoidedTags.formUnion(tags)
            c.avoidedFoodIDs.formUnion(foodIDs)
        }
    }
}

// MARK: - 长期偏好

public enum Cuisine: String, Codable, CaseIterable, Sendable, Identifiable {
    case home, sichuan, cantonese, northern, western, japanese
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .home: return "家常"
        case .sichuan: return "川湘"
        case .cantonese: return "粤式"
        case .northern: return "北方"
        case .western: return "西式"
        case .japanese: return "日式"
        }
    }
}

public struct TastePreferences: Codable, Equatable, Sendable {
    /// 0 不辣，1 微辣，2 中辣，3 重辣。
    public var spicy: Int
    /// 0 清淡，1 适中，2 浓郁。
    public var richness: Int
    public var likedCuisines: Set<Cuisine>
    public var likedRecipeIDs: Set<String>
    public var dislikedRecipeIDs: Set<String>

    public init(spicy: Int = 1, richness: Int = 1, likedCuisines: Set<Cuisine> = [],
                likedRecipeIDs: Set<String> = [], dislikedRecipeIDs: Set<String> = []) {
        self.spicy = spicy
        self.richness = richness
        self.likedCuisines = likedCuisines
        self.likedRecipeIDs = likedRecipeIDs
        self.dislikedRecipeIDs = dislikedRecipeIDs
    }

    public static let spicyLabels = ["不辣", "微辣", "中辣", "重辣"]
    public static let richnessLabels = ["清淡", "适中", "浓郁"]
}

/// 口味二选一：给两道菜，由选择推断辣度、浓淡和菜系。
public struct TastePair: Identifiable, Sendable {
    public struct Option: Sendable {
        public let name: String
        public let emoji: String
        public let caption: String
        public let apply: @Sendable (inout TastePreferences) -> Void
    }
    public let id: String
    public let question: String
    public let left: Option
    public let right: Option

    public static let all: [TastePair] = [
        TastePair(
            id: "spicy", question: "今晚只能选一道",
            left: Option(name: "麻婆豆腐", emoji: "🌶️", caption: "麻辣下饭") { $0.spicy = 2; $0.likedCuisines.insert(.sichuan) },
            right: Option(name: "清蒸鲈鱼", emoji: "🐟", caption: "鲜嫩清爽") { $0.spicy = 0; $0.likedCuisines.insert(.cantonese) }
        ),
        TastePair(
            id: "richness", question: "更想吃哪一口",
            left: Option(name: "番茄牛腩", emoji: "🍲", caption: "浓郁软烂") { $0.richness = 2 },
            right: Option(name: "白灼菜心", emoji: "🥬", caption: "清淡少油") { $0.richness = 0 }
        ),
        TastePair(
            id: "cuisine", question: "工作日的午饭",
            left: Option(name: "青椒肉丝盖饭", emoji: "🍚", caption: "中式家常") { $0.likedCuisines.insert(.home) },
            right: Option(name: "三文鱼藜麦碗", emoji: "🥗", caption: "西式轻食") { $0.likedCuisines.insert(.western) }
        ),
    ]
}

// MARK: - 目标与身体信息

public enum GoalKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case loseFat, gainMuscle, maintain, eatHealthy
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .loseFat: return "减脂"
        case .gainMuscle: return "增肌"
        case .maintain: return "保持体重"
        case .eatHealthy: return "吃得更健康"
        }
    }
    public var caption: String {
        switch self {
        case .loseFat: return "控制热量，保住蛋白质"
        case .gainMuscle: return "吃够热量和蛋白质"
        case .maintain: return "稳定摄入，饮食均衡"
        case .eatHealthy: return "不盯数字，吃得规律"
        }
    }
}

public enum Sex: String, Codable, CaseIterable, Sendable, Identifiable {
    case male, female
    public var id: String { rawValue }
    public var label: String { self == .male ? "男" : "女" }
}

public enum ActivityLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case sedentary, light, moderate, active
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .sedentary: return "久坐"
        case .light: return "轻度活动"
        case .moderate: return "中度活动"
        case .active: return "高强度"
        }
    }
    public var caption: String {
        switch self {
        case .sedentary: return "几乎不运动"
        case .light: return "每周运动 1 到 3 次"
        case .moderate: return "每周运动 3 到 5 次"
        case .active: return "每周运动 6 次以上"
        }
    }
    public var factor: Double {
        switch self {
        case .sedentary: return 1.2
        case .light: return 1.375
        case .moderate: return 1.55
        case .active: return 1.725
        }
    }
}

/// 身体信息属于健康信息，只有在用户单独同意后才收集。
public struct BodyInfo: Codable, Equatable, Sendable {
    public var sex: Sex?
    public var age: Int?
    public var heightCM: Double?
    public var weightKG: Double?
    public var activity: ActivityLevel

    public init(sex: Sex? = nil, age: Int? = nil, heightCM: Double? = nil, weightKG: Double? = nil,
                activity: ActivityLevel = .light) {
        self.sex = sex
        self.age = age
        self.heightCM = heightCM
        self.weightKG = weightKG
        self.activity = activity
    }

    public var isComplete: Bool { sex != nil && age != nil && heightCM != nil && weightKG != nil }
}

public struct Goals: Codable, Equatable, Sendable {
    public var goal: GoalKind
    public var kcalTarget: Int
    public var proteinTarget: Int
    public var waterTargetML: Int
    /// 用户手动改过目标后，不再被自动计算覆盖。
    public var isCustom: Bool

    public init(goal: GoalKind = .eatHealthy, kcalTarget: Int = 2000, proteinTarget: Int = 65,
                waterTargetML: Int = 1500, isCustom: Bool = false) {
        self.goal = goal
        self.kcalTarget = kcalTarget
        self.proteinTarget = proteinTarget
        self.waterTargetML = waterTargetML
        self.isCustom = isCustom
    }
}

// MARK: - 厨房

public enum Equipment: String, Codable, CaseIterable, Sendable, Identifiable {
    case wok, pot, steamer, riceCooker, oven, airFryer, microwave
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .wok: return "炒锅或平底锅"
        case .pot: return "汤锅"
        case .steamer: return "蒸锅"
        case .riceCooker: return "电饭煲"
        case .oven: return "烤箱"
        case .airFryer: return "空气炸锅"
        case .microwave: return "微波炉"
        }
    }
}

public struct Kitchen: Codable, Equatable, Sendable {
    /// 1 新手，2 会做家常菜，3 熟练。
    public var skill: Int
    /// 空集合表示没有填，不按厨具过滤。
    public var equipment: Set<Equipment>

    public init(skill: Int = 1, equipment: Set<Equipment> = []) {
        self.skill = skill
        self.equipment = equipment
    }

    public static let skillLabels = ["新手", "会做家常菜", "熟练"]
}

// MARK: - 画像

public struct Profile: Codable, Equatable, Sendable {
    public var constraints: HardConstraints
    public var taste: TastePreferences
    public var goals: Goals
    public var body: BodyInfo
    public var kitchen: Kitchen
    public var onboardingDone: Bool

    public init(constraints: HardConstraints = HardConstraints(), taste: TastePreferences = TastePreferences(),
                goals: Goals = Goals(), body: BodyInfo = BodyInfo(), kitchen: Kitchen = Kitchen(),
                onboardingDone: Bool = false) {
        self.constraints = constraints
        self.taste = taste
        self.goals = goals
        self.body = body
        self.kitchen = kitchen
        self.onboardingDone = onboardingDone
    }
}
