import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(Backend.self) private var backend

    var body: some View {
        Group {
            if store.profile.onboardingDone {
                MainTabView()
            } else {
                OnboardingView()
            }
        }
        .animation(.default, value: store.profile.onboardingDone)
        .overlay {
            if backend.needsUpdate {
                UpdateRequiredView(storeURL: backend.appStoreURL)
            }
        }
    }
}

/// 后端不再支持这个版本时挡住界面。本机的记录不受影响，更新后照常可用。
struct UpdateRequiredView: View {
    let storeURL: URL?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.app")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("需要更新")
                .font(.title2.bold())
            Text("这个版本已经停止支持。更新到最新版本后继续使用，你的记录都还在。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let storeURL {
                Link("去 App Store 更新", destination: storeURL)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

/// 底部四个标签页：今天、记录、轨迹、我。
struct MainTabView: View {
    @Environment(AppStore.self) private var store
    @Environment(Backend.self) private var backend
    @State private var selection = 0

    /// 后端开放了 AI 功能、而用户还没表态时，先问一次 AI 数据共享的同意。
    private var askAIConsent: Binding<Bool> {
        Binding(get: { backend.offersAI && store.aiConsent == nil }, set: { _ in })
    }

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack { TodayView() }
                .tabItem { Label("今天", systemImage: "sun.max") }
                .tag(0)
            NavigationStack { LogView() }
                .tabItem { Label("记录", systemImage: "plus.circle") }
                .tag(1)
            NavigationStack { TrackView() }
                .tabItem { Label("轨迹", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(2)
            NavigationStack { AccountView() }
                .tabItem { Label("我", systemImage: "person") }
                .tag(3)
        }
        .sheet(isPresented: askAIConsent) {
            AIConsentSheet()
        }
    }
}
