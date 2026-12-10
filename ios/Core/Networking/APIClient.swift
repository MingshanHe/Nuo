import Foundation
import NutritionCore

/// 后端接口。模型的密钥只在服务端，App 只带自己的访问令牌。
actor APIClient {
    let baseURL: URL
    private let tokenStore: TokenStore
    private let deviceID: String
    private let session: URLSession
    private var tokens: AuthTokens?
    private var renewal: Task<AuthTokens, Error>?

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(baseURL: URL, tokenStore: TokenStore, deviceID: String) {
        self.baseURL = baseURL
        self.tokenStore = tokenStore
        self.deviceID = deviceID
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        tokens = tokenStore.load()
    }

    var currentTokens: AuthTokens? { tokens }

    private func setTokens(_ value: AuthTokens?) {
        tokens = value
        tokenStore.save(value)
    }

    // MARK: 登录

    /// 没有令牌时先以游客身份换一个，游客也能用推荐和同步。
    func ensureSession() async throws -> AuthTokens {
        if let tokens { return tokens }
        return try await signInAsGuest()
    }

    private func signInAsGuest() async throws -> AuthTokens {
        let body = try encoder.encode(["deviceID": deviceID])
        let fresh: AuthTokens = try await decode(perform(makeRequest("POST", "/auth/guest", body: body)))
        setTokens(fresh)
        return fresh
    }

    /// 游客登录时带上游客令牌：云端的游客数据随之清除，本机数据由同步并入账户。
    private func guestBearer() -> String? {
        guard let tokens, tokens.isGuest else { return nil }
        return tokens.accessToken
    }

    /// authorizationCode 是一次性的授权码：后端用它向 Apple 换取令牌，删除账户时撤销授权。
    func signInWithApple(identityToken: String, authorizationCode: String?) async throws -> AuthTokens {
        var fields = ["identityToken": identityToken]
        if let authorizationCode { fields["authorizationCode"] = authorizationCode }
        let body = try encoder.encode(fields)
        let fresh: AuthTokens = try await decode(perform(makeRequest("POST", "/auth/apple", body: body, bearer: guestBearer())))
        setTokens(fresh)
        return fresh
    }

    func startEmailSignIn(email: String) async throws {
        let body = try encoder.encode(["email": email])
        _ = try await checked(perform(makeRequest("POST", "/auth/email/start", body: body)))
    }

    func verifyEmail(email: String, code: String) async throws -> AuthTokens {
        let body = try encoder.encode(["email": email, "code": code])
        let fresh: AuthTokens = try await decode(perform(makeRequest("POST", "/auth/email/verify", body: body, bearer: guestBearer())))
        setTokens(fresh)
        return fresh
    }

    /// 退出登录。本机的数据还在，之后以游客身份继续用。
    func signOut() async {
        if let tokens {
            _ = try? await perform(makeRequest("POST", "/auth/logout", bearer: tokens.accessToken))
        }
        setTokens(nil)
    }

    /// 删除账户，同时清除云端的全部数据。
    func deleteAccount() async throws {
        guard tokens != nil else { return }
        _ = try await checked(authorized { self.makeRequest("DELETE", "/account", bearer: $0) })
        setTokens(nil)
    }

    // MARK: 接口

    func config() async throws -> ServerConfig {
        try await decode(authorized { self.makeRequest("GET", "/config", bearer: $0) })
    }

    func sync(_ request: SyncRequest) async throws -> SyncResponse {
        let body = try encoder.encode(request)
        return try await decode(authorized { self.makeRequest("POST", "/sync", body: body, bearer: $0) })
    }

    func askCook(_ question: CookAskBody) async throws -> CookAnswer {
        let body = try encoder.encode(question)
        return try await decode(authorized { self.makeRequest("POST", "/cook/ask", body: body, bearer: $0) })
    }

    func weeklyReview(hideCalories: Bool) async throws -> WeeklyReview {
        let query = [
            URLQueryItem(name: "tzOffsetMinutes", value: String(TimeZone.current.secondsFromGMT() / 60)),
            URLQueryItem(name: "hideCalories", value: hideCalories ? "true" : "false"),
        ]
        return try await decode(authorized { self.makeRequest("GET", "/insights/weekly", query: query, bearer: $0) })
    }

    // MARK: 出去吃

    func nearbyGoogle(_ body: NearbyBody) async throws -> NearbyResult {
        let payload = try encoder.encode(body)
        return try await decode(authorized { self.makeRequest("POST", "/places/nearby", body: payload, bearer: $0) })
    }

    func lookupRatings(source: PlaceSource, placeIDs: [String]) async throws -> RatingLookupResult {
        let payload = try encoder.encode(RatingLookupBody(source: source.rawValue, placeIDs: placeIDs))
        return try await decode(authorized {
            self.makeRequest("POST", "/places/ratings/lookup", body: payload, bearer: $0)
        })
    }

    func rate(source: PlaceSource, placeID: String, stars: Int, tags: [PlaceRatingTag]) async throws {
        let payload = try encoder.encode(RatingBody(stars: stars, tags: tags.map(\.rawValue)))
        let path = "/places/ratings/\(source.rawValue)/" + (try Self.pathSegment(placeID))
        _ = try await checked(authorized { self.makeRequest("PUT", path, body: payload, bearer: $0) })
    }

    func deleteRating(source: PlaceSource, placeID: String) async throws {
        let path = "/places/ratings/\(source.rawValue)/" + (try Self.pathSegment(placeID))
        _ = try await checked(authorized { self.makeRequest("DELETE", path, bearer: $0) })
    }

    func reportPlace(source: PlaceSource, placeID: String, reason: String) async throws {
        let payload = try encoder.encode(PlaceReportBody(source: source.rawValue, placeID: placeID, reason: reason))
        _ = try await checked(authorized { self.makeRequest("POST", "/places/reports", body: payload, bearer: $0) })
    }

    func sendFeedback(_ body: FeedbackBody) async throws {
        let payload = try encoder.encode(body)
        _ = try await checked(authorized { self.makeRequest("POST", "/app-feedback", body: payload, bearer: $0) })
    }

    func verifyPurchase(signedTransaction: String) async throws -> SubscriptionStatus {
        let payload = try encoder.encode(VerifyPurchaseBody(signedTransaction: signedTransaction))
        return try await decode(authorized { self.makeRequest("POST", "/subscriptions/verify", body: payload, bearer: $0) })
    }

    func eatOutReasons(_ body: EatOutReasonsBody) async throws -> EatOutReasons {
        let payload = try encoder.encode(body)
        return try await decode(authorized { self.makeRequest("POST", "/eatout/reasons", body: payload, bearer: $0) })
    }

    /// 店铺编号放进路径。两家地图的编号都只有字母、数字和少数符号；带斜杠的不发，免得变成别的路径。
    /// 其余字符由 appendingPathComponent 转义。
    static func pathSegment(_ value: String) throws -> String {
        guard !value.isEmpty, !value.contains("/"), value.count <= 255 else {
            throw APIError(status: 422, code: "bad_place_id", message: "这家店的编号不对。")
        }
        return value
    }

    /// 上传一张已经压缩、去掉位置信息的照片，返回待确认的记录卡片。
    func recognizePhoto(jpeg: Data) async throws -> PhotoDraft {
        let boundary = "nuo-" + UUID().uuidString
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"meal.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let contentType = "multipart/form-data; boundary=\(boundary)"
        return try await decode(authorized {
            self.makeRequest("POST", "/meals/photo", body: body, bearer: $0, contentType: contentType)
        })
    }

    /// 今天吃什么。按事件流返回：状态、一个一个的方案、最后是记录编号。
    nonisolated func decide(_ body: DecideBody) -> AsyncThrowingStream<DecideEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.streamDecide(body, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct StatusPayload: Decodable { var text: String }
    private struct ErrorPayload: Decodable { var message: String }

    private func streamDecide(_ body: DecideBody,
                              into continuation: AsyncThrowingStream<DecideEvent, Error>.Continuation) async throws {
        let payload = try encoder.encode(body)
        var current = try await ensureSession()
        var (bytes, response) = try await open(makeRequest("POST", "/decide", body: payload, bearer: current.accessToken,
                                                           accept: "text/event-stream"))
        if response.statusCode == 401 {
            current = try await renew(after: current)
            (bytes, response) = try await open(makeRequest("POST", "/decide", body: payload, bearer: current.accessToken,
                                                           accept: "text/event-stream"))
        }
        guard response.statusCode == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            throw apiError(data, response)
        }
        var event = ""
        for try await line in bytes.lines {
            if line.hasPrefix("event: ") {
                event = String(line.dropFirst(7))
            } else if line.hasPrefix("data: ") {
                let data = Data(line.dropFirst(6).utf8)
                switch event {
                case "status":
                    if let status = try? decoder.decode(StatusPayload.self, from: data) {
                        continuation.yield(.status(status.text))
                    }
                case "candidate":
                    continuation.yield(.candidate(try decoder.decode(Candidate.self, from: data)))
                case "done":
                    continuation.yield(.done(try decoder.decode(DecideDone.self, from: data)))
                case "error":
                    let message = (try? decoder.decode(ErrorPayload.self, from: data))?.message ?? "这次没能给出方案。"
                    throw APIError(status: 503, code: "decide_failed", message: message)
                default:
                    break
                }
            }
        }
    }

    // MARK: 请求

    private func makeRequest(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                             bearer: String? = nil, contentType: String = "application/json",
                             accept: String = "application/json") -> URLRequest {
        // path 以斜杠开头；拼接时去掉，避免出现两个斜杠。
        let url = baseURL.appendingPathComponent(String(path.dropFirst()))
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        var request = URLRequest(url: components?.url ?? url)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let bearer {
            request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.offline }
            return (data, http)
        } catch let error as APIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw APIError.offline
        }
    }

    private func open(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.offline }
            return (bytes, http)
        } catch let error as APIError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw APIError.offline
        }
    }

    /// 带访问令牌的请求。令牌过期时换一次新的再试。
    private func authorized(_ build: (String) -> URLRequest) async throws -> (Data, HTTPURLResponse) {
        var current = try await ensureSession()
        var result = try await perform(build(current.accessToken))
        if result.1.statusCode == 401 {
            current = try await renew(after: current)
            result = try await perform(build(current.accessToken))
        }
        return result
    }

    /// 用刷新令牌换新的。同时只换一次：刷新令牌一次一换，重复使用会被后端当成泄露。
    private func renew(after old: AuthTokens) async throws -> AuthTokens {
        if let tokens, tokens.accessToken != old.accessToken { return tokens }
        if let renewal { return try await renewal.value }
        let task = Task { try await self.performRenewal(old) }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    private func performRenewal(_ old: AuthTokens) async throws -> AuthTokens {
        let body = try encoder.encode(["refreshToken": old.refreshToken])
        let (data, response) = try await perform(makeRequest("POST", "/auth/refresh", body: body))
        if response.statusCode == 200 {
            let fresh = try decoder.decode(AuthTokens.self, from: data)
            setTokens(fresh)
            return fresh
        }
        guard response.statusCode == 401 else { throw apiError(data, response) }
        setTokens(nil)
        // 游客的令牌失效了就重新领一个；账户的令牌失效了要用户重新登录。
        if old.isGuest { return try await signInAsGuest() }
        throw APIError.signedOut
    }

    private struct ErrorBody: Decodable {
        var detail: String?
        var code: String?
    }

    private func apiError(_ data: Data, _ response: HTTPURLResponse) -> APIError {
        let body = try? decoder.decode(ErrorBody.self, from: data)
        let fallback: String
        switch response.statusCode {
        case 401: fallback = "需要重新登录。"
        case 429: fallback = "今天的次数用完了，明天再来。"
        case 500...: fallback = "服务器出了点问题，请稍后再试。"
        default: fallback = "请求没有成功（\(response.statusCode)）。"
        }
        return APIError(status: response.statusCode, code: body?.code, message: body?.detail ?? fallback)
    }

    private func checked(_ result: (Data, HTTPURLResponse)) throws -> Data {
        guard (200..<300).contains(result.1.statusCode) else { throw apiError(result.0, result.1) }
        return result.0
    }

    private func decode<Response: Decodable>(_ result: (Data, HTTPURLResponse)) throws -> Response {
        let data = try checked(result)
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw APIError(status: result.1.statusCode, code: "bad_response", message: "服务器的回应看不懂，可能需要更新 App。")
        }
    }
}
