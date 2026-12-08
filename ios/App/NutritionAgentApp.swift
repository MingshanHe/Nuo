import SwiftUI

@main
struct NutritionAgentApp: App {
    @State private var store: AppStore
    @State private var backend: Backend
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    init() {
        let arguments = ProcessInfo.processInfo.arguments
        // 界面测试用内存库，不碰真实数据。
        let persistence: Persistence = arguments.contains("-uiTesting")
            ? InMemoryPersistence()
            : SwiftDataPersistence.makeDefault()
        let store = AppStore(persistence: persistence)
        // 测试真实存储时，先清空上一次留下的数据。
        if arguments.contains("-resetData") {
            store.deleteAllData()
        }
        if arguments.contains("-demoData") {
            store.seedDemoData()
        }
        _store = State(initialValue: store)
        // 测试时令牌和同步进度只放在内存里，不碰钥匙串。
        let ephemeral = arguments.contains("-uiTesting") || arguments.contains("-resetData")
        _backend = State(initialValue: Backend(baseURL: AppConfig.apiBaseURL, store: store, ephemeral: ephemeral))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(backend)
                .tint(Theme.accent)
                // 启动和每次回到前台时：确认身份、取功能开关、同步。
                .onChange(of: scenePhase, initial: true) { _, phase in
                    guard phase == .active else { return }
                    Task { await backend.activate() }
                }
        }
    }
}
