import CryptoKit
import Foundation

/// Google の「インストール型アプリ」向け OAuth（認可コード + PKCE）。
/// 画面はシステムのブラウザーが出すため、アプリはパスワードに触れない。
public struct GoogleLogin: Sendable {
    public enum Failure: Error, Equatable {
        /// 利用者が許可しなかった
        case denied
        /// 別のログインの応答や、想定外の応答
        case invalidResponse
        /// 圏外など
        case temporary
    }

    /// API の POST /auth/sessions に渡す値
    public struct Credential: Sendable, Equatable {
        public let idToken: String
        public let nonce: String
    }

    public let callbackScheme: String
    private let clientID: String
    private let nonce = Self.random(), state = Self.random(), verifier = Self.random()
    private var redirectURI: String { "\(callbackScheme):/oauth2redirect" }

    /// 1 回のログインごとに作り直す。clientID が iOS 用の形でなければ nil。
    public init?(clientID: String) {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix), clientID.count > suffix.count else { return nil }
        self.clientID = clientID
        callbackScheme = "com.googleusercontent.apps.\(clientID.dropLast(suffix.count))"
    }

    public var authorizationURL: URL {
        var url = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        url.queryItems = [
            "client_id": clientID, "redirect_uri": redirectURI, "response_type": "code",
            "scope": "openid", // 名前やメールアドレスは受け取らない
            "state": state, "prompt": "select_account",
            "nonce": SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined(),
            "code_challenge": Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))), "code_challenge_method": "S256",
        ].sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }

    /// ブラウザーから戻った URL を ID トークンに換える。
    public func credential(from callback: URL, session: URLSession = .shared) async throws -> Credential {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard callback.scheme?.lowercased() == callbackScheme.lowercased(), value("state") == state else { throw Failure.invalidResponse }
        if value("error") == "access_denied" { throw Failure.denied }
        guard let code = value("code") else { throw Failure.invalidResponse }

        var form = URLComponents()
        form.queryItems = ["client_id": clientID, "code": code, "code_verifier": verifier, "grant_type": "authorization_code",
                           "redirect_uri": redirectURI].map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // フォームでは + が空白を表すため、値の中の + も変換する
        request.httpBody = Data(form.percentEncodedQuery!.replacingOccurrences(of: "+", with: "%2B").utf8)

        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw Failure.temporary }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 500 { throw Failure.temporary }
        struct Body: Decodable { let id_token: String }
        guard status == 200, let body = try? JSONDecoder().decode(Body.self, from: data) else { throw Failure.invalidResponse }
        return Credential(idToken: body.id_token, nonce: nonce)
    }

    private static func random() -> String { base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
