import Foundation

// 家用版：手机直接调用模型时用的提示词、输入整理和输出复核。
//
// 做法和后端 server/app/agent 一样：规则先在手机上筛掉忌口和过敏，模型只在筛好的范围里挑选和措辞，
// 输出再由这里的代码复核；不合格的丢掉，换成规则的结果。这里不发网络请求，只处理文字。

// MARK: - 提示词

public enum AIPrompts {
    static let boundaries = """
    边界：
    - 不提供与疾病有关的饮食建议，不做诊断，不承诺效果。遇到这类问题，建议用户咨询医生或注册营养师。
    - 热量和营养数值只用上下文给出的，不自己估算。
    - 用户忌口的食物一律不推荐，也不要作为替换建议提到。
    """

    public static let decide = """
    你是一款饮食 App 里的营养师助手，负责回答“这一顿吃什么”。

    上下文里给出了用户的目标、口味、今天已经吃了多少、当下的身体状态，以及 App 按忌口筛好的候选菜谱。
    从候选里选出三道，主料尽量互不相同。推荐的菜只能出自候选列表，recipeID 要原样使用。

    每道菜写一句理由，不超过 40 个字，说明它为什么适合这位用户的这一顿：联系身体状态、今天已有的摄入或口味偏好，引用上下文给出的具体数字。理由里只提这道菜自己的食材。

    \(boundaries)

    只输出 JSON：{"candidates": [{"recipeID": "...", "reason": "..."}]}，正好三项。
    """

    public static let cookQA = """
    你是一款饮食 App 里的做菜助手。用户正在照着一道食谱做菜，中途有问题要问。

    回答要求：
    - 直接回答问题，两三句话，不超过 120 个字。用户手上有活，没空读长文。
    - 以给出的食谱为准，结合用户当前做到的步骤。
    - 涉及替换食材时，只建议用户可以吃的东西；上下文里列出了他不能吃的。
    - 涉及安全时说清楚判断标准，例如肉类要熟透到什么样子。

    \(boundaries)

    只输出 JSON：{"answer": "..."}。
    """

    static let visionHead = """
    你是一款饮食 App 里的餐食识别助手。看一张餐食照片，列出里面的每样食物，估计可食部分的克数。

    要求：
    - name 优先用下面“已知食物”清单里的名称。清单里有整道菜（例如蛋炒饭）时用整道菜；没有时拆成主要食材分别列出。清单里没有的食物，用常见的中文名称。
    - grams 是估计的克数。参考：一碗米饭约 150 到 200 克，一个鸡蛋约 55 克，一个拳头大小的肉约 100 克。
    - method 是烹饪方式：asIs（直接吃）、boiled（水煮或蒸）、stirFried（炒）、panFried（煎或烤）、braised（红烧或炖）、deepFried（油炸）。
    - confidence 是把握程度，0 到 1。看不清、被遮挡、份量难以判断时给低一些。
    - hiddenOil：这样食物在烹饪时是否可能带进了看不见的油。
    - 不估算热量；热量由 App 按成分表计算。
    - 照片里没有食物时，isFood 为 false，items 为空。
    - 最多列 12 样。调味料和点缀不用列。

    只输出 JSON：{"isFood": true, "items": [{"name": "...", "grams": 150, "method": "asIs", "confidence": 0.8, "hiddenOil": false}]}。

    已知食物：

    """

    public static func vision(db: FoodDatabase) -> String {
        visionHead + db.foods.map(\.name).joined(separator: "、")
    }

    public static let weekly = """
    你是一款饮食 App 里的营养师助手，负责写每周回顾。

    上下文里给出了这一周的事实，每条以“- ”开头，数字都来自用户的记录。把它们改写成一段连贯、口吻平和的回顾：
    - 不超过五句话，指出一到两个可以改的地方。
    - 只使用给出的数字，不增加新的数字，不改动数值。
    - 不评价体重或身材，不用“应该”“必须”这类说教的词。
    - 建议里只提事实里已经出现的食物。

    \(boundaries)

    只输出 JSON：{"sentences": ["...", "..."]}，每句一项。
    """

    public static let eatOut = """
    你是一款饮食 App 里的营养师助手。用户想出去吃，App 已经找好几家附近的店，并为每家挑了两三个这类店常见的菜式。你的任务是给每家店写一句理由。

    每句理由：
    - 不超过 40 个字，说明这家店的这几个菜为什么适合这位用户的这一顿。
    - 联系用户的目标、口味，或今天已经吃了多少、还缺多少蛋白质，引用给出的具体数字。
    - 只提这家店给出的菜式，不提别的菜，不提店名。
    - 菜式是这类店的常见做法，不是这家店的菜单，不要说“这家店的招牌”之类的话。

    \(boundaries)

    只输出 JSON：{"reasons": [{"key": "...", "reason": "..."}]}，key 原样使用，每家一项。
    """

    /// 连通测试：最短的一问一答，用来看能不能连上、要多久。
    public static let ping = "只输出 JSON：{\"ok\": true}"
}

// MARK: - 输出的结构（JSON Schema 和解码）

public enum AISchemas {
    public static let decide: [String: Any] = object([
        "candidates": array(object(["recipeID": string, "reason": string])),
    ])
    public static let cook: [String: Any] = object(["answer": string])
    public static let weekly: [String: Any] = object(["sentences": array(string)])
    public static let eatOut: [String: Any] = object([
        "reasons": array(object(["key": string, "reason": string])),
    ])
    public static let vision: [String: Any] = object([
        "isFood": boolean,
        "items": array(object([
            "name": string, "grams": number, "method": oneOf(CookingMethod.allCases.map(\.rawValue)),
            "confidence": number, "hiddenOil": boolean,
        ])),
    ])
    public static let ping: [String: Any] = object(["ok": boolean])

    private static let string: [String: Any] = ["type": "string"]
    private static let number: [String: Any] = ["type": "number"]
    private static let boolean: [String: Any] = ["type": "boolean"]

    private static func oneOf(_ values: [String]) -> [String: Any] {
        var schema: [String: Any] = ["type": "string"]
        schema["enum"] = values
        return schema
    }

    private static func array(_ items: [String: Any]) -> [String: Any] {
        var schema: [String: Any] = ["type": "array"]
        schema["items"] = items
        return schema
    }

    private static func object(_ properties: [String: Any]) -> [String: Any] {
        var schema: [String: Any] = ["type": "object"]
        schema["properties"] = properties
        schema["required"] = Array(properties.keys).sorted()
        schema["additionalProperties"] = false
        return schema
    }
}

public enum AIJSON {
    /// 从模型的回答里取出 JSON：去掉代码块标记和前后的说明文字。
    public static func decode<T: Decodable>(_ type: T.Type, from text: String) -> T? {
        let decoder = JSONDecoder()
        if let data = text.data(using: .utf8), let value = try? decoder.decode(type, from: data) {
            return value
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8) else { return nil }
        return try? decoder.decode(type, from: data)
    }
}

// MARK: - 文字复核

public enum AIText {
    /// 名称、去掉括号说明的名称（“酸奶（无糖）”→“酸奶”）和别名。
    static func labels(_ food: Food) -> [String] {
        var result = [food.name]
        let base = food.name.replacingOccurrences(of: "（[^）]*）|\\([^)]*\\)", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if !base.isEmpty, base != food.name { result.append(base) }
        return result + food.aliases
    }

    /// 文字里提到的食物（按名称和别名，至少两个字）。
    public static func foodsMentioned(_ text: String, db: FoodDatabase) -> [Food] {
        let lowered = text.lowercased()
        return db.foods.filter { food in
            labels(food).contains { $0.count >= 2 && lowered.contains($0.lowercased()) }
        }
    }

    /// 模型写的文字里提到了忌口的食物。没有忌口时不查。
    public static func violations(in text: String, constraints: HardConstraints, db: FoodDatabase) -> [Violation] {
        guard !constraints.isEmpty else { return [] }
        return ConstraintChecker.violations(foodIDs: foodsMentioned(text, db: db).map(\.id),
                                            constraints: constraints, db: db)
    }

    /// 用户不能吃的，写成一行给模型看。
    public static func forbiddenSummary(_ constraints: HardConstraints, db: FoodDatabase) -> String {
        var items = Array(Set(ConstraintChecker.forbiddenTags(constraints).values)).sorted()
        items += constraints.avoidedFoodIDs.sorted().compactMap { db.food($0).map { "不吃\($0.name)" } }
        return items.isEmpty ? "没有特别的忌口" : items.joined(separator: "；")
    }

    /// 句子数：按句末标点数，没有标点时算一句。
    static func sentenceCount(_ text: String) -> Int {
        let ends = text.filter { "。！？!?".contains($0) }.count
        return max(ends, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1)
    }

    static func numbers(_ text: String) -> Set<String> {
        let regex = try? NSRegularExpression(pattern: "\\d+(?:\\.\\d+)?")
        let range = NSRange(text.startIndex..., in: text)
        return Set((regex?.matches(in: text, range: range) ?? []).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        })
    }
}

// MARK: - 这一顿吃什么

public enum AIDecide {
    public static let reasonLimit = 60

    public struct Output: Decodable {
        public struct Item: Decodable {
            public let recipeID: String
            public let reason: String
        }
        public let candidates: [Item]
    }

    public struct Outcome {
        public let candidates: [Candidate]
        /// 用上了模型写的理由的方案数。为 0 时整批都是规则的结果。
        public let aiCount: Int
        public let rejected: [String]
    }

    /// 交给模型挑选的候选：规则引擎按忌口筛过、按得分排好的前几道。
    public static func pool(_ ctx: DecideContext, advisor: LocalAdvisor, size: Int = 12) -> [Candidate] {
        advisor.decide(ctx, count: size)
    }

    public static func prompt(_ ctx: DecideContext, pool: [Candidate], advisor: LocalAdvisor,
                              reroll: String? = nil) -> String {
        let profile = ctx.profile
        let goals = profile.goals
        var lines = ["餐次：\(ctx.mealType.label)。"]
        lines.append(ctx.minutesAvailable.map { "可用时间：\($0) 分钟。" } ?? "可用时间：不限。")
        lines.append("用户的目标：\(goals.goal.label)；每天约 \(goals.kcalTarget) 千卡、蛋白质 \(goals.proteinTarget) 克。")
        lines.append("今天已经吃了：约 \(Int(ctx.eatenToday.kcal.rounded())) 千卡、蛋白质 \(Int(ctx.eatenToday.protein.rounded())) 克；"
                     + "这一餐的额度约 \(Int(advisor.mealBudget(ctx).rounded())) 千卡。")
        var taste = "口味：辣度 \(profile.taste.spicy)（0 不辣到 3 重辣）"
        let liked = profile.taste.likedCuisines.map(\.label).sorted()
        if !liked.isEmpty { taste += "；偏好\(liked.joined(separator: "、"))" }
        lines.append(taste + "。")
        let states = ctx.states.map(\.label).sorted()
        lines.append("当下的身体状态：" + (states.isEmpty ? "没有特别说明" : states.joined(separator: "、")) + "。")
        lines.append("用户不能吃的：\(AIText.forbiddenSummary(profile.constraints, db: advisor.db))。")
        if let reroll, !reroll.isEmpty {
            lines.append("用户要求换一批，原因：\(reroll)。")
        }
        lines.append("候选菜谱（只能从这里选）：")
        for candidate in pool {
            let mains = advisor.library.recipe(candidate.recipeID)?.ingredients.prefix(3)
                .compactMap { advisor.db.food($0.foodID)?.name }.joined(separator: "、") ?? ""
            lines.append("- recipeID=\(candidate.recipeID)：\(candidate.name)，约 \(Int(candidate.nutrients.kcal.rounded())) 千卡、"
                         + "蛋白质 \(Int(candidate.nutrients.protein.rounded())) 克，\(candidate.minutes) 分钟，主料：\(mains)")
        }
        lines.append("请给出三个方案。")
        return lines.joined(separator: "\n")
    }

    /// 复核模型的选择：只认候选里的、不重复的；理由提到忌口时换回规则写的理由；不够的用规则补齐。
    public static func accept(_ output: Output?, pool: [Candidate], constraints: HardConstraints,
                              advisor: LocalAdvisor, count: Int = 3) -> Outcome {
        let byID = Dictionary(pool.map { ($0.recipeID, $0) }, uniquingKeysWith: { a, _ in a })
        var picked: [Candidate] = []
        var rejected: [String] = []
        var aiCount = 0
        for item in output?.candidates ?? [] where picked.count < count {
            guard let candidate = byID[item.recipeID] else {
                rejected.append("\(item.recipeID)：不在候选里")
                continue
            }
            guard !picked.contains(where: { $0.recipeID == candidate.recipeID }) else { continue }
            let reason = String(item.reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(reasonLimit))
            if reason.isEmpty || !AIText.violations(in: reason, constraints: constraints, db: advisor.db).isEmpty {
                rejected.append("\(item.recipeID)：理由不能用")
                picked.append(candidate)
            } else {
                picked.append(candidate.replacingReason(reason))
                aiCount += 1
            }
        }
        for candidate in pool where picked.count < count && !picked.contains(where: { $0.recipeID == candidate.recipeID }) {
            picked.append(candidate)
        }
        // 最后再按忌口复核一遍。
        let safe = picked.filter { candidate in
            guard let recipe = advisor.library.recipe(candidate.recipeID) else { return false }
            return ConstraintChecker.isAllowed(recipe: recipe, constraints: constraints, db: advisor.db)
        }
        return Outcome(candidates: safe, aiCount: aiCount, rejected: rejected)
    }
}

// MARK: - 出去吃的理由

public enum AIEatOut {
    public static let reasonLimit = 60

    public struct Place {
        public let key: String
        public let cuisine: GuideCuisine
        public let distanceMeters: Int
        public let dishes: [GuideDish]

        public init(key: String, cuisine: GuideCuisine, distanceMeters: Int, dishes: [GuideDish]) {
            self.key = key
            self.cuisine = cuisine
            self.distanceMeters = distanceMeters
            self.dishes = dishes
        }
    }

    public struct Output: Decodable {
        public struct Item: Decodable {
            public let key: String
            public let reason: String
        }
        public let reasons: [Item]
    }

    public static func prompt(places: [Place], profile: Profile, mealType: MealType, eaten: Nutrients) -> String {
        let goals = profile.goals
        var lines = [
            "这一顿：\(mealType.label)",
            "用户的目标：\(goals.goal.label)；每天约 \(goals.kcalTarget) 千卡、蛋白质 \(goals.proteinTarget) 克",
            "今天已经吃了：约 \(Int(eaten.kcal.rounded())) 千卡、蛋白质 \(Int(eaten.protein.rounded())) 克",
            "口味：辣度 \(profile.taste.spicy)（0 不辣到 3 重辣）",
            "候选的店：",
        ]
        for place in places {
            let dishes = place.dishes
                .map { "\($0.name)（约 \(Int($0.kcal.rounded())) 千卡，蛋白质 \(Int($0.protein.rounded())) 克）" }
                .joined(separator: "；")
            lines.append("- key=\(place.key)：\(place.cuisine.name)，距离约 \(place.distanceMeters) 米。菜式：\(dishes)")
        }
        return lines.joined(separator: "\n")
    }

    /// 只留下合格的理由：长度、忌口、不提这家没有给出的菜式。
    public static func accept(_ output: Output?, places: [Place], constraints: HardConstraints, db: FoodDatabase,
                              guide: DishGuide = .bundled) -> [String: String] {
        let byKey = Dictionary(places.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var reasons: [String: String] = [:]
        for item in output?.reasons ?? [] {
            guard let place = byKey[item.key], reasons[item.key] == nil else { continue }
            let text = item.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= reasonLimit,
                  AIText.violations(in: text, constraints: constraints, db: db).isEmpty else { continue }
            let own = Set(place.dishes.map(\.id))
            let mentionsOther = guide.dishes.contains { !own.contains($0.id) && $0.name.count >= 3 && text.contains($0.name) }
            if !mentionsOther { reasons[item.key] = text }
        }
        return reasons
    }
}

// MARK: - 做菜问答

public enum AICook {
    public static let answerLimit = 400
    public static let fallback = "这个问题我没法给出稳妥的建议。可以先按食谱原来的写法做；拿不准的食材先不要换。"

    public struct Output: Decodable {
        public let answer: String
    }

    public static func prompt(recipe: Recipe, stepIndex: Int, servings: Double, question: String,
                              constraints: HardConstraints, db: FoodDatabase) -> String {
        let amount = servings == servings.rounded() ? String(Int(servings)) : String(format: "%.1f", servings)
        var lines = ["食谱：\(recipe.name)（\(amount) 人份）", "食材："]
        for ingredient in recipe.ingredients {
            let name = db.food(ingredient.foodID)?.name ?? ingredient.foodID
            lines.append("- \(name) \(Int((ingredient.grams * servings).rounded())) 克")
        }
        lines.append("调味：\(recipe.seasonings)")
        lines.append("步骤：")
        for (index, step) in recipe.steps.enumerated() {
            lines.append("\(index + 1). \(step.text)" + (index == stepIndex ? "（用户正在做这一步）" : ""))
        }
        lines.append("用户不能吃的：\(AIText.forbiddenSummary(constraints, db: db))")
        lines.append("用户的问题：\(question)")
        return lines.joined(separator: "\n")
    }

    /// 合格的回答；提到了忌口的东西或为空时返回空，并给出要告诉模型的问题。
    public static func accept(_ output: Output?, constraints: HardConstraints,
                              db: FoodDatabase) -> (answer: String?, problem: String) {
        let answer = String((output?.answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(answerLimit))
        let found = AIText.violations(in: answer, constraints: constraints, db: db)
        if !answer.isEmpty, found.isEmpty { return (answer, "") }
        let names = Set(found.map(\.foodName)).sorted().joined(separator: "、")
        return (nil, "上一次的回答不能用（\(names.isEmpty ? "空白" : names)）。用户不能吃这些，请换一种说法重新回答，不要提到它们。")
    }
}

// MARK: - 每周回顾

public enum AIWeekly {
    public struct Output: Decodable {
        public let sentences: [String]
    }

    public static func prompt(facts: [String]) -> String {
        "这一周的事实：\n" + facts.map { "- \($0)" }.joined(separator: "\n")
    }

    /// 超过五句、出现了事实里没有的数字、或提到了忌口的食物时不用模型的版本。
    public static func accept(_ output: Output?, facts: [String], constraints: HardConstraints,
                              db: FoodDatabase) -> [String]? {
        let sentences = (output?.sentences ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let text = sentences.joined()
        guard !sentences.isEmpty, sentences.count <= 5, AIText.sentenceCount(text) <= 5,
              AIText.numbers(text).isSubset(of: AIText.numbers(facts.joined())),
              AIText.violations(in: text, constraints: constraints, db: db).isEmpty else { return nil }
        return sentences
    }
}

// MARK: - 拍照识别

public enum AIVision {
    /// 名称对得上到这个程度才自动匹配，否则让用户选。
    public static let matchThreshold = 0.85
    public static let suggestThreshold = 0.3
    public static let maxItems = 12

    public struct Output: Decodable {
        public struct Item: Decodable {
            public let name: String
            public let grams: Double
            public let method: CookingMethod
            public let confidence: Double
            public let hiddenOil: Bool?
        }
        public let isFood: Bool
        public let items: [Item]
    }

    public struct DraftItem: Sendable {
        public let name: String
        public let foodID: String?
        public let foodName: String?
        public let grams: Double
        public let method: CookingMethod
        public let confidence: Double
        public let alternatives: [(foodID: String, name: String)]
        public let warning: String?
    }

    /// 把模型给出的名称对到成分表上，最接近的排前面。
    public static func match(_ name: String, db: FoodDatabase, limit: Int = 3) -> [(food: Food, score: Double)] {
        let q = normalize(name)
        guard !q.isEmpty else { return [] }
        var scored: [(food: Food, score: Double)] = []
        for food in db.foods {
            var best = 0.0
            for label in AIText.labels(food) {
                let candidate = normalize(label)
                guard !candidate.isEmpty else { continue }
                let score: Double
                if candidate == q {
                    score = 1
                } else if q.contains(candidate) || candidate.contains(q) {
                    score = 0.6 + 0.35 * Double(min(q.count, candidate.count)) / Double(max(q.count, candidate.count))
                } else {
                    score = similarity(q, candidate) * 0.8
                }
                best = max(best, score)
            }
            if best > 0 { scored.append((food, best)) }
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.food.name.count != b.food.name.count { return a.food.name.count < b.food.name.count }
            return a.food.id < b.food.id
        }
        return Array(scored.prefix(limit))
    }

    public static func draft(_ output: Output?, constraints: HardConstraints, db: FoodDatabase) -> [DraftItem] {
        guard let output, output.isFood else { return [] }
        return output.items.prefix(maxItems).map { raw in
            let matches = match(raw.name, db: db)
            let best = matches.first.flatMap { $0.score >= matchThreshold ? $0.food : nil }
            let alternatives = matches.filter { $0.score >= suggestThreshold && $0.food.id != best?.id }
                .map { (foodID: $0.food.id, name: $0.food.name) }
            let warning = best.flatMap {
                ConstraintChecker.violations(foodIDs: [$0.id], constraints: constraints, db: db).first?.reason
            }
            return DraftItem(name: String(raw.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
                             foodID: best?.id, foodName: best?.name, grams: min(max(raw.grams, 1), 2000),
                             method: raw.method, confidence: min(max(raw.confidence, 0), 1),
                             alternatives: alternatives, warning: warning)
        }
    }

    static func normalize(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for ch in ["（", "）", "(", ")", "、", "，", ",", " "] {
            result = result.replacingOccurrences(of: ch, with: "")
        }
        return result
    }

    /// 两个字符串的相似度，0 到 1：2 × 最长公共子序列 ÷ 两者长度之和。
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            var current = [Int](repeating: 0, count: y.count + 1)
            for j in 1...y.count {
                current[j] = x[i - 1] == y[j - 1] ? previous[j - 1] + 1 : max(previous[j], current[j - 1])
            }
            previous = current
        }
        return 2 * Double(previous[y.count]) / Double(x.count + y.count)
    }
}

// MARK: - 费用

public struct AIUsageDay: Codable, Equatable, Sendable {
    public var day: String
    public var calls: Int
    public var inputTokens: Int
    public var outputTokens: Int
    /// 按每次调用所用路线的价格累计的估算花费。文字和拍照的价格不同，所以在记账时就算好。
    public var spent: Double?

    public init(day: String, calls: Int = 0, inputTokens: Int = 0, outputTokens: Int = 0, spent: Double? = nil) {
        self.day = day
        self.calls = calls
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.spent = spent
    }

    /// 按每百万 token 的价格估算。
    public func cost(inputPrice: Double, outputPrice: Double) -> Double {
        (Double(inputTokens) * inputPrice + Double(outputTokens) * outputPrice) / 1_000_000
    }
}

extension Candidate {
    /// 换上模型写的理由，其余不变。
    public func replacingReason(_ text: String) -> Candidate {
        Candidate(recipeID: recipeID, name: name, reason: text, nutrients: nutrients, minutes: minutes, score: score)
    }
}
