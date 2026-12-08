import Foundation

public enum RecipeTag: String, Codable, CaseIterable, Sendable {
    /// 汤、粥、汤面这类带汤水的。
    case soup
    /// 温和好消化。
    case gentle
    /// 清淡少油。
    case light
    /// 酸甜开胃。
    case appetizing
    /// 值得花时间的一顿。
    case treat
    /// 不用开火。
    case noCook
}

public struct Ingredient: Codable, Equatable, Sendable, Identifiable {
    public var id: String { foodID }
    public let foodID: String
    /// 一人份的克数。
    public let grams: Double
    public let note: String?
}

public struct RecipeStep: Codable, Equatable, Sendable {
    public let text: String
    public let timerSeconds: Int?
}

public struct Recipe: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let emoji: String
    public let summary: String
    public let cuisine: Cuisine
    public let spicy: Int
    public let richness: Int
    public let minutes: Int
    public let difficulty: Int
    public let equipment: Set<Equipment>
    public let mealTypes: Set<MealType>
    public let tags: Set<RecipeTag>
    public let ingredients: [Ingredient]
    /// 不计入营养的调味：盐、葱姜蒜、胡椒等。
    public let seasonings: String
    public let steps: [RecipeStep]
    public let tip: String?
}

public struct RecipeLibrary: Sendable {
    public let recipes: [Recipe]
    private let byID: [String: Recipe]

    public init(recipes: [Recipe]) {
        self.recipes = recipes
        self.byID = Dictionary(recipes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public func recipe(_ id: String) -> Recipe? { byID[id] }
}

/// 缺食材时的替代建议。
public enum Substitutions {
    private static let hints: [String: String] = [
        "chicken_breast": "可换去皮鸡腿肉或虾仁",
        "chicken_thigh": "可换鸡胸肉，少煮两分钟",
        "pork_loin": "可换鸡胸肉或牛里脊",
        "pork_mince": "可换牛肉末；不吃肉可换切碎的香菇",
        "beef_lean": "可换猪里脊或鸡胸肉",
        "beef_brisket": "可换牛腱；用高压锅可省一半时间",
        "lamb_slices": "可换牛肉片",
        "shrimp": "可换鸡胸肉丁或北豆腐",
        "salmon": "可换鳕鱼或鸡胸肉",
        "sea_bass": "可换鳕鱼或其他白肉鱼",
        "tofu_firm": "可换豆腐干",
        "tofu_soft": "可换北豆腐，口感更扎实",
        "broccoli": "可换菜心或四季豆",
        "choy_sum": "可换菠菜或生菜",
        "tomato": "可换罐装番茄",
        "green_pepper": "可换西葫芦或洋葱",
        "rice": "可换糙米饭或半个馒头",
        "quinoa": "可换糙米饭",
        "noodles_dry": "可换意面，多煮几分钟",
        "pasta_dry": "可换挂面，少煮几分钟",
        "doubanjiang": "没有就用酱油加一点辣椒",
        "curry_roux": "可换咖喱粉加一勺淀粉",
        "avocado": "可省略，或换一小把坚果",
        "walnut": "可换其他坚果，过敏就省略",
        "yogurt": "可换牛奶或无糖豆浆",
        "wholewheat_bread": "可换白面包或馒头片",
        "shiitake": "可换口蘑",
        "button_mushroom": "可换香菇",
        "black_pepper_sauce": "可换酱油加现磨黑胡椒",
        "millet_congee": "可换白粥",
        "pumpkin": "可换红薯或山药",
    ]

    public static func hint(for foodID: String) -> String? { hints[foodID] }
}

// MARK: - 内置食谱库（自编，一人份）

private func ing(_ id: String, _ grams: Double, _ note: String? = nil) -> Ingredient {
    Ingredient(foodID: id, grams: grams, note: note)
}

private func step(_ text: String, _ timer: Int? = nil) -> RecipeStep {
    RecipeStep(text: text, timerSeconds: timer)
}

private let mainMeals: Set<MealType> = [.lunch, .dinner]

extension RecipeLibrary {
    public static let seed = RecipeLibrary(recipes: [
        Recipe(
            id: "tomato_egg_rice", name: "番茄炒蛋盖饭", emoji: "🍅", summary: "酸甜下饭，十五分钟上桌",
            cuisine: .home, spicy: 0, richness: 1, minutes: 15, difficulty: 1,
            equipment: [.wok], mealTypes: mainMeals, tags: [.appetizing],
            ingredients: [ing("egg", 110, "2 个"), ing("tomato", 200, "2 个中等大小"), ing("oil", 10), ing("sugar", 3), ing("rice", 200, "一碗")],
            seasonings: "盐、葱花",
            steps: [
                step("番茄切块，鸡蛋加一小撮盐打散。"),
                step("热锅下一半的油，倒入蛋液，凝固成大块后盛出。", 60),
                step("下剩下的油，放番茄和糖，中火炒到出汁变软。", 180),
                step("倒回鸡蛋翻匀，加盐调味，撒葱花。", 30),
                step("盛在米饭上。"),
            ],
            tip: "番茄多炒一会儿，出汁了才下饭。"
        ),
        Recipe(
            id: "chicken_broccoli_rice", name: "鸡胸肉西兰花饭", emoji: "🥦", summary: "高蛋白、少油，备餐也合适",
            cuisine: .western, spicy: 0, richness: 0, minutes: 20, difficulty: 1,
            equipment: [.wok], mealTypes: mainMeals, tags: [.light],
            ingredients: [ing("chicken_breast", 150), ing("broccoli", 150), ing("olive_oil", 8), ing("soy_sauce", 8), ing("rice", 150)],
            seasonings: "盐、黑胡椒、蒜",
            steps: [
                step("鸡胸肉切成一口大小，用酱油、盐和黑胡椒抓匀。", 300),
                step("西兰花掰小朵，沸水里焯一下捞出。", 90),
                step("平底锅烧热下油，鸡肉平铺，煎到两面金黄。", 240),
                step("加蒜末和西兰花翻炒半分钟，尝一下咸淡。", 30),
                step("配米饭装盘。"),
            ],
            tip: "鸡胸肉别煎太久，中间刚变白就关火，余温会让它熟透。"
        ),
        Recipe(
            id: "mapo_tofu_rice", name: "麻婆豆腐饭", emoji: "🌶️", summary: "麻辣鲜香，非常下饭",
            cuisine: .sichuan, spicy: 3, richness: 2, minutes: 20, difficulty: 2,
            equipment: [.wok], mealTypes: mainMeals, tags: [],
            ingredients: [ing("tofu_firm", 250), ing("pork_mince", 50), ing("doubanjiang", 15, "一大勺"), ing("oil", 12), ing("starch", 3), ing("rice", 200)],
            seasonings: "花椒粉、蒜、葱花、盐",
            steps: [
                step("豆腐切小块，放进加了盐的沸水里煮一下，捞出沥干。", 120),
                step("热锅下油，把肉末炒到变色出油。", 120),
                step("加豆瓣酱和蒜末，小火炒出红油。", 60),
                step("加小半碗水和豆腐，轻轻推匀，中火煮入味。", 240),
                step("淀粉加水调开，淋入勾芡，撒花椒粉和葱花。", 30),
                step("盛在米饭上。"),
            ],
            tip: "豆腐先在盐水里煮过，不容易碎，也没有豆腥味。"
        ),
        Recipe(
            id: "steamed_sea_bass", name: "清蒸鲈鱼配米饭", emoji: "🐟", summary: "清淡鲜嫩，几乎不用技巧",
            cuisine: .cantonese, spicy: 0, richness: 0, minutes: 20, difficulty: 1,
            equipment: [.steamer], mealTypes: mainMeals, tags: [.light, .gentle],
            ingredients: [ing("sea_bass", 250, "净肉约半条"), ing("soy_sauce", 10), ing("oil", 8), ing("rice", 150)],
            seasonings: "姜丝、葱丝",
            steps: [
                step("鱼身两面各划两刀，盘底和鱼身上铺姜丝。"),
                step("水烧开后放入蒸锅，大火蒸。", 480),
                step("倒掉盘里的汤水，换上新的葱丝，淋酱油。"),
                step("把油烧到冒烟，浇在葱丝上。", 60),
                step("配米饭吃。"),
            ],
            tip: "水开后再放鱼，时间才准；蒸出来的汤水有腥味，要倒掉。"
        ),
        Recipe(
            id: "pepper_pork_rice", name: "青椒肉丝盖饭", emoji: "🫑", summary: "家常快手，荤素都有",
            cuisine: .home, spicy: 1, richness: 1, minutes: 20, difficulty: 2,
            equipment: [.wok], mealTypes: mainMeals, tags: [],
            ingredients: [ing("pork_loin", 100), ing("green_pepper", 150), ing("oil", 12), ing("soy_sauce", 8), ing("starch", 3), ing("rice", 200)],
            seasonings: "盐、蒜、姜",
            steps: [
                step("里脊切丝，用酱油和淀粉抓匀。", 300),
                step("青椒去籽切丝。"),
                step("热锅下油，肉丝滑散炒到变色，盛出。", 90),
                step("用锅里的底油炒青椒，加一点盐，炒到断生。", 90),
                step("倒回肉丝翻匀，盛在米饭上。", 30),
            ],
            tip: "肉丝顺着纹路切，炒的时候不容易碎。"
        ),
        Recipe(
            id: "tomato_beef_brisket", name: "番茄炖牛腩", emoji: "🍲", summary: "软烂浓郁，值得等的一锅",
            cuisine: .home, spicy: 0, richness: 2, minutes: 100, difficulty: 2,
            equipment: [.pot], mealTypes: mainMeals, tags: [.treat, .soup],
            ingredients: [ing("beef_brisket", 200), ing("tomato", 300, "3 个"), ing("potato", 100), ing("onion", 50), ing("oil", 8), ing("rice", 150)],
            seasonings: "盐、姜片、八角",
            steps: [
                step("牛腩切块，冷水下锅，煮开后撇去浮沫，捞出洗净。", 300),
                step("番茄切块，洋葱切丝，土豆切滚刀块。"),
                step("锅里下油，炒香洋葱，放一半番茄炒出汁。", 180),
                step("放牛腩、姜片和八角，加热水没过，小火炖。", 3600),
                step("加土豆和剩下的番茄，再炖到土豆软。", 900),
                step("加盐调味，配米饭。"),
            ],
            tip: "番茄分两次放：先放的煮出汤底，后放的保留口感。"
        ),
        Recipe(
            id: "shrimp_broccoli", name: "蒜蓉西兰花炒虾仁", emoji: "🦐", summary: "清爽高蛋白，十五分钟",
            cuisine: .cantonese, spicy: 0, richness: 0, minutes: 15, difficulty: 1,
            equipment: [.wok], mealTypes: mainMeals, tags: [.light],
            ingredients: [ing("shrimp", 150), ing("broccoli", 200), ing("oil", 10), ing("rice", 150)],
            seasonings: "蒜、盐、白胡椒",
            steps: [
                step("虾仁用盐和白胡椒抓匀。西兰花掰小朵，沸水焯一下。", 90),
                step("热锅下油，爆香蒜末，下虾仁炒到卷曲变红。", 90),
                step("加西兰花翻炒，加盐调味。", 60),
                step("配米饭装盘。"),
            ],
            tip: "虾仁变色就够了，炒久了会老。"
        ),
        Recipe(
            id: "millet_pumpkin_congee", name: "小米南瓜粥配水煮蛋", emoji: "🎃", summary: "温和好消化，肠胃不舒服时的选择",
            cuisine: .home, spicy: 0, richness: 0, minutes: 30, difficulty: 1,
            equipment: [.pot], mealTypes: [.breakfast, .lunch, .dinner], tags: [.gentle, .soup, .light],
            ingredients: [ing("millet_congee", 400, "约 50 克干小米煮成"), ing("pumpkin", 100), ing("egg", 55, "1 个")],
            seasonings: "不用调味",
            steps: [
                step("小米淘洗一遍，南瓜去皮切小块。"),
                step("水烧开，放小米和南瓜，转小火，偶尔搅一下。", 1500),
                step("另起一锅，鸡蛋冷水下锅，水开后煮熟。", 480),
                step("粥煮到浓稠，配水煮蛋。"),
            ],
            tip: "水开后再下小米，不容易糊底。"
        ),
        Recipe(
            id: "chicken_mushroom_congee", name: "香菇鸡肉粥", emoji: "🥣", summary: "热乎乎的一碗，感冒时也吃得下",
            cuisine: .cantonese, spicy: 0, richness: 0, minutes: 35, difficulty: 1,
            equipment: [.pot], mealTypes: [.breakfast, .lunch, .dinner], tags: [.gentle, .soup, .light],
            ingredients: [ing("congee", 400, "约 50 克大米煮成"), ing("chicken_breast", 80), ing("shiitake", 40)],
            seasonings: "盐、姜丝、白胡椒、葱花",
            steps: [
                step("大米加水煮开，转小火熬成粥。", 1500),
                step("鸡胸肉切丝，用盐和白胡椒抓匀；香菇切片。"),
                step("粥里放香菇和姜丝煮一会儿。", 180),
                step("下鸡丝搅散，变白后再煮一分钟，加盐，撒葱花。", 120),
            ],
            tip: "有剩饭的话用剩饭煮，十分钟就能成粥。"
        ),
        Recipe(
            id: "tomato_egg_noodles", name: "番茄鸡蛋面", emoji: "🍜", summary: "一锅出，连汤带面",
            cuisine: .home, spicy: 0, richness: 1, minutes: 15, difficulty: 1,
            equipment: [.pot], mealTypes: [.breakfast, .lunch, .dinner], tags: [.soup, .appetizing, .gentle],
            ingredients: [ing("noodles_dry", 80), ing("egg", 55, "1 个"), ing("tomato", 200), ing("choy_sum", 80), ing("oil", 6)],
            seasonings: "盐、葱花",
            steps: [
                step("番茄切块。锅里下油，把番茄炒到出汁。", 150),
                step("加两碗水煮开，下面条。", 240),
                step("放青菜，淋入打散的鸡蛋，轻轻推开。", 60),
                step("加盐调味，撒葱花。"),
            ],
            tip: "蛋液淋下去先别搅，等几秒再推，蛋花才成片。"
        ),
        Recipe(
            id: "salmon_quinoa_bowl", name: "香煎三文鱼藜麦碗", emoji: "🍣", summary: "优质脂肪和蛋白质，一个碗搞定",
            cuisine: .western, spicy: 0, richness: 1, minutes: 20, difficulty: 2,
            equipment: [.wok], mealTypes: mainMeals, tags: [.treat],
            ingredients: [ing("salmon", 150), ing("quinoa", 150), ing("broccoli", 100), ing("olive_oil", 6)],
            seasonings: "盐、黑胡椒、柠檬",
            steps: [
                step("三文鱼擦干，两面撒盐和黑胡椒。"),
                step("西兰花掰小朵，焯水。", 90),
                step("平底锅烧热下油，鱼皮朝下煎。", 180),
                step("翻面再煎，到侧面只剩中间一线粉色。", 120),
                step("藜麦铺底，放上鱼和西兰花，挤一点柠檬汁。"),
            ],
            tip: "下锅前把鱼擦干，鱼皮才煎得脆。"
        ),
        Recipe(
            id: "avocado_egg_sandwich", name: "牛油果鸡蛋三明治", emoji: "🥪", summary: "十分钟的早餐",
            cuisine: .western, spicy: 0, richness: 1, minutes: 10, difficulty: 1,
            equipment: [.pot], mealTypes: [.breakfast, .snack], tags: [.light],
            ingredients: [ing("wholewheat_bread", 70, "2 片"), ing("egg", 55, "1 个"), ing("avocado", 60, "半个"), ing("tomato", 50)],
            seasonings: "盐、黑胡椒",
            steps: [
                step("鸡蛋冷水下锅，水开后煮熟，过凉水剥壳。", 480),
                step("牛油果压成泥，加盐和黑胡椒。"),
                step("面包抹上牛油果泥，放切片的鸡蛋和番茄，合上。"),
            ],
            tip: "牛油果按下去微微发软就是熟了。"
        ),
        Recipe(
            id: "oat_yogurt_bowl", name: "燕麦酸奶水果碗", emoji: "🥣", summary: "不用开火，五分钟",
            cuisine: .western, spicy: 0, richness: 0, minutes: 5, difficulty: 1,
            equipment: [], mealTypes: [.breakfast, .snack], tags: [.noCook, .light],
            ingredients: [ing("oats", 40), ing("yogurt", 200), ing("banana", 80), ing("blueberry", 50), ing("walnut", 10)],
            seasonings: "不用调味",
            steps: [
                step("燕麦片倒进碗里，加酸奶拌匀，放几分钟泡软。", 180),
                step("香蕉切片，和蓝莓、核桃一起铺在上面。"),
            ],
            tip: "前一晚拌好放冰箱，早上直接吃。"
        ),
        Recipe(
            id: "winter_melon_tofu_soup", name: "冬瓜豆腐汤配米饭", emoji: "🍵", summary: "清淡的一汤一饭",
            cuisine: .cantonese, spicy: 0, richness: 0, minutes: 20, difficulty: 1,
            equipment: [.pot], mealTypes: mainMeals, tags: [.soup, .light, .gentle],
            ingredients: [ing("winter_melon", 250), ing("tofu_soft", 150), ing("shiitake", 30), ing("sesame_oil", 3), ing("rice", 150)],
            seasonings: "盐、姜片、白胡椒、葱花",
            steps: [
                step("冬瓜去皮切片，豆腐切块，香菇切片。"),
                step("水里放姜片和香菇煮开，下冬瓜。", 300),
                step("放豆腐，煮到冬瓜透明。", 180),
                step("加盐和白胡椒，淋香油，撒葱花，配米饭。"),
            ],
            tip: "冬瓜切薄一点，熟得快。"
        ),
        Recipe(
            id: "tofu_greens_stirfry", name: "香菇青菜烧豆腐", emoji: "🥬", summary: "纯素也能吃够蛋白质",
            cuisine: .home, spicy: 0, richness: 1, minutes: 20, difficulty: 1,
            equipment: [.wok], mealTypes: mainMeals, tags: [.light],
            ingredients: [ing("tofu_firm", 200), ing("choy_sum", 150), ing("shiitake", 50), ing("oil", 10), ing("soy_sauce", 8), ing("rice", 150)],
            seasonings: "盐、蒜",
            steps: [
                step("豆腐切厚片，香菇切片，青菜洗净。"),
                step("热锅下油，豆腐煎到两面金黄。", 240),
                step("放蒜和香菇炒香，加酱油和小半碗水，煮两分钟。", 120),
                step("放青菜炒到变软，加盐调味，配米饭。", 60),
            ],
            tip: "豆腐下锅后先别动，定型了再翻面。"
        ),
        Recipe(
            id: "chicken_curry_rice", name: "咖喱鸡肉饭", emoji: "🍛", summary: "一锅炖，浓郁暖胃",
            cuisine: .japanese, spicy: 1, richness: 2, minutes: 35, difficulty: 1,
            equipment: [.pot], mealTypes: mainMeals, tags: [.treat],
            ingredients: [ing("chicken_thigh", 150), ing("potato", 100), ing("carrot", 60), ing("onion", 60), ing("curry_roux", 25, "1 小块"), ing("oil", 5), ing("rice", 200)],
            seasonings: "不用另外调味",
            steps: [
                step("鸡腿肉、土豆、胡萝卜切块，洋葱切丝。"),
                step("锅里下油，洋葱炒软，放鸡肉炒到变色。", 180),
                step("加土豆、胡萝卜和水，水刚没过食材，煮开后转小火。", 900),
                step("关火，放咖喱块搅到融化，再开小火煮到浓稠。", 300),
                step("浇在米饭上。"),
            ],
            tip: "咖喱块要关火再放，不然容易结块糊底。"
        ),
        Recipe(
            id: "tomato_pasta", name: "番茄蘑菇意面", emoji: "🍝", summary: "素的，但很有满足感",
            cuisine: .western, spicy: 0, richness: 1, minutes: 20, difficulty: 1,
            equipment: [.pot, .wok], mealTypes: mainMeals, tags: [.appetizing],
            ingredients: [ing("pasta_dry", 90), ing("tomato", 250), ing("button_mushroom", 60), ing("onion", 40), ing("olive_oil", 10)],
            seasonings: "盐、蒜、黑胡椒",
            steps: [
                step("水烧开加盐，下意面，按包装时间煮。", 540),
                step("番茄切丁，口蘑切片，洋葱切碎。"),
                step("平底锅下油，炒香洋葱和蒜，放口蘑炒软。", 120),
                step("放番茄，加一勺煮面水，煮成酱。", 300),
                step("意面捞进酱里拌匀，加盐和黑胡椒。", 60),
            ],
            tip: "煮面水带淀粉，加一勺进酱里，更容易挂在面上。"
        ),
        Recipe(
            id: "black_pepper_beef_rice", name: "黑椒牛柳饭", emoji: "🥩", summary: "高蛋白，脂肪不高",
            cuisine: .western, spicy: 1, richness: 1, minutes: 20, difficulty: 2,
            equipment: [.wok], mealTypes: mainMeals, tags: [],
            ingredients: [ing("beef_lean", 150), ing("onion", 80), ing("green_pepper", 60), ing("oil", 10), ing("black_pepper_sauce", 20), ing("starch", 3), ing("rice", 150)],
            seasonings: "盐、现磨黑胡椒",
            steps: [
                step("牛里脊逆着纹路切条，用淀粉、一点油和黑胡椒抓匀。", 300),
                step("洋葱和青椒切条。"),
                step("锅烧到很热再下油，牛肉滑炒到变色，盛出。", 60),
                step("炒洋葱和青椒到断生。", 90),
                step("倒回牛肉，加黑椒汁翻匀，配米饭。", 30),
            ],
            tip: "牛肉逆纹切、大火快炒，才嫩。"
        ),
        Recipe(
            id: "hot_sour_potato", name: "酸辣土豆丝配米饭", emoji: "🥔", summary: "酸辣开胃，没胃口时也能吃",
            cuisine: .sichuan, spicy: 2, richness: 1, minutes: 15, difficulty: 2,
            equipment: [.wok], mealTypes: mainMeals, tags: [.appetizing],
            ingredients: [ing("potato", 250), ing("green_pepper", 30), ing("chili", 3), ing("oil", 10), ing("vinegar", 10), ing("rice", 150)],
            seasonings: "盐、花椒、蒜",
            steps: [
                step("土豆切细丝，泡在水里洗掉淀粉，沥干。", 120),
                step("热锅下油，小火炸香花椒和辣椒。", 30),
                step("转大火，下土豆丝和青椒丝快炒。", 120),
                step("沿锅边淋醋，加盐翻匀出锅，配米饭。", 20),
            ],
            tip: "土豆丝泡水去掉淀粉，炒出来才脆。"
        ),
        Recipe(
            id: "air_fryer_wings", name: "空气炸锅鸡翅配时蔬", emoji: "🍗", summary: "不用油，外皮焦香",
            cuisine: .western, spicy: 0, richness: 2, minutes: 30, difficulty: 1,
            equipment: [.airFryer], mealTypes: mainMeals, tags: [.treat],
            ingredients: [ing("chicken_wing", 250, "约 5 个"), ing("broccoli", 100), ing("corn", 100), ing("soy_sauce", 8)],
            seasonings: "盐、黑胡椒、蒜粉",
            steps: [
                step("鸡翅两面划刀，用酱油、盐、黑胡椒和蒜粉抓匀。", 600),
                step("空气炸锅 190 度，鸡翅铺开烤。", 600),
                step("翻面，把西兰花和玉米放在旁边，再烤。", 480),
                step("装盘。"),
            ],
            tip: "鸡翅擦干再腌，烤出来皮更脆。"
        ),
        Recipe(
            id: "shrimp_steamed_egg", name: "虾仁蒸蛋配米饭", emoji: "🍮", summary: "嫩滑温和，好消化",
            cuisine: .cantonese, spicy: 0, richness: 0, minutes: 15, difficulty: 1,
            equipment: [.steamer], mealTypes: [.breakfast, .lunch, .dinner], tags: [.gentle, .light],
            ingredients: [ing("egg", 110, "2 个"), ing("shrimp", 60), ing("sesame_oil", 2), ing("soy_sauce", 5), ing("rice", 150)],
            seasonings: "盐、葱花",
            steps: [
                step("鸡蛋打散，加一倍半的温水和一点盐，过筛倒进碗里。"),
                step("盖上盘子，水开后中火蒸。", 420),
                step("放上虾仁，再蒸到虾仁变红。", 180),
                step("淋酱油和香油，撒葱花，配米饭。"),
            ],
            tip: "碗上盖个盘子，蒸出来表面才光滑。"
        ),
        Recipe(
            id: "zucchini_egg_mantou", name: "西葫芦炒蛋配馒头", emoji: "🥒", summary: "清爽的家常素菜",
            cuisine: .northern, spicy: 0, richness: 0, minutes: 15, difficulty: 1,
            equipment: [.wok], mealTypes: [.breakfast, .lunch, .dinner], tags: [.light],
            ingredients: [ing("zucchini", 250), ing("egg", 110, "2 个"), ing("oil", 10), ing("mantou", 100, "1 个")],
            seasonings: "盐、蒜",
            steps: [
                step("西葫芦切薄片，鸡蛋打散。"),
                step("热锅下一半的油，鸡蛋炒成块盛出。", 60),
                step("下剩下的油和蒜，西葫芦炒到变软。", 150),
                step("倒回鸡蛋，加盐翻匀，配馒头。", 30),
            ],
            tip: "西葫芦出水快，盐最后放。"
        ),
        Recipe(
            id: "scallion_lamb_rice", name: "洋葱爆羊肉饭", emoji: "🐑", summary: "大火快炒，香气足",
            cuisine: .northern, spicy: 0, richness: 2, minutes: 15, difficulty: 2,
            equipment: [.wok], mealTypes: mainMeals, tags: [],
            ingredients: [ing("lamb_slices", 150), ing("onion", 100), ing("oil", 10), ing("soy_sauce", 8), ing("rice", 150)],
            seasonings: "盐、孜然、蒜",
            steps: [
                step("羊肉片用酱油抓匀，洋葱切丝。"),
                step("锅烧到冒烟再下油，羊肉大火快炒到变色。", 60),
                step("下洋葱和蒜，炒到洋葱微微变软。", 60),
                step("撒孜然和盐翻匀，配米饭。", 20),
            ],
            tip: "全程大火，从下锅到出锅不超过三分钟。"
        ),
        Recipe(
            id: "chicken_salad", name: "鸡胸肉牛油果沙拉", emoji: "🥗", summary: "轻食，低碳水",
            cuisine: .western, spicy: 0, richness: 0, minutes: 20, difficulty: 1,
            equipment: [.pot], mealTypes: mainMeals, tags: [.light],
            ingredients: [ing("chicken_breast", 150), ing("lettuce", 100), ing("cucumber", 80), ing("tomato", 80), ing("avocado", 50), ing("corn", 50), ing("olive_oil", 8)],
            seasonings: "盐、黑胡椒、柠檬汁",
            steps: [
                step("鸡胸肉冷水下锅，水开后转小火煮。", 480),
                step("关火焖一会儿，捞出放凉，撕成丝。", 300),
                step("生菜撕片，黄瓜、番茄、牛油果切块。"),
                step("所有食材放进大碗，淋橄榄油和柠檬汁，加盐和黑胡椒拌匀。"),
            ],
            tip: "鸡胸肉煮好后焖着放凉，比直接煮熟更嫩。"
        ),
    ])
}
