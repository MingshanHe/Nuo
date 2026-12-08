import Foundation
import Security

/// 令牌存放的地方。正式运行时是钥匙串；界面测试时只放在内存里。
protocol TokenStore: AnyObject {
    func load() -> AuthTokens?
    func save(_ tokens: AuthTokens?)
}

final class KeychainTokenStore: TokenStore {
    private let service: String
    private let account = "tokens"

    /// 不同的后端地址各存各的，换后端时不会拿错令牌。
    init(host: String) {
        service = "app.nutritionagent.tokens." + host
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func load() -> AuthTokens? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(AuthTokens.self, from: data)
    }

    func save(_ tokens: AuthTokens?) {
        SecItemDelete(query as CFDictionary)
        guard let tokens, let data = try? JSONEncoder().encode(tokens) else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}

final class MemoryTokenStore: TokenStore {
    private var tokens: AuthTokens?
    func load() -> AuthTokens? { tokens }
    func save(_ tokens: AuthTokens?) { self.tokens = tokens }
}
