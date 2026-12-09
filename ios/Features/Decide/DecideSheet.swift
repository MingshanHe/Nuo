import SwiftUI

/// “这顿吃什么”的两个模式：在家做、出去吃。上次用的模式会记住。
struct DecideSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case home, eatOut
        var id: String { rawValue }
        var label: String { self == .home ? "在家做" : "出去吃" }
    }

    @AppStorage("decide.mode") private var mode = Mode.home

    var body: some View {
        Group {
            switch mode {
            case .home: DecideView()
            case .eatOut: EatOutView()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("模式", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Theme.screen)
            .accessibilityIdentifier("decide.mode")
        }
    }
}
