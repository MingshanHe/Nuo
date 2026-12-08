import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if store.profile.onboardingDone {
                MainTabView()
            } else {
                OnboardingView()
            }
        }
        .animation(.default, value: store.profile.onboardingDone)
    }
}

/// 底部四个标签页：今天、记录、轨迹、我。
struct MainTabView: View {
    @State private var selection = 0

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
    }
}
