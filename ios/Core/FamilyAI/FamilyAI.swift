import Foundation
import Observation
import NutritionCore

/// 家用版的 AI：手机直接调用模型，不经过 Nuo 的服务器。
///
/// 和后端的做法一样：规则先按忌口筛好候选，模型只挑选和措辞，代码复核输出；
/// 没有密钥、关掉了、到了每日上限、超时或输出不合格时，一律改用本机规则，界面照常可用。
@MainActor
@Observable
final class FamilyAI {
    private(set) var settings: ModelSettings
    /// 文字用的密钥有了（内置的或手动填的）。
    private(set) var hasKey: Bool
    /// 拍照用的密钥有了：单独填的，或者沿用文字的。
    private(set) var hasVisionKey: Bool
    private(set) var usage: [AIUsageDay]
    /// 最近一次失败的原因，设置页显示。
    private(set) var lastError: String?

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var weeklyCache: (key: String, review: WeeklyReview)?
    /// 打包时内置的设置和密钥。有它时家人不用做任何设置，只能开关 AI。
    @ObservationIgnored let bundled: BundledModelConfig?

    /// 交互的功能（推荐、出去吃）等这么久，到点就改用规则。
    static let quickTimeout: TimeInterval = 45
    /// 拍照识别、做菜问答、每周回顾可以多等一会儿。
    static let slowTimeout: TimeInterval = 90

    private static let settingsKey = "family.model.settings"
    private static let usageKey = "family.model.usage"

    init(store: AppStore, defaults: UserDefaults = .standard, bundled: BundledModelConfig? = BundledModelConfig.shared) {
        self.store = store
        self.defaults = defaults
        self.bundled = bundled
        let saved = defaults.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(ModelSettings.self, from: $0) }
        var initial = saved ?? ModelSettings()
        if let bundled {
            // 内置的设置为准，只保留这台手机上的开关。
            initial = bundled.settings
            initial.enabled = saved?.enabled ?? bundled.settings.enabled
        }
        settings = initial
        usage = defaults.data(forKey: Self.usageKey)
            .flatMap { try? JSONDecoder().decode([AIUsageDay].self, from: $0) } ?? []
        hasKey = false
        hasVisionKey = false
        refreshKeys()
    }

    var isBundled: Bool { bundled != nil }

    private var textKey: String? { bundled?.decodedTextKey ?? ModelKeyStore.load(.text) }
    private var visionKey: String? { bundled?.decodedVisionKey ?? ModelKeyStore.load(.vision) ?? textKey }

    private func refreshKeys() {
        hasKey = textKey != nil
        hasVisionKey = visionKey != nil
    }

    // MARK: 设置

    /// 可以调用模型：打开了、填了密钥、今天还没到上限。
    var isReady: Bool { settings.enabled && hasKey && !reachedCap }
    var canRecognize: Bool { settings.enabled && hasVisionKey && !reachedCap }
    var reachedCap: Bool { today.calls >= settings.dailyCap }

    var today: AIUsageDay { usage.first { $0.day == Self.dayKey(Date()) } ?? AIUsageDay(day: Self.dayKey(Date())) }

    /// 最近 30 天的估算花费，货币见 settings.currency。
    var monthCost: Double {
        usage.suffix(30).reduce(0) { $0 + ($1.spent ?? 0) }
    }

    func update(_ new: ModelSettings) {
        var cleaned = new
        if let bundled {
            // 内置版只能开关。
            cleaned = bundled.settings
            cleaned.enabled = new.enabled
        }
        cleaned.dailyCap = min(max(cleaned.dailyCap, 1), 500)
        settings = cleaned
        weeklyCache = nil
        if let data = try? JSONEncoder().encode(cleaned) { defaults.set(data, forKey: Self.settingsKey) }
    }

    func setKey(_ key: String?, slot: ModelKeyStore.Slot) {
        guard bundled == nil else { return }
        ModelKeyStore.save(key?.trimmingCharacters(in: .whitespacesAndNewlines), slot: slot)
        refreshKeys()
        lastError = nil
    }

    /// 手动单独填了拍照用的密钥。
    var hasOwnVisionKey: Bool { bundled == nil && ModelKeyStore.load(.vision) != nil }

    /// 连通测试：文字和拍照两条路线各问一句最短的话，看能不能连上、要多久。不计入每日次数。
    func testConnection() async -> String {
        guard hasKey else { return "还没有密钥。" }
        var lines: [String] = []
        for (label, vision) in [("文字", false), ("拍照", true)] {
            let route = vision ? settings.vision : settings.text
            do {
                let reply = try await call(system: AIPrompts.ping, user: "测试连接。", vision: vision, schemaName: "ping",
                                           schema: AISchemas.ping, timeout: Self.quickTimeout, countsTowardCap: false)
                lines.append("\(label)（\(route.model)）：连上了，\(String(format: "%.1f", reply.seconds)) 秒，"
                             + "\(reply.inputTokens + reply.outputTokens) 个 token。")
            } catch let error as APIError {
                lines.append("\(label)（\(route.model)）：\(error.message)")
            } catch {
                lines.append("\(label)（\(route.model)）：没有连上。")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: 这一顿吃什么

    func decide(mealType: MealType, minutes: Int?, maxSpicy: Int?, excluded: Set<String>,
                reason: String?) -> AsyncThrowingStream<DecideEvent, Error> {
        let advisor = store.advisor
        let context = DecideContext(
            profile: store.profile, states: store.todayStates, mealType: mealType, minutesAvailable: minutes,
            maxSpicy: maxSpicy, eatenToday: store.todaySummary.intake, recentRecipeIDs: store.recentRecipeIDs,
            excludedRecipeIDs: excluded, now: Date())
        let model = settings.text.model
        return AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                let pool = AIDecide.pool(context, advisor: advisor)
                guard !pool.isEmpty else {
                    continuation.finish(throwing: APIError(status: 0, code: "empty", message: "没有合适的候选。"))
                    return
                }
                continuation.yield(.status("正在请 AI 从 \(pool.count) 道候选里挑…"))
                do {
                    let reply = try await self.call(
                        system: AIPrompts.decide,
                        user: AIDecide.prompt(context, pool: pool, advisor: advisor, reroll: reason),
                        schemaName: "decide", schema: AISchemas.decide, timeout: Self.quickTimeout)
                    let outcome = AIDecide.accept(AIJSON.decode(AIDecide.Output.self, from: reply.text), pool: pool,
                                                  constraints: context.profile.constraints, advisor: advisor)
                    guard outcome.aiCount > 0, !outcome.candidates.isEmpty else {
                        // 模型的输出一条都不能用：交给调用方改用规则。
                        self.lastError = "模型的输出没有通过检查，这次用了规则。"
                        continuation.finish(throwing: APIError(status: 0, code: "rejected", message: "输出不合格"))
                        return
                    }
                    for candidate in outcome.candidates {
                        continuation.yield(.candidate(candidate))
                    }
                    continuation.yield(.done(DecideDone(recommendationID: UUID(), date: Date(), mealType: mealType,
                                                        engine: model, aiGenerated: true, limited: false)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: 出去吃

    /// 每家店的一句理由。拿不到或不合格的店保留规则写的理由。
    func eatOutReasons(cards: [EatOutCard], mealType: MealType) async -> [String: String] {
        guard isReady, !cards.isEmpty else { return [:] }
        let places = cards.enumerated().map { index, card in
            AIEatOut.Place(key: "p\(index)", cuisine: card.cuisine, distanceMeters: Int(card.place.distanceMeters),
                           dishes: card.dishes)
        }
        let profile = store.profile
        guard let reply = try? await call(
            system: AIPrompts.eatOut,
            user: AIEatOut.prompt(places: places, profile: profile, mealType: mealType, eaten: store.todaySummary.intake),
            schemaName: "eat_out", schema: AISchemas.eatOut, timeout: Self.quickTimeout) else { return [:] }
        let accepted = AIEatOut.accept(AIJSON.decode(AIEatOut.Output.self, from: reply.text), places: places,
                                       constraints: profile.constraints, db: store.db)
        // 按卡片编号返回，调用方不用管 key。
        var result: [String: String] = [:]
        for (index, card) in cards.enumerated() {
            if let reason = accepted["p\(index)"] { result[card.id] = reason }
        }
        return result
    }

    // MARK: 做菜问答

    func askCook(recipeID: String, stepIndex: Int, servings: Int, question: String) async throws -> CookAnswer {
        guard let recipe = store.library.recipe(recipeID) else {
            throw APIError(status: 0, code: "recipe", message: "找不到这道菜。")
        }
        let constraints = store.profile.constraints
        var prompt = AICook.prompt(recipe: recipe, stepIndex: stepIndex, servings: Double(servings), question: question,
                                   constraints: constraints, db: store.db)
        for _ in 0..<2 {
            let reply = try await call(system: AIPrompts.cookQA, user: prompt, schemaName: "cook_answer",
                                       schema: AISchemas.cook, timeout: Self.slowTimeout)
            let checked = AICook.accept(AIJSON.decode(AICook.Output.self, from: reply.text), constraints: constraints,
                                        db: store.db)
            if let answer = checked.answer {
                return CookAnswer(answer: answer, engine: settings.text.model, aiGenerated: true)
            }
            // 回答里提到了忌口的东西：告诉模型，重新回答一次。
            prompt += "\n\n" + checked.problem
        }
        // 两次都不合格：不把有风险的内容给用户。
        return CookAnswer(answer: AICook.fallback, engine: "rules", aiGenerated: false)
    }

    // MARK: 拍照识别

    func recognize(jpeg: Data) async throws -> PhotoDraft {
        let reply = try await call(system: AIPrompts.vision(db: store.db), user: "识别这张照片里的食物。", images: [jpeg],
                                   vision: true, schemaName: "photo_food", schema: AISchemas.vision,
                                   timeout: Self.slowTimeout)
        guard let output = AIJSON.decode(AIVision.Output.self, from: reply.text) else {
            throw APIError(status: 0, code: "format", message: "模型的识别结果看不懂。")
        }
        let items = AIVision.draft(output, constraints: store.profile.constraints, db: store.db).map { item in
            PhotoDraft.Item(name: item.name, foodID: item.foodID, foodName: item.foodName, grams: item.grams,
                            method: item.method, oilLevel: .normal, confidence: item.confidence,
                            alternatives: item.alternatives.map { PhotoDraft.Option(foodID: $0.foodID, name: $0.name) },
                            warning: item.warning)
        }
        return PhotoDraft(isFood: output.isFood && !items.isEmpty, items: items, engine: settings.vision.model,
                          aiGenerated: true)
    }

    // MARK: 每周回顾

    /// 同一天、同样的记录天数只取一次。取不到或不合格时返回空，界面用规则的版本。
    func weeklyReview(hideCalories: Bool) async -> WeeklyReview? {
        guard isReady else { return nil }
        let facts = store.weeklyReview()
        guard facts.count >= 2 else { return nil }
        let loggedDays = store.summaries(days: 7).filter { $0.mealCount > 0 }.count
        let key = "\(Self.dayKey(Date()))-\(hideCalories)-\(loggedDays)-\(settings.text.model)"
        if let weeklyCache, weeklyCache.key == key { return weeklyCache.review }
        guard let reply = try? await call(system: AIPrompts.weekly, user: AIWeekly.prompt(facts: facts),
                                          schemaName: "weekly_review", schema: AISchemas.weekly,
                                          timeout: Self.slowTimeout),
              let sentences = AIWeekly.accept(AIJSON.decode(AIWeekly.Output.self, from: reply.text), facts: facts,
                                              constraints: store.profile.constraints, db: store.db) else { return nil }
        let review = WeeklyReview(sentences: sentences, engine: settings.text.model, aiGenerated: true)
        weeklyCache = (key, review)
        return review
    }

    // MARK: 调用与记账

    private func call(system: String, user: String, images: [Data] = [], vision: Bool = false, schemaName: String,
                      schema: [String: Any], timeout: TimeInterval, countsTowardCap: Bool = true) async throws -> ModelReply {
        let route = vision ? settings.vision : settings.text
        guard let key = vision ? visionKey : textKey else {
            throw APIError(status: 0, code: "no_key", message: "还没有模型密钥。")
        }
        if countsTowardCap, reachedCap {
            throw APIError(status: 429, code: "cap", message: "今天的 AI 次数用完了，改用规则。")
        }
        let client = ModelClient(route: route, apiKey: key, strictSchema: settings.strictSchema)
        do {
            let reply = try await client.complete(system: system, user: user, images: images, schemaName: schemaName,
                                                  schema: schema, timeout: timeout)
            record(calls: 1, input: reply.inputTokens, output: reply.outputTokens,
                   spent: route.cost(input: reply.inputTokens, output: reply.outputTokens))
            lastError = nil
            return reply
        } catch let error as APIError {
            // 失败的请求也算一次，避免一直重试把额度耗光。
            record(calls: 1, input: 0, output: 0, spent: 0)
            lastError = error.message
            throw error
        }
    }

    private func record(calls: Int, input: Int, output: Int, spent: Double) {
        let day = Self.dayKey(Date())
        if let index = usage.firstIndex(where: { $0.day == day }) {
            usage[index].calls += calls
            usage[index].inputTokens += input
            usage[index].outputTokens += output
            usage[index].spent = (usage[index].spent ?? 0) + spent
        } else {
            usage.append(AIUsageDay(day: day, calls: calls, inputTokens: input, outputTokens: output, spent: spent))
        }
        usage = Array(usage.suffix(90))
        if let data = try? JSONEncoder().encode(usage) { defaults.set(data, forKey: Self.usageKey) }
    }

    func clearUsage() {
        usage = []
        defaults.removeObject(forKey: Self.usageKey)
    }

    static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
