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
    public let defaultTargetPaceS: Int?
    public let heartRateConsent: HeartRateConsent?
    /// 画像を変えるたびに変わる。画像がなければ nil
    public let avatarUrl: String?

    public var profile: Profile { Profile(displayName: displayName, defaultTargetPaceS: defaultTargetPaceS) }
}

/// 心拍数をサーバーに保存することへの同意
public struct HeartRateConsent: Decodable, Sendable, Equatable {
    /// アプリが今見せている説明の版。説明の意味を変えたら上げる
    public static let currentPolicy = "1"

    public let policyVersion: String
    public let grantedAt: Date
    /// 古い説明への同意では、新しい心拍数を送らない
    public var isCurrent: Bool { policyVersion == Self.currentPolicy }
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
    /// 最後に確かめた同意の状態。確かめるまでは nil で、心拍数を送らない
    private var knownConsent: (userID: UUID, consent: HeartRateConsent?)?
    /// 同意を変えるたびに増やし、変える前に取得した古い状態で上書きしないようにする
    private var consentChanges = 0
    /// 最後に確かめたプロフィール。古い状態での上書きは、同意と同じ方法で防ぐ
    private var knownProfile: (userID: UUID, profile: Profile)?
    private var profileChanges = 0
    /// 最後に確かめた画像の版（avatar_url）。画像がなければ version が nil
    private var knownAvatar: (userID: UUID, version: String?)?
    private var avatarChanges = 0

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

    public func me(as userID: UUID? = nil) async throws -> Me {
        let changes = consentChanges, profileChanges = profileChanges, avatarChanges = avatarChanges
        let me: Me = try decode(await authorized("GET", "me", as: userID))
        if changes == consentChanges { knownConsent = (me.id, me.heartRateConsent) }
        if profileChanges == self.profileChanges { knownProfile = (me.id, me.profile) }
        if avatarChanges == self.avatarChanges { knownAvatar = (me.id, me.avatarUrl) }
        return me
    }

    /// アカウントとサーバー上の全データを消し、この端末からもログアウトする。
    /// サーバーは、応答が届かずに送り直した場合も成功を返す。
    public func deleteAccount(_ userID: UUID) async throws {
        struct Body: Encodable { let confirm = true }
        _ = try await authorized("POST", "me/deletion", body: Body(), as: userID)
        if store.load()?.userID == userID { try? store.save(nil) } // 残っても、次の通信で無効とわかり消える
    }

    // MARK: プロフィール

    /// まだ確かめていなければ nil
    public func profile(of userID: UUID) -> Profile? { knownProfile.flatMap { $0.userID == userID ? $0.profile : nil } }

    public func updateProfile(from old: Profile, to new: Profile, as userID: UUID) async throws {
        guard new != old else { return }
        profileChanges += 1
        let changes = profileChanges
        let me: Me = try decode(await authorized("PATCH", "me", body: ProfileChange(old: old, new: new), as: userID))
        guard changes == profileChanges else { return }
        profileChanges += 1
        knownProfile = (userID, me.profile)
    }

    // MARK: プロフィール画像

    /// まだ確かめていなければ外側が nil、画像がなければ内側が nil
    public func avatarVersion(of userID: UUID) -> String?? { knownAvatar.flatMap { $0.userID == userID ? .some($0.version) : nil } }

    public func avatar(as userID: UUID) async throws -> Data { try await authorized("GET", "me/avatar", as: userID) }

    /// jpeg が nil なら画像を消す
    public func setAvatar(_ jpeg: Data?, as userID: UUID) async throws {
        avatarChanges += 1
        let changes = avatarChanges
        var version: String?
        if let jpeg {
            let me: Me = try decode(await authorized("PUT", "me/avatar", body: JPEG(data: jpeg), as: userID))
            version = me.avatarUrl
        } else {
            _ = try await authorized("DELETE", "me/avatar", as: userID)
        }
        guard changes == avatarChanges else { return }
        avatarChanges += 1
        knownAvatar = (userID, version)
    }

    /// JSON にせず、そのまま送る本文
    private struct JPEG: Encodable { let data: Data }

    // MARK: 心拍数の同意

    /// まだ確かめていなければ外側が nil、同意がなければ内側が nil
    public func heartRateConsent(of userID: UUID) -> HeartRateConsent?? {
        knownConsent.flatMap { $0.userID == userID ? .some($0.consent) : nil }
    }

    public func grantHeartRateConsent(as userID: UUID) async throws {
        struct Body: Encodable { let policyVersion: String }
        consentChanges += 1
        let changes = consentChanges
        let consent: HeartRateConsent = try decode(await authorized("PUT", "me/consents/heart-rate", body: Body(policyVersion: HeartRateConsent.currentPolicy), as: userID))
        guard changes == consentChanges else { return }
        consentChanges += 1
        knownConsent = (userID, consent)
    }

    /// 応答を待たずに、この端末からの心拍数の送信を止める。失敗しても、次に状態を確かめるまで送らない。
    public func revokeHeartRateConsent(as userID: UUID) async throws {
        consentChanges += 1
        let changes = consentChanges
        knownConsent = nil
        _ = try await authorized("DELETE", "me/consents/heart-rate", as: userID)
        guard changes == consentChanges else { return }
        consentChanges += 1
        knownConsent = (userID, nil)
    }

    // MARK: 記録

    /// 同じ走行を何度送っても、サーバー上は 1 件のままになる。
    /// 送る直前にアカウントが切り替わっていたら、送らずに loginRequired を返す。
    /// 心拍数は、今の説明への同意を確かめてあるときだけ含める。
    public func upload(_ run: RunState, revision: Int = 1, as userID: UUID) async throws -> ServerCopy {
        struct Response: Decodable {
            struct Skipped: Decodable { let field: String }
            let skipped: [Skipped]
        }
        var consent: HeartRateConsent?
        if !run.heartRates.isEmpty, let known = heartRateConsent(of: userID) ?? nil, known.isCurrent { consent = known }
        do {
            let response: Response = try decode(await authorized("PUT", "runs/\(run.header.id.uuidString.lowercased())",
                                                                 body: RunUpload(run, revision: revision, includesHeartRate: consent != nil), as: userID))
            if response.skipped.contains(where: { $0.field == "heart_rate" }) { consent = nil }
        } catch APIError.rejected(code: "stale_revision"), APIError.rejected(code: "run_deleted") {
            // より新しい版があるか、削除済み。どちらも送る必要がない
        }
        return ServerCopy(revision: revision, heartRateConsent: consent?.grantedAt)
    }

    /// 新しい順に 1 ページ分の走行 ID を返す。next が nil なら続きはない
    func runIDs(after cursor: String? = nil, as userID: UUID) async throws -> (ids: [UUID], next: String?) {
        struct Page: Decodable {
            struct Item: Decodable { let id: UUID }
            let items: [Item]
            let nextCursor: String?
        }
        let query = [URLQueryItem(name: "limit", value: "100")] + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [])
        let page: Page = try decode(await authorized("GET", "runs", query: query, as: userID))
        return (page.items.map(\.id), page.nextCursor)
    }

    /// サーバーに保存された記録。もう消えていれば nil
    func download(_ id: UUID, as userID: UUID) async throws -> RunDownload? {
        let path = "runs/\(id.uuidString.lowercased())"
        do {
            // GPS ログを消した印を見落とさないよう、詳細を後に取得する
            let series: RunDownload.Series = try decode(await authorized("GET", "\(path)/series", as: userID))
            return RunDownload(detail: try decode(await authorized("GET", path, as: userID)), series: series)
        } catch APIError.rejected(code: "not_found") {
            return nil
        }
    }

    /// 記録全体を消す。サーバーにもともとない場合も成功とみなす。
    public func deleteRun(_ id: UUID, as userID: UUID) async throws { try await delete("runs/\(id.uuidString.lowercased())", as: userID) }

    /// GPS ログだけを消す。以後、サーバーはこの走行の GPS ログを受け付けない。
    public func deleteRoute(of id: UUID, as userID: UUID) async throws { try await delete("runs/\(id.uuidString.lowercased())/gps", as: userID) }

    private func delete(_ path: String, as userID: UUID) async throws {
        do { _ = try await authorized("DELETE", path, as: userID) } catch APIError.rejected(code: "not_found") {}
    }

    // MARK: タイムラインとフォロー

    /// 自分とフォロー中の人の走行を、新しい順に 1 ページ分返す
    public func timeline(after cursor: String? = nil, as userID: UUID) async throws -> TimelinePage {
        try decode(await authorized("GET", "timeline", query: cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? [], as: userID))
    }

    public func avatar(of person: UUID, as userID: UUID) async throws -> Data { try await authorized("GET", "\(path(person))/avatar", as: userID) }

    /// 表示名に text を含む、自分以外の利用者
    public func searchUsers(_ text: String, as userID: UUID) async throws -> [Person] {
        struct Page: Decodable { let items: [Person] }
        let page: Page = try decode(await authorized("GET", "users", query: [URLQueryItem(name: "q", value: text)], as: userID))
        return page.items
    }

    public func follows(as userID: UUID) async throws -> Follows { try decode(await authorized("GET", "me/follows", as: userID)) }

    /// フォローを申請する。相手が承認するまで、その人の走行は見えない
    public func follow(_ person: UUID, as userID: UUID) async throws { _ = try await authorized("PUT", "\(path(person))/follow", as: userID) }
    public func unfollow(_ person: UUID, as userID: UUID) async throws { _ = try await authorized("DELETE", "\(path(person))/follow", as: userID) }

    /// 相手が先に申請を取り消していても、成功とみなす
    public func approveFollower(_ person: UUID, as userID: UUID) async throws {
        do { _ = try await authorized("PUT", "me/followers/\(person.uuidString.lowercased())", as: userID) } catch APIError.rejected(code: "not_found") {}
    }

    /// 申請を断るか、フォロワーを外す
    public func removeFollower(_ person: UUID, as userID: UUID) async throws {
        _ = try await authorized("DELETE", "me/followers/\(person.uuidString.lowercased())", as: userID)
    }

    private func path(_ person: UUID) -> String { "users/\(person.uuidString.lowercased())" }

    // MARK: 通信

    private func authorized(_ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable & Sendable)? = nil, as userID: UUID? = nil) async throws -> Data {
        guard var login = store.load(), userID == nil || login.userID == userID else { throw APIError.loginRequired }
        if login.tokens.accessTokenExpiresAt < Date().addingTimeInterval(30) { login = try await refresh(login) }
        do {
            return try await send(method, path, query: query, body: body, token: login.tokens.accessToken)
        } catch APIError.rejected(code: "invalid_token") {
            // 端末の時計がずれていると、期限切れに気づけない
            do {
                return try await send(method, path, query: query, body: body, token: refresh(login).tokens.accessToken)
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

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable & Sendable)? = nil, token: String? = nil) async throws -> Data {
        let url = baseURL.appending(path: path)
        var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query), timeoutInterval: 60)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let jpeg = body as? JPEG {
            request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            request.httpBody = jpeg.data
        } else if let body {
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
