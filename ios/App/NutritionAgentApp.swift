import SwiftUI

@main
struct NutritionAgentApp: App {
    @State private var store: AppStore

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
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(Theme.accent)
        }
    }
}
