import Foundation
import Security

/// 一条调用路线：接口地址、模型和附加参数。文字和拍照各用一条，可以是不同的服务商。
struct ModelRoute: Codable, Equatable {
    /// 兼容 OpenAI 格式的接口地址，到 /v1（或服务商给的前缀）为止。
    var baseURL: String
    var model: String
    /// 原样并入请求体的附加参数（JSON 对象），例如关闭思考：{"enable_thinking": false}。
    var extraJSON: String = ""
    /// 每百万 token 的价格，只用来估算花费。
    var inputPrice: Double = 0
    var outputPrice: Double = 0

    var extra: [String: Any] {
        guard let data = extraJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    func cost(input: Int, output: Int) -> Double {
        (Double(input) * inputPrice + Double(output) * outputPrice) / 1_000_000
    }
}

/// 家用版的模型设置。密钥不在这里：内置在安装包里，或者存在钥匙串里。
struct ModelSettings: Codable, Equatable {
    /// 推荐、出去吃、做菜问答、每周回顾：要快，用不思考的文字模型。
    var text = ModelRoute(baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", model: "qwen-plus",
                          extraJSON: #"{"enable_thinking": false}"#, inputPrice: 0.4, outputPrice: 1.2)
    /// 拍照识别：用视觉模型。
    var vision = ModelRoute(baseURL: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", model: "qwen3-vl-plus",
                            inputPrice: 0.2, outputPrice: 1.6)
    var enabled = true
    /// 每台手机每天最多调用几次，到了就改用规则，避免花费失控。
    var dailyCap = 30
    /// 花费的货币符号。
    var currency = "$"
    /// 要求模型按 JSON Schema 输出；为假或接口不支持时用普通 JSON 模式，输出仍由代码复核。
    var strictSchema = false
}

/// 模型的一次回答。
struct ModelReply {
    var text: String
    var inputTokens: Int
    var outputTokens: Int
    var seconds: Double
}

/// 手机直接调用兼容 OpenAI 格式的 Chat Completions 接口（家用版默认阿里云 Model Studio 的通义千问）。不经过 Nuo 的服务器。
struct ModelClient {
    let route: ModelRoute
    let apiKey: String
    var strictSchema = false
    var session: URLSession = .shared

    /// 要求的输出格式：先按设置要 JSON Schema 或普通 JSON；接口不认（400）就降一级再试，最后不带格式参数。
    /// 不管哪一级，输出都由代码解析和复核。
    enum OutputFormat {
        case schema, json, plain
    }

    func complete(system: String, user: String, images: [Data] = [], schemaName: String,
                  schema: [String: Any], timeout: TimeInterval) async throws -> ModelReply {
        var formats: [OutputFormat] = strictSchema ? [.schema, .json, .plain] : [.json, .plain]
        while true {
            let format = formats.removeFirst()
            do {
                return try await send(system: system, user: user, images: images, schemaName: schemaName, schema: schema,
                                      format: format, timeout: timeout)
            } catch let error as APIError where error.status == 400 && !formats.isEmpty {
                continue
            }
        }
    }

    private func send(system: String, user: String, images: [Data], schemaName: String, schema: [String: Any],
                      format: OutputFormat, timeout: TimeInterval) async throws -> ModelReply {
        let trimmed = route.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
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
        var body: [String: Any] = route.extra
        body["model"] = route.model.trimmingCharacters(in: .whitespaces)
        body["messages"] = [systemMessage, userMessage]
        switch format {
        case .schema:
            var described: [String: Any] = ["name": schemaName]
            described["schema"] = schema
            described["strict"] = true
            body["response_format"] = ["type": "json_schema", "json_schema": described] as [String: Any]
        case .json:
            body["response_format"] = ["type": "json_object"]
        case .plain:
            break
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

/// 手动填的模型密钥（没有内置密钥时用）。只存在这台手机的钥匙串里，不进备份导出，不上传。
enum ModelKeyStore {
    enum Slot: String {
        case text = "apiKey"
        case vision = "visionKey"
    }

    private static func query(_ slot: Slot) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.nutritionagent.family.model",
            kSecAttrAccount as String: slot.rawValue,
        ]
    }

    static func load(_ slot: Slot) -> String? {
        var lookup = query(slot)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static func save(_ key: String?, slot: Slot) {
        SecItemDelete(query(slot) as CFDictionary)
        guard let key, !key.isEmpty, let data = key.data(using: .utf8) else { return }
        var item = query(slot)
        item[kSecValueData as String] = data
        // 只留在这台设备上，不随 iCloud 钥匙串同步。
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// 打包时内置的模型设置和密钥。只有家用版的 TestFlight 包里有这个文件（由流水线按仓库密钥生成，不进仓库）。
///
/// 密钥做了简单的异或，只是为了不让它以明文出现在安装包里；拿到安装包的人仍然可以还原。
/// 所以要用单独的密钥，在服务商的控制台设好额度上限，泄露了就作废换新的、重新打包。
struct BundledModelConfig: Decodable {
    var settings: ModelSettings
    var pad: String
    var textKey: String
    var visionKey: String

    static let fileName = "FamilyModel"
    static let shared: BundledModelConfig? = {
        guard let url = Bundle.main.url(forResource: fileName, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BundledModelConfig.self, from: data)
    }()

    var decodedTextKey: String? { Self.reveal(textKey, pad: pad) }
    /// 拍照的密钥没单独给时用文字的。
    var decodedVisionKey: String? { Self.reveal(visionKey, pad: pad) ?? decodedTextKey }

    static func reveal(_ value: String, pad: String) -> String? {
        guard let bytes = Data(base64Encoded: value), let mask = Data(base64Encoded: pad), !bytes.isEmpty,
              !mask.isEmpty else { return nil }
        let plain = Data(bytes.enumerated().map { $0.element ^ mask[mask.startIndex + $0.offset % mask.count] })
        guard let key = String(data: plain, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }
}
