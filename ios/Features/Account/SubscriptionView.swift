import SwiftUI
import StoreKit

/// Nuo Pro 订阅页。价格、周期、续订说明和购买按钮由 StoreKit 的订阅页给出，
/// 买完后把凭证交给后端确认，后端放开每天的 AI 次数。
struct SubscriptionView: View {
    @Environment(Backend.self) private var backend
    @Environment(Subscriptions.self) private var subscriptions
    @State private var message: String?
    @State private var manage = false
    @State private var restoring = false

    var body: some View {
        Group {
            if !backend.subscriptionsAvailable {
                ContentUnavailableView {
                    Label("现在还不能订阅", systemImage: "sparkles")
                } description: {
                    Text("连上服务器后才能订阅。免费版每天可以用 \(backend.config?.dailyLimit ?? 1) 次 AI，其余时候由规则给出推荐。")
                }
            } else if backend.isSubscribed {
                subscribed
            } else {
                storeView
            }
        }
        .navigationTitle("Nuo Pro")
        .navigationBarTitleDisplayMode(.inline)
        .manageSubscriptionsSheet(isPresented: $manage)
        .alert("订阅", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") {}
        } message: {
            Text(message ?? "")
        }
    }

    private var storeView: some View {
        let token = backend.accountToken
        return SubscriptionStoreView(productIDs: Subscriptions.productIDs) {
            VStack(spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 44))
                    .foregroundStyle(Theme.accent)
                Text("Nuo Pro")
                    .font(.largeTitle.bold())
                VStack(alignment: .leading, spacing: 8) {
                    benefit("fork.knife", "每顿的推荐都由 AI 结合你的目标和今天吃过的来挑")
                    benefit("camera", "拍照识别这一餐")
                    benefit("questionmark.bubble", "做菜途中随时问")
                    benefit("map", "出去吃时，每家店写一句为什么适合你")
                    benefit("calendar", "每周回顾")
                }
                Text("免费版每天可以用 1 次 AI，其余时候由规则给出推荐。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal)
            .accessibilityIdentifier("pro.marketing")
        }
        .subscriptionStoreButtonLabel(.multiline)
        .storeButton(.visible, for: .restorePurchases)
        .subscriptionStorePolicyDestination(url: AppConfig.termsURL, for: .termsOfService)
        .subscriptionStorePolicyDestination(url: AppConfig.privacyPolicyURL, for: .privacyPolicy)
        .inAppPurchaseOptions { _ in
            guard let token else { return [] }
            return [Product.PurchaseOption.appAccountToken(token)]
        }
        .onInAppPurchaseCompletion { _, result in
            await finished(result)
        }
    }

    private var subscribed: some View {
        List {
            Section {
                LabeledContent("状态", value: "已订阅")
                if let date = backend.paidUntil {
                    LabeledContent("本期到", value: date.formatted(date: .long, time: .omitted))
                }
                LabeledContent("每天的 AI 次数", value: "\(backend.config?.dailyLimit ?? 0)")
            } footer: {
                Text("订阅会自动续期。取消或更改请点下面的“管理订阅”，也可以在系统设置的 Apple 账户 › 订阅 里操作。")
            }
            Section {
                Button("管理订阅") { manage = true }
                Button(restoring ? "正在恢复…" : "恢复购买") {
                    Task { await restore() }
                }
                .disabled(restoring)
            }
            Section {
                Link("使用条款", destination: AppConfig.termsURL)
                Link("隐私政策", destination: AppConfig.privacyPolicyURL)
            }
        }
    }

    private func benefit(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text).font(.subheadline)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Theme.accent)
        }
    }

    private func finished(_ result: Result<Product.PurchaseResult, Error>) async {
        switch result {
        case .success(.success(let verification)):
            let confirmed = await subscriptions.handle(verification)
            if !confirmed {
                message = subscriptions.lastError
            }
        case .success(.pending):
            message = "购买在等待批准（例如需要家长同意）。批准后会自动生效。"
        case .failure:
            message = "购买没有完成，请稍后再试。"
        default:
            break
        }
    }

    private func restore() async {
        restoring = true
        defer { restoring = false }
        do {
            let confirmed = try await subscriptions.restore()
            if !confirmed {
                message = subscriptions.lastError ?? "这个 Apple 账户下没有找到有效的订阅。"
            }
        } catch {
            message = "没有恢复成功，请稍后再试。"
        }
    }
}
