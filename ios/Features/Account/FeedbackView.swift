import SwiftUI

/// 意见反馈：只发文字和 App 版本，不附带记录和画像。
struct FeedbackView: View {
    @Environment(Backend.self) private var backend
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var sending = false
    @State private var message: String?
    @State private var sent = false

    private static let limit = 2000

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .frame(minHeight: 180)
                    .accessibilityIdentifier("feedback.text")
                    .onChange(of: text) { _, value in
                        if value.count > Self.limit { text = String(value.prefix(Self.limit)) }
                    }
            } header: {
                Text("想说的话")
            } footer: {
                Text("哪里不好用、推荐不合口味、发现了错误，都可以写。只会发送这段文字和 App 版本 \(AppConfig.version)，不附带你的记录。需要回复的话，可以写上联系方式。")
            }

            if let message {
                Section {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("意见反馈")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(sending ? "正在发送…" : "发送") { send() }
                    .disabled(sending || trimmed.isEmpty || sent)
                    .accessibilityIdentifier("feedback.send")
            }
        }
        .alert("收到了，谢谢", isPresented: $sent) {
            Button("好") { dismiss() }
        }
    }

    private func send() {
        sending = true
        message = nil
        Task {
            defer { sending = false }
            do {
                try await backend.sendFeedback(trimmed)
                text = ""
                sent = true
            } catch let error as APIError {
                message = error.message
            } catch {
                message = "没有发送成功，请稍后再试。"
            }
        }
    }
}
