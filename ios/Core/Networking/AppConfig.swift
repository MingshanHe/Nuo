import Foundation

/// 两个构建目标（国际版、国内版）的差异都从这里读，取值来自各自的 xcconfig。
enum AppConfig {
    enum Region: String {
        case global, cn
        var label: String { self == .cn ? "国内版" : "国际版" }
    }

    private static func string(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    static var region: Region { Region(rawValue: string("AppRegion")) ?? .global }

    /// 后端地址。为空时 App 运行在本机模式：数据只存本机，推荐由本机规则引擎给出。
    static var apiBaseURL: URL? {
        #if DEBUG
        // 开发和界面测试时可以用启动参数指到本机的后端：-apiBaseURL http://127.0.0.1:8000
        if let override = UserDefaults.standard.string(forKey: "apiBaseURL"), let url = URL(string: override) {
            return url
        }
        #endif
        let host = string("APIHost")
        guard !host.isEmpty else { return nil }
        return URL(string: "https://\(host)")
    }

    static var isLocalMode: Bool { apiBaseURL == nil }

    /// 家用版：给家人测试用，不连后端，AI 由手机直接调用模型接口。只在 cn-family 分支的国内版构建里打开。
    static var isFamily: Bool { string("AppEdition") == "family" }

    /// 这个版本支持的登录方式；国内版不含 Google 登录。
    static var authProviders: [String] {
        string("AuthProviders").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 隐私政策和使用条款。订阅页和 App Store 的资料里都要能打开。
    /// 使用条款用 Apple 的标准许可协议（EULA）。
    static let privacyPolicyURL = URL(string: "https://mingshanhe.github.io/Nuo/privacy.html")!
    static let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!

    static var version: String {
        let short = string("CFBundleShortVersionString")
        let build = string("CFBundleVersion")
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}
