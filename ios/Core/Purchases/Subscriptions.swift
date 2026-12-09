import Foundation
import Observation
import StoreKit

/// App Store 订阅（Nuo Pro）：监听交易，把 App Store 签名的凭证交给后端确认。
///
/// 付费与否以后端为准（ServerConfig.subscribed）：后端验证凭证后放开每天的 AI 次数。
/// 凭证交给后端之前不结束交易，没确认成功的下次启动会再交一次。
@MainActor
@Observable
final class Subscriptions {
    /// 商品编号：包名加后缀，要和 App Store Connect 里建的一致。年订阅在前。
    static var productIDs: [String] {
        let base = Bundle.main.bundleIdentifier ?? "app.nutritionagent.global"
        return ["\(base).pro.yearly", "\(base).pro.monthly"]
    }

    /// 最近一次没确认成功的原因，界面上可以给用户看。
    private(set) var lastError: String?

    @ObservationIgnored private var updates: Task<Void, Never>?
    @ObservationIgnored private weak var backend: Backend?

    /// App 启动时调用一次：开始监听续期、家人共享、在别的设备上买的、需要家长批准的交易。
    func start(backend: Backend) {
        self.backend = backend
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                await self?.handle(result)
            }
        }
    }

    /// 手机上有有效的订阅、后端却不知道时（换了账户、通知没到）补交凭证。启动和回到前台时调用。
    func syncEntitlements() async {
        guard let backend, backend.subscriptionsAvailable, !backend.isSubscribed else { return }
        for await result in Transaction.currentEntitlements {
            await handle(result)
        }
    }

    /// 把一笔交易交给后端确认。返回后端是否已确认。
    @discardableResult
    func handle(_ result: VerificationResult<Transaction>) async -> Bool {
        guard case .verified(let transaction) = result, Self.productIDs.contains(transaction.productID) else {
            return false
        }
        guard let backend else { return false }
        do {
            try await backend.verifyPurchase(result.jwsRepresentation)
            await transaction.finish()
            lastError = nil
            return true
        } catch let error as APIError {
            lastError = "购买已完成，但服务器还没确认（\(error.message)）。稍后会自动重试，也可以点“恢复购买”。"
        } catch {
            lastError = "购买已完成，但服务器还没确认。稍后会自动重试，也可以点“恢复购买”。"
        }
        return false
    }

    /// 恢复购买：先和 App Store 同步，再把有效的订阅交给后端。返回是否找到并确认了订阅。
    func restore() async throws -> Bool {
        try await StoreKit.AppStore.sync()
        var confirmed = false
        for await result in Transaction.currentEntitlements {
            if await handle(result) {
                confirmed = true
            }
        }
        return confirmed
    }
}
