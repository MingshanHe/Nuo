import SwiftUI

/// AI 数据共享的说明：发给谁、发什么、不同意会怎样。同意页和“我”页共用。
struct AIConsentText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            item("building.2", "发给谁",
                 "Anthropic 的 Claude 模型，经由 Nuo 的服务器。Anthropic 按其商业服务条款处理这些数据。")
            item("doc.text", "发什么",
                 "完成这一件事需要的内容：饮食目标、忌口和口味，你同意收集的身体信息和状态，当天的饮食记录，候选的菜谱或菜式，你提问的文字；拍照识别时还有缩小后的照片。不发送姓名、邮箱和位置。")
            item("sparkles", "用在哪里",
                 "这顿吃什么的推荐和理由、做菜途中的提问、拍照识别、每周回顾、出去吃的推荐理由。模型只负责挑选和措辞，忌口由代码逐项校验。")
            item("hand.raised", "不同意会怎样",
                 "所有功能照常可用：推荐和回顾由手机上的规则给出，拍照改为手动添加，做菜途中不能提问。")
            item("arrow.uturn.backward", "随时可以改",
                 "在“我 › 隐私与数据”里随时打开或关闭。关闭后不再发送。")
        }
    }

    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).frame(width: 28).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

/// 第一次用到 AI 功能之前问一次。不选就不能关掉：必须明确同意或不同意。
struct AIConsentSheet: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("使用 AI 功能前，需要你单独同意").font(.title3.bold())
                    Text("Nuo 的部分功能由 AI 模型完成，为此要把一些数据交给第三方的模型服务。")
                        .font(.subheadline)
                    Card { AIConsentText() }
                    Link("隐私政策", destination: AppConfig.privacyPolicyURL).font(.footnote)
                }
                .padding(20)
            }
            .background(Theme.screen)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button("同意并使用 AI") { store.setAIConsent(true) }
                        .buttonStyle(PrimaryButtonStyle())
                        .accessibilityIdentifier("aiConsent.agree")
                    Button("不同意，只用手机上的规则") { store.setAIConsent(false) }
                        .buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("aiConsent.decline")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Theme.screen)
            }
            .navigationTitle("AI 功能")
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled()
    }
}
