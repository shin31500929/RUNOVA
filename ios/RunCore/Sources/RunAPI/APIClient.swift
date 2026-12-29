import Foundation
import RunCore

public struct Tokens: Codable, Sendable, Equatable {
    public let accessToken: String
    public let accessTokenExpiresAt: Date
    public let refreshToken: String
}

public struct Me: Decodable, Sendable {
    public let id: UUID
    public let displayName: String
}

/// トークンの保存先。アプリでは Keychain を使う。
public protocol TokenStore: Sendable {
    func load() -> Tokens?
    func save(_ tokens: Tokens?) throws
}

public enum APIError: Error, Equatable {
    /// 圏外やサーバーの一時的な不調。後で送り直せる
    case temporary
    /// ログインが必要
    case loginRequired
    /// 送り直しても受け付けられない
    case rejected(code: String)
}

public actor APIClient {
    private let baseURL: URL
    private let store: any TokenStore
    private let session: URLSession
    private var refreshing: Task<Tokens, any Error>?

    public init(baseURL: URL, tokens: any TokenStore, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.store = tokens
        self.session = session
    }

    public nonisolated var isLoggedIn: Bool { store.load() != nil }

    public func login(provider: String, idToken: String, nonce: String) async throws -> Me {
        struct Body: Encodable { let provider, idToken, nonce: String }
        struct Response: Decodable { let tokens: Tokens; let me: Me }
        let response: Response = try decode(await send("POST", "auth/sessions", body: Body(provider: provider, idToken: idToken, nonce: nonce)))
        try store.save(response.tokens)
        return response.me
    }

    /// 圏外でもこの端末からはログアウトする。
    public func logout() async throws {
        _ = try? await authorized("POST", "auth/logout")
        try store.save(nil)
    }

    public func me() async throws -> Me { try decode(await authorized("GET", "me")) }

    /// 同じ走行を何度送っても、サーバー上は 1 件のままになる。
    public func upload(_ run: RunState) async throws {
        do {
            _ = try await authorized("PUT", "runs/\(run.header.id.uuidString.lowercased())", body: RunUpload(run, includesHeartRate: false))
        } catch APIError.rejected(code: "stale_revision"), APIError.rejected(code: "run_deleted") {
            // より新しい版があるか、削除済み。どちらも送る必要がない
        }
    }

    // MARK: 通信

    private func authorized(_ method: String, _ path: String, body: (any Encodable & Sendable)? = nil) async throws -> Data {
        guard var tokens = store.load() else { throw APIError.loginRequired }
        if tokens.accessTokenExpiresAt < Date().addingTimeInterval(30) { tokens = try await refresh(tokens) }
        do {
            return try await send(method, path, body: body, token: tokens.accessToken)
        } catch APIError.rejected(code: "invalid_token") {
            // 端末の時計がずれていると、期限切れに気づけない
            do {
                return try await send(method, path, body: body, token: refresh(tokens).accessToken)
            } catch APIError.rejected(code: "invalid_token") {
                throw APIError.temporary // 交換した直後に断られるのは、記録ではなくサーバー側の問題
            }
        } catch APIError.loginRequired {
            try clear(ifStill: tokens)
            throw APIError.loginRequired
        }
    }

    /// 同時に何度呼ばれても交換は 1 回にまとめる。古いトークンの再利用は、サーバーが盗用とみなすため。
    private func refresh(_ old: Tokens) async throws -> Tokens {
        if let refreshing { return try await refreshing.value }
        if let current = store.load(), current != old { return current }
        let task = Task {
            struct Body: Encodable { let refreshToken: String }
            let new: Tokens = try decode(await send("POST", "auth/refresh", body: Body(refreshToken: old.refreshToken)))
            // 交換中にログアウトしていたら、書き戻さない
            guard store.load() == old else { throw APIError.loginRequired }
            try store.save(new)
            return new
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            return try await task.value
        } catch APIError.loginRequired {
            try clear(ifStill: old)
            throw APIError.loginRequired
        }
    }

    private func clear(ifStill tokens: Tokens) throws {
        if store.load() == tokens { try store.save(nil) }
    }

    private func send(_ method: String, _ path: String, body: (any Encodable & Sendable)? = nil, token: String? = nil) async throws -> Data {
        var request = URLRequest(url: baseURL.appending(path: path), timeoutInterval: 60)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try Self.encoder.encode(body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw APIError.temporary }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(status) { return data }
        struct Problem: Decodable { let code: String }
        // 公衆 Wi-Fi のログイン画面など、RUNOVA 以外からの応答では諦めない
        guard let code = try? JSONDecoder().decode(Problem.self, from: data).code, status < 500, status != 429 else { throw APIError.temporary }
        throw code == "session_revoked" ? APIError.loginRequired : APIError.rejected(code: code)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try Self.decoder.decode(T.self, from: data) } catch { throw APIError.temporary }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            // 書式化はミリ秒未満を切り捨てるため、先に四捨五入する
            try container.encode(date.addingTimeInterval(0.0005).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            for fraction in [true, false] {
                if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: fraction)) { return date }
            }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "invalid date"))
        }
        return decoder
    }()
}
