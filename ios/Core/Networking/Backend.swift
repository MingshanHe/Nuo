import Foundation
import Observation
import NutritionCore

/// 同步进度，存在本机。
struct SyncState: Codable {
    /// 这份进度属于哪个账户。换了账户就从头来。
    var userID: String?
    var cursor = 0
    /// 还没上传的改动：种类 → 记录编号 → 修改时间。
    var dirty: [String: [String: Date]] = [:]
    /// 还没上传的删除。
    var deleted: [String: [String: Date]] = [:]
    var profileChangedAt: Date?
    /// 换账户后的第一次同步先看云端有没有画像，再决定用哪一份；定下来之后为真。
    var profileSettled = false
}

/// App 与后端之间的一层：账户、功能开关、同步。
///
/// 数据先写在手机上（AppStore），这里负责把改动推到云端、把别的设备的改动取回来。
/// 没有配置后端地址时什么都不做，App 运行在本机模式。
@MainActor
@Observable
final class Backend {
    enum SyncStatus: Equatable {
        case idle
        case syncing
        case synced(Date)
        case failed(String)
    }

    let client: APIClient?
    /// 家用版：手机直接调用模型。其他版本为空。
    let family: FamilyAI?
    private let store: AppStore
    private let stateURL: URL?
    @ObservationIgnored private var state = SyncState()
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var weeklyCache: (key: String, review: WeeklyReview)?
    @ObservationIgnored private var activating = false

    private(set) var account: AuthTokens?
    private(set) var config: ServerConfig?
    private(set) var syncStatus: SyncStatus = .idle

    /// ephemeral：界面测试时令牌和同步进度只放在内存里。
    init(baseURL: URL?, store: AppStore, ephemeral: Bool) {
        self.store = store
        family = AppConfig.isFamily ? FamilyAI(store: store) : nil
        if let baseURL {
            let host = (baseURL.host ?? "default") + (baseURL.port.map { "-\($0)" } ?? "")
            let tokenStore: TokenStore = ephemeral ? MemoryTokenStore() : KeychainTokenStore(host: host)
            client = APIClient(baseURL: baseURL, tokenStore: tokenStore, deviceID: store.settings.guestID)
            stateURL = ephemeral ? nil : Self.stateFile(host: host)
        } else {
            client = nil
            stateURL = nil
        }
        if let stateURL, let data = try? Data(contentsOf: stateURL),
           let saved = try? JSONDecoder().decode(SyncState.self, from: data) {
            state = saved
        }
        store.onLocalChange = { [weak self] change in
            self?.note(change)
        }
    }

    private static func stateFile(host: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("sync-\(host).json")
    }

    private func saveState() {
        guard let stateURL, let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }

    // MARK: 功能开关

    var isEnabled: Bool { client != nil }
    var isSignedIn: Bool { account?.isGuest == false }
    /// 以下各项为真，表示后端当前可以用模型来做；为假时用本机的规则版本。
    /// 家用版由手机直接调用模型，打开、填了密钥、没到每日上限时可用。
    var canDecide: Bool { config?.features.decide == true || familyReady }
    var canAskCook: Bool { config?.features.cookQA == true || familyReady }
    var canRecognizePhoto: Bool { config?.features.photo == true || family?.canRecognize == true }
    var canReviewWeekly: Bool { config?.features.weeklyReview == true || familyReady }
    private var familyReady: Bool { family?.isReady == true }
    /// 服务端可以代为请求 Google 地图找店。
    var googlePlacesAvailable: Bool { client != nil && config?.features.googlePlaces == true }

    // MARK: 订阅

    /// 服务端可以确认订阅时才显示购买入口。
    var subscriptionsAvailable: Bool { client != nil && config?.features.subscriptions == true }
    /// 后端确认过、还没到期的订阅。
    var isSubscribed: Bool { config?.subscribed == true }
    var paidUntil: Date? { isSubscribed ? config?.paidUntil : nil }
    /// 购买时附带的账户编号，App Store 的通知可以据此找到账户。
    var accountToken: UUID? { account.flatMap { UUID(uuidString: $0.userID) } }

    /// 把 App Store 签名的交易交给后端确认，然后刷新功能开关和限额。
    func verifyPurchase(_ signedTransaction: String) async throws {
        guard let client else { throw APIError.offline }
        _ = try await client.verifyPurchase(signedTransaction: signedTransaction)
        if let fresh = try? await client.config() {
            config = fresh
        }
    }

    /// 后端要求的最低版本高于当前 App 时为真，界面挡住并提示更新。
    var needsUpdate: Bool {
        guard let minimum = config?.minAppVersion,
              let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return false }
        return AppVersion.isOlder(current, than: minimum)
    }

    var appStoreURL: URL? { config?.appStoreURL.flatMap { URL(string: $0) } }

    /// 模型生成内容的标注。后端在用内置的演示模型时如实说明。
    var aiLabel: String {
        if family != nil { return "AI 生成" }
        return config?.demoModels == true ? "演示模型生成" : "AI 生成"
    }

    /// 推荐来源的标注。
    func sourceLabel(engine: String) -> String {
        switch engine {
        case LocalAdvisor.engineName: return "本机规则引擎生成"
        case "rules": return "规则生成"
        default: return aiLabel
        }
    }

    // MARK: 启动与账户

    /// App 启动和回到前台时调用。已经在进行时不重复。
    func activate() async {
        guard !activating else { return }
        activating = true
        defer { activating = false }
        await start()
    }

    /// 确认身份、取配置、同步。连不上时保持本机模式。
    func start() async {
        guard let client else { return }
        do {
            account = try await client.ensureSession()
            config = try await client.config()
        } catch {
            // 连不上后端：功能开关保持上一次的值（首次为关闭），本机功能照常可用。
        }
        await syncNow()
    }

    func signInWithApple(identityToken: String, authorizationCode: String?) async throws {
        guard let client else { return }
        account = try await client.signInWithApple(identityToken: identityToken, authorizationCode: authorizationCode)
        await start()
    }

    func startEmailSignIn(email: String) async throws {
        try await client?.startEmailSignIn(email: email)
    }

    func verifyEmail(email: String, code: String) async throws {
        guard let client else { return }
        account = try await client.verifyEmail(email: email, code: code)
        await start()
    }

    /// 退出登录。本机的数据留着，之后以游客身份继续用。
    func signOut() async {
        guard let client else { return }
        await client.signOut()
        account = nil
        weeklyCache = nil
        await start()
    }

    /// 删除账户和云端的全部数据。本机的数据由调用方另行清除。
    func deleteAccount() async throws {
        guard let client else { return }
        debounce?.cancel()
        try await client.deleteAccount()
        account = nil
        weeklyCache = nil
        state = SyncState()
        saveState()
        syncStatus = .idle
    }

    // MARK: 调用模型的功能

    /// 今天吃什么。后端不可用时返回空，由调用方改用本机的规则引擎。
    func decide(mealType: MealType, minutes: Int?, maxSpicy: Int?, excluded: Set<String>,
                reason: String?) -> AsyncThrowingStream<DecideEvent, Error>? {
        if let family {
            guard family.isReady else { return nil }
            return family.decide(mealType: mealType, minutes: minutes.map { max($0, 5) }, maxSpicy: maxSpicy,
                                 excluded: excluded, reason: reason)
        }
        guard canDecide, let client else { return nil }
        let states = store.todayStates
        let body = DecideBody(
            mealType: mealType, minutesAvailable: minutes.map { max($0, 5) }, maxSpicy: maxSpicy,
            states: BodyState.allCases.filter { states.contains($0) },
            excludedRecipeIDs: Array(excluded.sorted().prefix(80)), rerollReason: reason,
            tzOffsetMinutes: TimeZone.current.secondsFromGMT() / 60
        )
        return AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                // 先把还没上传的改动推上去：后端是按云端的画像和记录来挑的。
                await self.pushPending()
                do {
                    for try await event in client.decide(body) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func askCook(recipeID: String, stepIndex: Int, servings: Int, question: String) async throws -> CookAnswer {
        if let family {
            return try await family.askCook(recipeID: recipeID, stepIndex: stepIndex, servings: servings, question: question)
        }
        guard let client else { throw APIError.offline }
        await pushPending()
        return try await client.askCook(CookAskBody(recipeID: recipeID, stepIndex: stepIndex,
                                                    servings: Double(servings), question: question))
    }

    private func pushPending() async {
        if hasOutgoing { await syncNow() }
    }

    func recognizePhoto(jpeg: Data) async throws -> PhotoDraft {
        if let family { return try await family.recognize(jpeg: jpeg) }
        guard let client else { throw APIError.offline }
        return try await client.recognizePhoto(jpeg: jpeg)
    }

    /// 后端生成的每周回顾。同一天、同样的记录天数只取一次，不为每一条新记录都去调用模型；
    /// 取不到时返回空，界面用本机规则的版本。
    func weeklyReview(hideCalories: Bool) async -> WeeklyReview? {
        if let family { return await family.weeklyReview(hideCalories: hideCalories) }
        guard canReviewWeekly, let client else { return nil }
        let day = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let loggedDays = store.summaries(days: 7).filter { $0.mealCount > 0 }.count
        let key = "\(Int(day))-\(hideCalories)-\(loggedDays)-\(account?.userID ?? "")"
        if let weeklyCache, weeklyCache.key == key { return weeklyCache.review }
        // 先把本机的记录推上去，回顾才是按最新的记录写的。
        await pushPending()
        guard let review = try? await client.weeklyReview(hideCalories: hideCalories) else { return nil }
        weeklyCache = (key, review)
        return review
    }

    // MARK: 同步

    private func note(_ change: LocalChange) {
        guard client != nil else { return }
        let now = Date()
        switch change {
        case .upsert(let kind, let id):
            state.dirty[kind.rawValue, default: [:]][id.uuidString] = now
            state.deleted[kind.rawValue]?[id.uuidString] = nil
        case .delete(let kind, let id):
            state.dirty[kind.rawValue]?[id.uuidString] = nil
            state.deleted[kind.rawValue, default: [:]][id.uuidString] = now
        case .profile:
            state.profileChangedAt = now
        case .reset:
            state = SyncState()
            weeklyCache = nil
        }
        saveState()
        scheduleSync()
    }

    /// 本机有改动后稍等一下再同步，连续的改动合成一次。
    private func scheduleSync() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// 把本机的改动推上去，把云端的改动取回来。已经在同步时，等它做完（它会再跑一轮）。
    func syncNow() async {
        guard let client else { return }
        if let running {
            syncAgain = true
            await running.value
            return
        }
        let task = Task { await self.performSync(client) }
        running = task
        await task.value
        running = nil
    }

    private func performSync(_ client: APIClient) async {
        syncStatus = .syncing
        do {
            repeat {
                syncAgain = false
                try await runSync(client)
            } while syncAgain
            syncStatus = .synced(Date())
        } catch let error as APIError {
            syncStatus = .failed(error.message)
        } catch {
            syncStatus = .failed("同步没有成功，稍后会再试。")
        }
        saveState()
    }

    private var hasOutgoing: Bool {
        state.dirty.values.contains { !$0.isEmpty } || state.deleted.values.contains { !$0.isEmpty }
            || (state.profileSettled && state.profileChangedAt != nil)
    }

    private func runSync(_ client: APIClient) async throws {
        let tokens = try await client.ensureSession()
        account = tokens
        if state.userID != tokens.userID {
            // 换了账户（第一次使用、登录、退出都算）：从头同步，本机的记录全部并入这个账户。
            state.userID = tokens.userID
            state.cursor = 0
            state.profileSettled = false
            state.profileChangedAt = nil
            markEverythingDirty()
        }

        for _ in 0..<40 {
            let (changes, sent) = outgoing()
            let profileSentAt = state.profileChangedAt
            var envelope: ProfileEnvelope?
            if state.profileSettled, let profileSentAt {
                envelope = ProfileEnvelope(value: store.profile, updatedAt: profileSentAt)
            }
            let response = try await client.sync(SyncRequest(since: state.cursor, changes: changes, profile: envelope))

            // 请求在路上时又改过的记录，仍然留在待上传里。
            clear(sent)
            if envelope != nil, state.profileChangedAt == profileSentAt {
                state.profileChangedAt = nil
            }
            var remoteProfile = response.profile?.value
            if !state.profileSettled {
                state.profileSettled = true
                if remoteProfile?.onboardingDone != true {
                    // 账户里还没有建好的画像：用本机的，下一轮上传。否则以账户里的为准。
                    remoteProfile = nil
                    state.profileChangedAt = state.profileChangedAt ?? Date()
                }
            }
            store.applyRemote(response.changes, profile: remoteProfile)
            state.cursor = response.cursor
            saveState()
            if !response.more, !hasOutgoing { break }
        }
    }

    /// 一次请求里每种记录最多带这么多条，多的留到下一轮。
    private static let batch = 200

    private struct SentMarks {
        var dirty: [String: [String: Date]] = [:]
        var deleted: [String: [String: Date]] = [:]
    }

    private func outgoing() -> (ChangeSet, SentMarks) {
        var sent = SentMarks()
        var set = ChangeSet()
        set.consents = changes(.consents, from: store.consents, sent: &sent)
        set.meals = changes(.meals, from: store.meals, sent: &sent)
        set.waters = changes(.waters, from: store.waters, sent: &sent)
        set.weights = changes(.weights, from: store.weights, sent: &sent)
        set.states = changes(.states, from: store.states, sent: &sent)
        set.recommendations = changes(.recommendations, from: store.recommendations, sent: &sent)
        set.feedback = changes(.feedback, from: store.feedback, sent: &sent)
        return (set, sent)
    }

    private func changes<Value: Codable & Identifiable>(_ kind: SyncKind, from records: [Value],
                                                        sent: inout SentMarks) -> [Change<Value>] where Value.ID == UUID {
        var result: [Change<Value>] = []
        let name = kind.rawValue
        for (key, date) in (state.dirty[name] ?? [:]).prefix(Self.batch) {
            guard let id = UUID(uuidString: key), let record = records.first(where: { $0.id == id }) else {
                // 记录已经不在本机了，不用上传。
                state.dirty[name]?[key] = nil
                continue
            }
            result.append(Change(id: id, updatedAt: date, deleted: false, value: record))
            sent.dirty[name, default: [:]][key] = date
        }
        for (key, date) in (state.deleted[name] ?? [:]).prefix(max(0, Self.batch - result.count)) {
            guard let id = UUID(uuidString: key) else {
                state.deleted[name]?[key] = nil
                continue
            }
            result.append(Change(id: id, updatedAt: date, deleted: true, value: nil))
            sent.deleted[name, default: [:]][key] = date
        }
        return result
    }

    private func clear(_ sent: SentMarks) {
        for (name, marks) in sent.dirty {
            for (key, date) in marks where state.dirty[name]?[key] == date {
                state.dirty[name]?[key] = nil
            }
        }
        for (name, marks) in sent.deleted {
            for (key, date) in marks where state.deleted[name]?[key] == date {
                state.deleted[name]?[key] = nil
            }
        }
    }

    /// 把本机现有的记录都标成待上传。修改时间取记录自己的时间：
    /// 账户里已有更新版本（或已经删除）的记录不会被本机的旧版本盖掉。
    private func markEverythingDirty() {
        mark(.meals, store.meals) { $0.date }
        mark(.waters, store.waters) { $0.date }
        mark(.weights, store.weights) { $0.date }
        mark(.states, store.states) { $0.date }
        mark(.recommendations, store.recommendations) { $0.date }
        mark(.feedback, store.feedback) { $0.date }
        mark(.consents, store.consents) { $0.date }
    }

    private func mark<Value: Identifiable>(_ kind: SyncKind, _ records: [Value], date: (Value) -> Date)
    where Value.ID == UUID {
        var marks = state.dirty[kind.rawValue] ?? [:]
        for record in records {
            let key = record.id.uuidString
            marks[key] = max(marks[key] ?? .distantPast, date(record))
        }
        state.dirty[kind.rawValue] = marks
    }
}
