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

/// ログイン中のアカウントとそのトークン
public struct Login: Codable, Sendable, Equatable {
    public let userID: UUID
    public let tokens: Tokens
}

/// ログイン情報の保存先。アプリでは Keychain を使う。
public protocol LoginStore: Sendable {
    func load() -> Login?
    func save(_ login: Login?) throws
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
    private let store: any LoginStore
    private let session: URLSession
    private var refreshing: Task<Login, any Error>?

    public init(baseURL: URL, logins: any LoginStore, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.store = logins
        self.session = session
    }

    public nonisolated var userID: UUID? { store.load()?.userID }

    public func login(provider: String, idToken: String, nonce: String) async throws -> Me {
        struct Body: Encodable { let provider, idToken, nonce: String }
        struct Response: Decodable { let tokens: Tokens; let me: Me }
        let response: Response = try decode(await send("POST", "auth/sessions", body: Body(provider: provider, idToken: idToken, nonce: nonce)))
        try store.save(Login(userID: response.me.id, tokens: response.tokens))
        return response.me
    }

    /// 圏外でもこの端末からはログアウトする。
    public func logout() async throws {
        _ = try? await authorized("POST", "auth/logout")
        try store.save(nil)
    }

    public func me() async throws -> Me { try decode(await authorized("GET", "me")) }

    /// 同じ走行を何度送っても、サーバー上は 1 件のままになる。
    /// 送る直前にアカウントが切り替わっていたら、送らずに loginRequired を返す。
    public func upload(_ run: RunState, as userID: UUID) async throws {
        do {
            _ = try await authorized("PUT", "runs/\(run.header.id.uuidString.lowercased())", body: RunUpload(run, includesHeartRate: false), as: userID)
        } catch APIError.rejected(code: "stale_revision"), APIError.rejected(code: "run_deleted") {
            // より新しい版があるか、削除済み。どちらも送る必要がない
        }
    }

    // MARK: 通信

    private func authorized(_ method: String, _ path: String, body: (any Encodable & Sendable)? = nil, as userID: UUID? = nil) async throws -> Data {
        guard var login = store.load(), userID == nil || login.userID == userID else { throw APIError.loginRequired }
        if login.tokens.accessTokenExpiresAt < Date().addingTimeInterval(30) { login = try await refresh(login) }
        do {
            return try await send(method, path, body: body, token: login.tokens.accessToken)
        } catch APIError.rejected(code: "invalid_token") {
            // 端末の時計がずれていると、期限切れに気づけない
            do {
                return try await send(method, path, body: body, token: refresh(login).tokens.accessToken)
            } catch APIError.rejected(code: "invalid_token") {
                throw APIError.temporary // 交換した直後に断られるのは、記録ではなくサーバー側の問題
            }
        } catch APIError.loginRequired {
            try clear(ifStill: login)
            throw APIError.loginRequired
        }
    }

    /// 同時に何度呼ばれても交換は 1 回にまとめる。古いトークンの再利用は、サーバーが盗用とみなすため。
    /// 返すのは必ず old と同じアカウントのもの。
    private func refresh(_ old: Login) async throws -> Login {
        if let refreshing {
            let login = try await refreshing.value
            guard login.userID == old.userID else { throw APIError.loginRequired }
            return login
        }
        guard let current = store.load(), current.userID == old.userID else { throw APIError.loginRequired }
        if current != old { return current }
        let task = Task {
            struct Body: Encodable { let refreshToken: String }
            let tokens: Tokens = try decode(await send("POST", "auth/refresh", body: Body(refreshToken: old.tokens.refreshToken)))
            // 交換中にログアウトしていたら、書き戻さない
            guard store.load() == old else { throw APIError.loginRequired }
            let new = Login(userID: old.userID, tokens: tokens)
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

    private func clear(ifStill login: Login) throws {
        if store.load() == login { try store.save(nil) }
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
