import Foundation
import Security

/// 家用版的模型设置。密钥不在这里，单独放在钥匙串里。
struct ModelSettings: Codable, Equatable {
    /// 兼容 OpenAI 格式的接口地址，到 /v1 为止。
    var baseURL = "https://api.sakana.ai/v1"
    var model = "fugu"
    /// 拍照识别用的模型；留空时和上面相同。
    var visionModel = ""
    var enabled = true
    /// 每天最多调用几次，到了就改用规则，避免花费失控。
    var dailyCap = 20
    /// 每百万 token 的价格（美元），只用来估算花费。
    var inputPrice = 5.0
    var outputPrice = 25.0
    /// 要求模型按 JSON Schema 输出；接口不支持时自动退回普通 JSON 模式。
    var strictSchema = true

    var effectiveVisionModel: String {
        let trimmed = visionModel.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? model : trimmed
    }
}

/// 模型的一次回答。
struct ModelReply {
    var text: String
    var inputTokens: Int
    var outputTokens: Int
    var seconds: Double
}

/// 手机直接调用兼容 OpenAI 格式的 Chat Completions 接口（默认 Sakana Fugu）。不经过 Nuo 的服务器。
struct ModelClient {
    let settings: ModelSettings
    let apiKey: String
    var session: URLSession = .shared

    func complete(system: String, user: String, images: [Data] = [], schemaName: String,
                  schema: [String: Any], timeout: TimeInterval) async throws -> ModelReply {
        do {
            return try await send(system: system, user: user, images: images, schemaName: schemaName, schema: schema,
                                  strict: settings.strictSchema, timeout: timeout)
        } catch let error as APIError where error.status == 400 && settings.strictSchema {
            // 有的接口不认 json_schema：改用普通 JSON 模式再试一次，输出仍由代码复核。
            return try await send(system: system, user: user, images: images, schemaName: schemaName, schema: schema,
                                  strict: false, timeout: timeout)
        }
    }

    private func send(system: String, user: String, images: [Data], schemaName: String, schema: [String: Any],
                      strict: Bool, timeout: TimeInterval) async throws -> ModelReply {
        let trimmed = settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed),
              base.scheme == "https" else {
            throw APIError(status: 0, code: "config", message: "模型接口地址要以 https:// 开头。")
        }
        var request = URLRequest(url: base.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let userContent: Any
        if images.isEmpty {
            userContent = user
        } else {
            var parts: [[String: Any]] = [["type": "text", "text": user]]
            for image in images {
                let url: [String: Any] = ["url": "data:image/jpeg;base64," + image.base64EncodedString()]
                parts.append(["type": "image_url", "image_url": url])
            }
            userContent = parts
        }
        let systemMessage: [String: Any] = ["role": "system", "content": system]
        let userMessage: [String: Any] = ["role": "user", "content": userContent]
        var body: [String: Any] = ["model": images.isEmpty ? settings.model : settings.effectiveVisionModel]
        body["messages"] = [systemMessage, userMessage]
        if strict {
            var format: [String: Any] = ["name": schemaName]
            format["schema"] = schema
            format["strict"] = true
            body["response_format"] = ["type": "json_schema", "json_schema": format] as [String: Any]
        } else {
            body["response_format"] = ["type": "json_object"]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let started = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw APIError(status: 0, code: "timeout", message: "模型这次回答太慢，已改用规则。")
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError(status: 0, code: "offline", message: "连不上模型接口，请检查网络。")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw APIError(status: status, code: "http", message: Self.describe(status: status, data: data))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = message["content"] as? String else {
            throw APIError(status: status, code: "format", message: "模型接口的回答格式不认识。")
        }
        let usage = json["usage"] as? [String: Any]
        return ModelReply(text: text,
                          inputTokens: (usage?["prompt_tokens"] as? Int) ?? (usage?["input_tokens"] as? Int) ?? 0,
                          outputTokens: (usage?["completion_tokens"] as? Int) ?? (usage?["output_tokens"] as? Int) ?? 0,
                          seconds: Date().timeIntervalSince(started))
    }

    /// 把接口的错误翻成一句话。只取错误说明，不回显请求内容。
    static func describe(status: Int, data: Data) -> String {
        var detail = ""
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
                detail = message
            } else if let message = json["message"] as? String {
                detail = message
            }
        }
        detail = String(detail.prefix(160))
        let head: String
        switch status {
        case 401, 403: head = "密钥不对或没有权限"
        case 404: head = "接口地址或模型名称不对"
        case 429: head = "调用太频繁或额度用完了"
        case 400: head = "请求被拒绝"
        case 500...: head = "模型服务暂时出错"
        default: head = "模型接口返回 \(status)"
        }
        return detail.isEmpty ? "\(head)（\(status)）。" : "\(head)（\(status)）：\(detail)"
    }
}

/// 模型密钥。只存在这台手机的钥匙串里，不进备份导出，不上传。
enum ModelKeyStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.nutritionagent.family.model",
        kSecAttrAccount as String: "apiKey",
    ]

    static func load() -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static func save(_ key: String?) {
        SecItemDelete(query as CFDictionary)
        guard let key, !key.isEmpty, let data = key.data(using: .utf8) else { return }
        var item = query
        item[kSecValueData as String] = data
        // 只留在这台设备上，不随 iCloud 钥匙串同步。
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
