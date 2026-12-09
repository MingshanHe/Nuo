import Foundation

/// 食物标签：过敏原和饮食规则校验只看这些标签。
public enum FoodTag: String, Codable, CaseIterable, Sendable {
    case peanut, treeNut, shellfish, fish, egg, dairy, gluten, soy, sesame
    case pork, beef, lamb, poultry, offal
    case alcohol, cilantro, spicy

    public var label: String {
        switch self {
        case .peanut: return "花生"
        case .treeNut: return "坚果"
        case .shellfish: return "甲壳贝类"
        case .fish: return "鱼"
        case .egg: return "蛋"
        case .dairy: return "奶"
        case .gluten: return "麸质"
        case .soy: return "大豆"
        case .sesame: return "芝麻"
        case .pork: return "猪肉"
        case .beef: return "牛肉"
        case .lamb: return "羊肉"
        case .poultry: return "禽肉"
        case .offal: return "内脏"
        case .alcohol: return "酒精"
        case .cilantro: return "香菜"
        case .spicy: return "辣椒"
        }
    }

    public static let meat: Set<FoodTag> = [.pork, .beef, .lamb, .poultry, .offal]
    public static let seafood: Set<FoodTag> = [.fish, .shellfish]
    /// 一切动物来源：纯素要全部排除。
    public static let animal: Set<FoodTag> = meat.union(seafood).union([.egg, .dairy])
}

public enum FoodCategory: String, Codable, CaseIterable, Sendable {
    case staple, meat, seafood, egg, soy, dairy, vegetable, fruit, nut, oil, condiment, drink, dish

    public var label: String {
        switch self {
        case .staple: return "主食"
        case .meat: return "肉类"
        case .seafood: return "水产"
        case .egg: return "蛋类"
        case .soy: return "豆制品"
        case .dairy: return "奶类"
        case .vegetable: return "蔬菜"
        case .fruit: return "水果"
        case .nut: return "坚果"
        case .oil: return "油脂"
        case .condiment: return "调味"
        case .drink: return "饮品"
        case .dish: return "成品"
        }
    }

    /// 搜索添加时的默认份量（克）。
    public var defaultGrams: Double {
        switch self {
        case .staple: return 150
        case .meat, .seafood: return 100
        case .egg: return 55
        case .soy: return 120
        case .dairy: return 200
        case .vegetable: return 150
        case .fruit: return 150
        case .nut: return 15
        case .oil: return 10
        case .condiment: return 10
        case .drink: return 250
        case .dish: return 200
        }
    }
}

/// 每 100 克可食部的营养。
public struct Food: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let category: FoodCategory
    public let kcal: Double
    public let protein: Double
    public let fat: Double
    public let carbs: Double
    public let tags: Set<FoodTag>
    public let aliases: [String]
    /// 数据来源。内置表是约值，仅供起步，正式数据源待定。
    public let source: String

    public var defaultGrams: Double { category.defaultGrams }
}

public struct FoodDatabase: Sendable {
    public let foods: [Food]
    private let byID: [String: Food]

    public init(foods: [Food]) {
        self.foods = foods
        self.byID = Dictionary(foods.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// 查一样食物。点菜指南的菜式也查得到（出去吃时按它记录），但不出现在搜索里。
    public func food(_ id: String) -> Food? { byID[id] ?? DishGuide.foodsByID[id] }

    /// 只查本表，不查点菜指南。
    func baseFood(_ id: String) -> Food? { byID[id] }

    /// 名称或别名包含关键词；空关键词返回全部。
    public func search(_ query: String) -> [Food] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return foods }
        let hits = foods.filter { food in
            food.name.lowercased().contains(q) || food.aliases.contains { $0.lowercased().contains(q) }
        }
        // 名称以关键词开头的排前面。
        return hits.sorted { a, b in
            let ap = a.name.lowercased().hasPrefix(q), bp = b.name.lowercased().hasPrefix(q)
            if ap != bp { return ap }
            return a.name.count < b.name.count
        }
    }
}

// MARK: - 内置食物表（约值）

private func f(
    _ id: String, _ name: String, _ category: FoodCategory,
    _ kcal: Double, _ protein: Double, _ fat: Double, _ carbs: Double,
    _ tags: Set<FoodTag> = [], _ aliases: [String] = []
) -> Food {
    Food(id: id, name: name, category: category, kcal: kcal, protein: protein, fat: fat, carbs: carbs,
         tags: tags, aliases: aliases, source: "内置示例数据（约值）")
}

extension FoodDatabase {
    /// 起步用的内置表，数值为每 100 克的约值。正式版要换成有授权的食物成分数据源。
    public static let seed = FoodDatabase(foods: [
        // 主食
        f("rice", "米饭", .staple, 116, 2.6, 0.3, 25.9, [], ["白米饭", "大米饭"]),
        f("brown_rice", "糙米饭", .staple, 112, 2.6, 0.9, 23.0),
        f("congee", "白粥", .staple, 46, 1.1, 0.3, 9.9, [], ["稀饭", "大米粥"]),
        f("millet_congee", "小米粥", .staple, 46, 1.4, 0.7, 8.4),
        f("mantou", "馒头", .staple, 223, 7.0, 1.1, 47.0, [.gluten]),
        f("noodles_cooked", "面条（煮）", .staple, 110, 3.5, 0.5, 22.5, [.gluten], ["汤面", "拉面"]),
        f("noodles_dry", "挂面（干）", .staple, 350, 11.0, 1.0, 75.0, [.gluten]),
        f("pasta_dry", "意面（干）", .staple, 360, 12.5, 1.5, 73.0, [.gluten], ["意大利面"]),
        f("wholewheat_bread", "全麦面包", .staple, 250, 10.0, 3.5, 44.0, [.gluten], ["吐司"]),
        f("white_bread", "白面包", .staple, 265, 8.5, 3.2, 50.0, [.gluten], ["吐司"]),
        f("oats", "燕麦片（干）", .staple, 380, 13.0, 7.0, 66.0, [.gluten], ["燕麦"]),
        f("quinoa", "藜麦（熟）", .staple, 120, 4.4, 1.9, 21.0),
        f("sweet_potato", "红薯", .staple, 86, 1.6, 0.1, 20.0, [], ["地瓜", "番薯"]),
        f("potato", "土豆", .staple, 77, 2.0, 0.1, 17.0, [], ["马铃薯", "洋芋"]),
        f("corn", "玉米", .staple, 106, 4.0, 1.2, 22.8),
        f("yam", "山药", .staple, 57, 1.9, 0.2, 12.4),
        // 肉类（生重）
        f("chicken_breast", "鸡胸肉", .meat, 118, 24.6, 1.9, 0.6, [.poultry]),
        f("chicken_thigh", "鸡腿肉", .meat, 181, 16.0, 13.0, 0, [.poultry]),
        f("chicken_wing", "鸡翅", .meat, 194, 17.4, 11.8, 4.6, [.poultry]),
        f("pork_loin", "猪里脊", .meat, 155, 20.2, 7.9, 0.7, [.pork], ["瘦猪肉"]),
        f("pork_belly", "五花肉", .meat, 349, 7.7, 35.3, 0, [.pork]),
        f("pork_mince", "猪肉末", .meat, 260, 17.0, 21.0, 0, [.pork], ["肉馅", "肉糜"]),
        f("pork_liver", "猪肝", .meat, 129, 19.3, 3.5, 5.0, [.pork, .offal]),
        f("beef_lean", "牛里脊", .meat, 107, 22.2, 0.9, 2.4, [.beef], ["瘦牛肉", "牛柳"]),
        f("beef_brisket", "牛腩", .meat, 290, 17.0, 24.0, 0, [.beef]),
        f("beef_mince", "牛肉末", .meat, 250, 17.5, 20.0, 0, [.beef]),
        f("lamb_slices", "羊肉片", .meat, 203, 19.0, 14.1, 0, [.lamb], ["羊肉"]),
        // 水产
        f("shrimp", "虾仁", .seafood, 93, 18.6, 0.8, 2.8, [.shellfish], ["虾"]),
        f("clam", "蛤蜊", .seafood, 62, 10.0, 1.1, 2.8, [.shellfish], ["花甲"]),
        f("salmon", "三文鱼", .seafood, 208, 20.0, 13.0, 0, [.fish]),
        f("sea_bass", "鲈鱼", .seafood, 105, 18.6, 3.4, 0, [.fish]),
        f("cod", "鳕鱼", .seafood, 82, 18.0, 0.7, 0, [.fish]),
        f("hairtail", "带鱼", .seafood, 127, 17.7, 4.9, 3.1, [.fish]),
        f("tuna_canned", "金枪鱼罐头（水浸）", .seafood, 116, 26.0, 1.0, 0, [.fish], ["吞拿鱼"]),
        // 蛋
        f("egg", "鸡蛋", .egg, 143, 12.6, 9.5, 0.7, [.egg], ["水煮蛋", "煎蛋"]),
        // 豆制品
        f("tofu_firm", "北豆腐", .soy, 98, 12.2, 4.8, 2.0, [.soy], ["老豆腐"]),
        f("tofu_soft", "嫩豆腐", .soy, 57, 6.2, 2.5, 2.6, [.soy], ["内酯豆腐", "南豆腐"]),
        f("dried_tofu", "豆腐干", .soy, 140, 16.2, 3.6, 11.5, [.soy], ["香干"]),
        f("edamame", "毛豆", .soy, 131, 13.1, 5.0, 10.5, [.soy]),
        f("soy_milk", "豆浆（无糖）", .drink, 33, 3.0, 1.6, 1.2, [.soy]),
        // 奶
        f("milk", "牛奶", .dairy, 65, 3.2, 3.5, 4.8, [.dairy], ["全脂牛奶"]),
        f("yogurt", "酸奶（无糖）", .dairy, 70, 3.2, 3.3, 6.0, [.dairy]),
        f("greek_yogurt", "希腊酸奶（脱脂）", .dairy, 59, 10.0, 0.4, 3.6, [.dairy]),
        f("cheddar", "切达奶酪", .dairy, 403, 25.0, 33.0, 1.3, [.dairy], ["芝士"]),
        f("butter", "黄油", .oil, 717, 0.9, 81.0, 0.1, [.dairy]),
        // 蔬菜
        f("tomato", "西红柿", .vegetable, 18, 0.9, 0.2, 3.9, [], ["番茄"]),
        f("cucumber", "黄瓜", .vegetable, 16, 0.7, 0.1, 3.6),
        f("broccoli", "西兰花", .vegetable, 34, 2.8, 0.4, 6.6),
        f("spinach", "菠菜", .vegetable, 23, 2.9, 0.4, 3.6),
        f("lettuce", "生菜", .vegetable, 15, 1.4, 0.2, 2.9),
        f("napa_cabbage", "大白菜", .vegetable, 16, 1.5, 0.2, 3.2, [], ["白菜"]),
        f("choy_sum", "菜心", .vegetable, 25, 2.8, 0.5, 4.0, [], ["青菜", "小油菜"]),
        f("carrot", "胡萝卜", .vegetable, 41, 0.9, 0.2, 9.6),
        f("green_pepper", "青椒", .vegetable, 22, 0.9, 0.2, 4.6, [], ["甜椒", "彩椒"]),
        f("eggplant", "茄子", .vegetable, 25, 1.0, 0.2, 5.9),
        f("onion", "洋葱", .vegetable, 40, 1.1, 0.1, 9.3),
        f("button_mushroom", "口蘑", .vegetable, 22, 3.1, 0.3, 3.3, [], ["蘑菇"]),
        f("shiitake", "香菇", .vegetable, 34, 2.2, 0.5, 6.8, [], ["蘑菇"]),
        f("celery", "芹菜", .vegetable, 16, 0.7, 0.2, 3.0),
        f("bitter_melon", "苦瓜", .vegetable, 19, 1.0, 0.1, 4.9),
        f("winter_melon", "冬瓜", .vegetable, 12, 0.4, 0.2, 2.6),
        f("zucchini", "西葫芦", .vegetable, 17, 1.2, 0.3, 3.1),
        f("bean_sprouts", "豆芽", .vegetable, 18, 2.1, 0.1, 2.9),
        f("green_beans", "四季豆", .vegetable, 31, 1.8, 0.2, 7.0, [], ["豆角"]),
        f("lotus_root", "莲藕", .vegetable, 73, 1.9, 0.2, 16.4, [], ["藕"]),
        f("pumpkin", "南瓜", .vegetable, 26, 1.0, 0.1, 6.5),
        f("kelp", "海带", .vegetable, 13, 1.2, 0.1, 2.1),
        f("wood_ear", "木耳（泡发）", .vegetable, 27, 1.5, 0.2, 6.0),
        f("avocado", "牛油果", .vegetable, 160, 2.0, 14.7, 8.5),
        f("cilantro", "香菜", .vegetable, 23, 2.1, 0.5, 3.7, [.cilantro], ["芫荽"]),
        f("chili", "辣椒", .vegetable, 40, 1.9, 0.4, 8.8, [.spicy], ["小米辣", "干辣椒"]),
        // 水果
        f("apple", "苹果", .fruit, 52, 0.3, 0.2, 13.8),
        f("banana", "香蕉", .fruit, 89, 1.1, 0.3, 22.8),
        f("orange", "橙子", .fruit, 47, 0.9, 0.1, 11.8),
        f("blueberry", "蓝莓", .fruit, 57, 0.7, 0.3, 14.5),
        f("strawberry", "草莓", .fruit, 32, 0.7, 0.3, 7.7),
        f("watermelon", "西瓜", .fruit, 31, 0.6, 0.2, 7.6),
        f("grape", "葡萄", .fruit, 69, 0.7, 0.2, 18.0),
        f("kiwi", "猕猴桃", .fruit, 61, 1.1, 0.5, 14.7, [], ["奇异果"]),
        // 坚果与种子
        f("peanut", "花生", .nut, 567, 25.8, 49.2, 16.1, [.peanut]),
        f("almond", "杏仁", .nut, 579, 21.2, 49.9, 21.6, [.treeNut], ["巴旦木"]),
        f("walnut", "核桃", .nut, 654, 15.2, 65.2, 13.7, [.treeNut]),
        f("cashew", "腰果", .nut, 553, 18.2, 43.9, 30.2, [.treeNut]),
        f("sesame_seed", "芝麻", .nut, 573, 17.7, 49.7, 23.4, [.sesame]),
        f("peanut_butter", "花生酱", .condiment, 588, 25.0, 50.0, 20.0, [.peanut]),
        f("sesame_paste", "芝麻酱", .condiment, 618, 19.2, 52.7, 22.7, [.sesame], ["麻酱"]),
        // 油与调味
        f("oil", "食用油", .oil, 884, 0, 100, 0, [], ["植物油", "菜籽油", "花生油"]),
        f("olive_oil", "橄榄油", .oil, 884, 0, 100, 0),
        f("sesame_oil", "香油", .oil, 884, 0, 100, 0, [.sesame], ["芝麻油"]),
        f("soy_sauce", "酱油", .condiment, 53, 8.0, 0.1, 4.9, [.soy, .gluten], ["生抽", "老抽"]),
        f("oyster_sauce", "蚝油", .condiment, 51, 1.4, 0.3, 11.0, [.shellfish]),
        f("doubanjiang", "豆瓣酱", .condiment, 178, 13.6, 6.8, 17.1, [.soy, .gluten, .spicy], ["郫县豆瓣"]),
        f("cooking_wine", "料酒", .condiment, 63, 0, 0, 5.0, [.alcohol]),
        f("ketchup", "番茄酱", .condiment, 101, 1.0, 0.1, 27.0),
        f("sugar", "白糖", .condiment, 387, 0, 0, 100),
        f("vinegar", "醋", .condiment, 31, 2.0, 0, 5.0, [.gluten]),
        f("starch", "淀粉", .condiment, 350, 0.3, 0.1, 86.0),
        f("honey", "蜂蜜", .condiment, 304, 0.3, 0, 82.0),
        f("mayonnaise", "蛋黄酱", .condiment, 680, 1.0, 75.0, 0.6, [.egg], ["沙拉酱"]),
        f("curry_roux", "咖喱块", .condiment, 512, 6.5, 34.0, 45.0, [.gluten]),
        f("black_pepper_sauce", "黑椒汁", .condiment, 90, 1.5, 2.0, 16.0, [.soy, .gluten]),
        // 饮品
        f("cola", "含糖汽水", .drink, 43, 0, 0, 10.6, [], ["可乐", "雪碧"]),
        f("orange_juice", "橙汁", .drink, 45, 0.7, 0.2, 10.4, [], ["果汁"]),
        f("black_coffee", "黑咖啡", .drink, 2, 0.1, 0, 0, [], ["美式"]),
        f("latte", "拿铁", .drink, 45, 2.5, 2.4, 3.6, [.dairy]),
        f("milk_tea", "奶茶", .drink, 60, 0.8, 1.8, 10.5, [.dairy]),
        f("beer", "啤酒", .drink, 43, 0.5, 0, 3.6, [.alcohol, .gluten]),
        // 常见成品（按整份估算，含烹调用油）
        f("pork_bun", "猪肉包子", .dish, 227, 7.3, 10.0, 28.0, [.gluten, .pork, .soy], ["肉包"]),
        f("dumplings", "猪肉水饺", .dish, 200, 8.0, 8.0, 24.0, [.gluten, .pork, .soy], ["饺子"]),
        f("egg_fried_rice", "蛋炒饭", .dish, 185, 5.0, 6.5, 26.0, [.egg]),
        f("pizza", "披萨", .dish, 266, 11.0, 10.0, 33.0, [.gluten, .dairy]),
        f("burger", "牛肉汉堡", .dish, 254, 13.0, 11.0, 26.0, [.gluten, .beef, .dairy, .egg, .sesame], ["汉堡"]),
        f("fries", "薯条", .dish, 312, 3.4, 15.0, 41.0),
        f("fried_chicken", "炸鸡", .dish, 260, 19.0, 15.0, 11.0, [.poultry, .gluten, .egg]),
    ])
}
