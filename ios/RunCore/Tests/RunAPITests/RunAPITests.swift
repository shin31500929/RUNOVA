import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RunAPI
@testable import RunCore

private final class MemoryLogins: LoginStore, @unchecked Sendable {
    private let lock = NSLock()
    private var login: Login?
    init(_ login: Login? = nil) { self.login = login }
    func load() -> Login? { lock.withLock { login } }
    func save(_ login: Login?) { lock.withLock { self.login = login } }
}

private func run(_ second: TimeInterval = 0, device: Device = .watch, meters: Double = 1600, zone: String = "Asia/Tokyo") -> [Event] {
    let header = RunHeader(device: device, startedAt: Date(timeIntervalSince1970: 1_790_000_000.123 + second), timeZone: zone,
                           goal: Goal(target: .distance(meters: 1500), paceS: 360))
    var events: [Event] = [.start(header)]
    let end = Int(meters / 2.8)
    for t in 0...end {
        let ms = t * 1000 + 250
        events.append(.fix(Fix(ms: ms, lat: 35 + Double(t) * 2.8 / 111_195, lon: 139.7, alt: 10.5, acc: 4.7)))
        if t % 5 == 0 { events += [.heartRate(ms: ms, bpm: 140), .cadence(ms: ms, spm: 171.5)] }
        if t == 100 { events += [.pause(ms: ms + 10), .resume(ms: ms + 20)] }
    }
    return events + [.end(ms: end * 1000 + 300)]
}

private func makeStore(_ runs: [[Event]]) throws -> RunStore {
    let store = try RunStore(directory: FileManager.default.temporaryDirectory.appending(path: "runapi-\(UUID())"))
    for events in runs {
        guard case .start(let header) = events[0] else { fatalError() }
        let journal = try store.create(header)
        for event in events.dropFirst() { try journal.append(event) }
        try journal.flush()
    }
    return store
}

// MARK: 変換

@Test func uploadBodyFollowsTheAPI() throws {
    let state = try #require(RunState(events: run()))
    let data = try APIClient.encoder.encode(RunUpload(state, includesHeartRate: false))
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["started_at"] as? String == "2026-09-21T14:13:20.123Z")
    #expect(json["heart_rate"] is NSNull && json["end_reason"] as? String == "goal_reached")
    #expect((json["gps"] as? [[String: Any]])?.map { $0["segment_no"] as? Int } == [1, 2])
    #expect((json["cadence"] as? [String: Any])?["spm"] != nil)
    #expect((json["goal"] as? [String: Any])?.keys.sorted() == ["distance_m", "target_pace_s", "type"])
    let consented = try APIClient.encoder.encode(RunUpload(state, includesHeartRate: true))
    #expect(((try JSONSerialization.jsonObject(with: consented) as? [String: Any])?["heart_rate"] as? [String: Any])?["bpm"] != nil)
}

@Test func emptyRunSendsNulls() throws {
    let header = RunHeader(device: .iphone, startedAt: Date(), goal: Goal(target: .duration(seconds: 60), paceS: 300))
    let state = try #require(RunState(events: [.start(header), .fix(Fix(ms: 1, lat: 0, lon: 0, alt: 0, acc: 1)), .end(ms: 1000)]))
    let json = try #require(try JSONSerialization.jsonObject(with: APIClient.encoder.encode(RunUpload(state, includesHeartRate: true))) as? [String: Any])
    #expect(["score", "gps", "cadence", "heart_rate"].allSatisfy { json[$0] is NSNull })
}

@Test func profileChangeSendsOnlyWhatChanged() throws {
    let old = Profile(displayName: "花子", defaultTargetPaceS: 360)
    func body(_ name: String, _ pace: Int?) throws -> NSDictionary {
        let change = ProfileChange(old: old, new: Profile(displayName: name, defaultTargetPaceS: pace))
        return try #require(try JSONSerialization.jsonObject(with: APIClient.encoder.encode(change)) as? NSDictionary)
    }
    #expect(try body("太郎", 360) == ["display_name": "太郎"])
    #expect(try body("花子", 330) == ["default_target_pace_s": 330])
    #expect(try body("花子", nil) == ["default_target_pace_s": NSNull()])
    #expect(Profile.isValid(displayName: " a ") && !Profile.isValid(displayName: " \n") && !Profile.isValid(displayName: String(repeating: "あ", count: 51)))
}

// MARK: プロフィール画像

/// 左から赤、緑、青の 3 等分の画像。撮影場所も付ける
private func photo(width: Int, height: Int, orientation: Int = 1) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    for i in 0..<3 {
        context.setFillColor(red: i == 0 ? 1 : 0, green: i == 1 ? 1 : 0, blue: i == 2 ? 1 : 0, alpha: 1)
        context.fill(CGRect(x: width * i / 3, y: 0, width: width / 3 + 1, height: height))
    }
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), [
        kCGImagePropertyOrientation: orientation,
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.68, kCGImagePropertyGPSLatitudeRef: "N"],
    ] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func properties(_ data: Data) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
}

/// 0〜1 の位置の色（上が y = 0）
private func color(_ data: Data, x: Double, y: Double) throws -> [Int] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let pixel = try #require(image.cropping(to: CGRect(x: Int(x * Double(image.width)), y: Int(y * Double(image.height)), width: 1, height: 1)))
    var rgba = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    context?.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return rgba.prefix(3).map { $0 > 127 ? 1 : 0 }
}

@Test func avatarIsASmallSquareWithoutLocation() throws {
    let wide = try photo(width: 3000, height: 1000)
    #expect(try properties(wide)[kCGImagePropertyGPSDictionary] != nil)
    for source in [wide, try photo(width: 90, height: 30)] { // 小さな写真は拡大する
        let avatar = try #require(AvatarImage.jpeg(from: source)), values = try properties(avatar)
        #expect(values[kCGImagePropertyPixelWidth] as? Int == 512 && values[kCGImagePropertyPixelHeight] as? Int == 512)
        #expect(values[kCGImagePropertyGPSDictionary] == nil && avatar.count < 1_000_000)
        for x in [0.1, 0.5, 0.9] { #expect(try color(avatar, x: x, y: 0.5) == [0, 1, 0]) } // 中央だけが残る
    }
    // 横倒しで保存された写真も、正しい向きになる
    let turned = try #require(AvatarImage.jpeg(from: photo(width: 600, height: 600, orientation: 6)))
    #expect(try color(turned, x: 0.5, y: 0.1) == [1, 0, 0] && color(turned, x: 0.5, y: 0.9) == [0, 0, 1])
    #expect(AvatarImage.jpeg(from: Data("x".utf8)) == nil)
}

@Test func avatarIsSentAsJPEG() async throws {
    let user = valid.userID
    let client = Stub.client(logins: MemoryLogins(valid)) { request in
        guard request.url!.path.hasSuffix("/me/avatar") else { return nil }
        switch request.httpMethod {
        case "PUT" where request.value(forHTTPHeaderField: "Content-Type") == "image/jpeg":
            return (200, #"{"id":"\#(user)","display_name":"x","avatar_url":"/v1/me/avatar?v=1"}"#)
        case "DELETE": return (204, "")
        default: return (400, #"{"code":"invalid_request"}"#)
        }
    }
    #expect(await client.avatarVersion(of: user) == nil) // まだ確かめていない
    _ = try await client.me()
    #expect(await client.avatarVersion(of: user) == .some(nil))
    try await client.setAvatar(Data([1]), as: user)
    #expect(await client.avatarVersion(of: user) == .some("/v1/me/avatar?v=1"))
    #expect(await client.avatarVersion(of: UUID()) == nil)
    try await client.setAvatar(nil, as: user)
    #expect(await client.avatarVersion(of: user) == .some(nil))
}

// MARK: 失敗したときの扱い

private final class Stub: URLProtocol, @unchecked Sendable {
    typealias Reply = @Sendable (URLRequest) -> (Int, String)?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]

    static func session(_ reply: @escaping Reply) -> URLSession {
        let id = UUID().uuidString
        lock.withLock { replies[id] = reply }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        configuration.httpAdditionalHeaders = ["X-Stub": id]
        return URLSession(configuration: configuration)
    }

    /// GET /me には、ログイン中の利用者と consent を返す。それ以外は reply に任せる
    static func client(logins: MemoryLogins, consent: @escaping @Sendable () -> String = { "null" }, _ reply: @escaping Reply) -> APIClient {
        APIClient(baseURL: URL(string: "http://stub/v1")!, logins: logins, session: session { request in
            guard request.httpMethod == "GET", request.url!.path.hasSuffix("/me") else { return reply(request) }
            return (200, #"{"id":"\#(logins.load()!.userID)","display_name":"x","heart_rate_consent":\#(consent())}"#)
        })
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let (status, body) = Self.lock.withLock({ Self.replies[request.value(forHTTPHeaderField: "X-Stub")!] })!(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private let saved = #"{"skipped":[]}"#
private let valid = Login(userID: UUID(), tokens: Tokens(accessToken: "a", accessTokenExpiresAt: .distantFuture, refreshToken: "r"))

@Test(arguments: [
    (nil, SyncOutcome.retryLater, 0, 0), // 圏外
    ((500, #"{"code":"internal_error"}"#), .retryLater, 0, 0),
    ((429, #"{"code":"too_many_requests"}"#), .retryLater, 0, 0),
    ((403, "<html>Wi-Fi login</html>"), .retryLater, 0, 0),
    ((404, #"{"code":"not_found"}"#), .retryLater, 0, 0), // 送り先の設定ミスで記録を諦めない
    ((400, #"{"code":"invalid_request"}"#), .done, 0, 3),
    ((409, #"{"code":"stale_revision"}"#), .done, 3, 0),
    ((410, #"{"code":"run_deleted"}"#), .done, 3, 0),
    ((401, #"{"code":"session_revoked"}"#), .loginRequired, 0, 0),
    ((200, saved), .done, 3, 0),
] as [((Int, String)?, SyncOutcome, Int, Int)])
func responsesAreHandled(reply: (Int, String)?, outcome: SyncOutcome, synced: Int, rejected: Int) async throws {
    let store = try makeStore([run(), run(3600), run(7200)]), logins = MemoryLogins(valid)
    #expect(await syncPendingRuns(store: store, client: Stub.client(logins: logins) { _ in reply }) == outcome)
    let ids = store.all().map(\.header.id)
    #expect(ids.count == 3 && ids.filter(store.isSynced).count == synced && ids.filter(store.isRejected).count == rejected)
    #expect((logins.load() == nil) == (outcome == .loginRequired))
}

@Test func oneBrokenRunDoesNotBlockOthers() async throws {
    let store = try makeStore([run(), run(3600), run(7200)])
    let broken = store.all()[1].header.id
    let client = Stub.client(logins: MemoryLogins(valid)) { $0.url!.path.contains(broken.uuidString.lowercased()) ? (500, "{}") : (200, saved) }
    #expect(await syncPendingRuns(store: store, client: client) == .retryLater)
    #expect(store.all().map(\.header.id).filter { !store.isSynced($0) } == [broken])
}

@Test func unfinishedRunIsNotSent() async throws {
    let store = try makeStore([run().dropLast()])
    let client = Stub.client(logins: MemoryLogins(valid)) { _ in Issue.record("送ってはいけない"); return (200, saved) }
    #expect(await syncPendingRuns(store: store, client: client) == .done)
}

private extension Login {
    func with(accessToken: String, expiresAt: Date) -> Login {
        Login(userID: userID, tokens: Tokens(accessToken: accessToken, accessTokenExpiresAt: expiresAt, refreshToken: tokens.refreshToken))
    }
}

// MARK: アカウントの切り替え

@Test func runsStayWithTheirOwner() async throws {
    let store = try makeStore([run()]), other = Login(userID: UUID(), tokens: valid.tokens), logins = MemoryLogins(valid)
    let first = store.all()[0].header.id
    #expect(store.visible().count == 1 && store.owner(of: first) == nil)
    #expect(await syncPendingRuns(store: store, client: Stub.client(logins: logins) { _ in nil }) == .retryLater) // 圏外のまま
    #expect(store.owner(of: first) == valid.userID && store.visible().count == 1)

    logins.save(nil) // ログアウト中も自分の履歴は見える
    #expect(store.visible().count == 1)

    logins.save(other)
    let refusing = Stub.client(logins: logins) { _ in Issue.record("別のアカウントへ送ってはいけない"); return (200, saved) }
    #expect(await syncPendingRuns(store: store, client: refusing) == .done)
    #expect(store.visible().isEmpty && !store.isSynced(first) && store.owner(of: first) == valid.userID)

    logins.save(valid)
    #expect(await syncPendingRuns(store: store, client: Stub.client(logins: logins) { _ in (200, saved) }) == .done)
    #expect(store.visible().count == 1 && store.isSynced(first))
}

@Test func switchingAccountsMidwayStopsSending() async throws {
    let store = try makeStore([run(), run(3600)]), logins = MemoryLogins(valid)
    let other = Login(userID: UUID(), tokens: Tokens(accessToken: "b", accessTokenExpiresAt: .distantFuture, refreshToken: "r2"))
    let client = Stub.client(logins: logins) { request in
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer a")
        logins.save(other)
        return (200, saved)
    }
    #expect(await syncPendingRuns(store: store, client: client) == .loginRequired)
    #expect(store.all().filter { store.isSynced($0.header.id) }.count == 1 && logins.load() == other)
}

@Test func refreshNeverReturnsAnotherAccount() async throws {
    let store = try makeStore([run()]), other = Login(userID: UUID(), tokens: valid.tokens)
    let logins = MemoryLogins(valid.with(accessToken: "a", expiresAt: .distantPast))
    let client = Stub.client(logins: logins) { request in
        #expect(request.url!.path.hasSuffix("auth/refresh"))
        logins.save(other) // 交換の途中で切り替わった
        return (200, #"{"access_token":"n","access_token_expires_at":"2099-01-01T00:00:00Z","refresh_token":"n"}"#)
    }
    #expect(await syncPendingRuns(store: store, client: client) == .loginRequired)
    #expect(logins.load() == other && !store.isSynced(store.all()[0].header.id))
}

// MARK: 心拍数の同意

private func body(_ request: URLRequest) -> [String: Any] {
    let stream = request.httpBodyStream!
    stream.open(); defer { stream.close() }
    var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
    while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

private func consent(_ version: String) -> String { #"{"policy_version":"\#(version)","granted_at":"2026-12-29T01:02:03.456789Z"}"# }

@Test(arguments: [("null", false), (consent("0"), false), (consent(HeartRateConsent.currentPolicy), true)])
func heartRateIsSentOnlyWithCurrentConsent(consent: String, isSent: Bool) async throws {
    let store = try makeStore([run()]), id = store.all()[0].header.id
    let client = Stub.client(logins: MemoryLogins(valid), consent: { consent }) { request in
        #expect((body(request)["heart_rate"] is NSNull) == !isSent)
        return (200, saved)
    }
    #expect(await syncPendingRuns(store: store, client: client) == .done)
    #expect((store.serverCopy(of: id)?.heartRateConsent != nil) == isSent)
}

@Test func oldSyncMarkIsResentWithHeartRate() async throws {
    let store = try makeStore([run()]), id = store.all()[0].header.id
    try store.markSynced(id) // 同意画面ができる前の、中身のない印
    let current = consent(HeartRateConsent.currentPolicy)
    let client = Stub.client(logins: MemoryLogins(valid), consent: { current }) { request in
        let sent = body(request)
        #expect(sent["revision"] as? Int == 2 && !(sent["heart_rate"] is NSNull))
        return (200, saved)
    }
    #expect(await syncPendingRuns(store: store, client: client) == .done)
    #expect(store.serverCopy(of: id)?.revision == 2)
}

@Test func revokingStopsSendingEvenWhenOffline() async throws {
    let store = try makeStore([run()]), current = consent(HeartRateConsent.currentPolicy)
    let client = Stub.client(logins: MemoryLogins(valid), consent: { current }) { request in
        if request.httpMethod == "DELETE" { return nil } // 圏外
        #expect(body(request)["heart_rate"] is NSNull)
        return (200, saved)
    }
    _ = try await client.me()
    await #expect(throws: APIError.temporary) { try await client.revokeHeartRateConsent(as: valid.userID) }
    #expect(await client.heartRateConsent(of: valid.userID) == nil)
    _ = try await client.upload(store.all()[0], as: valid.userID)
}

@Test func consentIsNotSharedBetweenAccounts() async throws {
    let current = consent(HeartRateConsent.currentPolicy)
    let client = Stub.client(logins: MemoryLogins(valid), consent: { current }) { _ in Issue.record("送ってはいけない"); return nil }
    _ = try await client.me()
    #expect(await client.heartRateConsent(of: UUID()) == nil)
    await #expect(throws: APIError.loginRequired) { try await client.grantHeartRateConsent(as: UUID()) }
}

// MARK: 削除

@Test func deletionWaitsForTheConnection() async throws {
    let store = try makeStore([run(), run(3600)]), logins = MemoryLogins(valid)
    #expect(await syncPendingRuns(store: store, client: Stub.client(logins: logins) { _ in (200, saved) }) == .done)
    let ids = store.all().map(\.header.id)
    try store.delete(ids[0])
    try store.deleteRoute(ids[1])
    #expect(await syncPendingRuns(store: store, client: Stub.client(logins: logins) { _ in nil }) == .retryLater)
    #expect(store.pendingDeletions(for: valid.userID) == [ids[0]] && store.pendingRouteDeletions(for: valid.userID) == [ids[1]])

    // 別のアカウントでは消さない
    let other = MemoryLogins(Login(userID: UUID(), tokens: valid.tokens))
    let refusing = Stub.client(logins: other) { _ in Issue.record("送ってはいけない"); return nil }
    #expect(await syncPendingRuns(store: store, client: refusing) == .done)

    let client = Stub.client(logins: logins) { request in
        #expect(request.httpMethod == "DELETE")
        return request.url!.path.hasSuffix("/gps") ? (204, "") : (404, #"{"code":"not_found"}"#)
    }
    #expect(await syncPendingRuns(store: store, client: client) == .done)
    #expect(store.pendingDeletions(for: valid.userID).isEmpty && store.pendingRouteDeletions(for: valid.userID).isEmpty)
    #expect(store.isDeleted(ids[0]) && store.owner(of: ids[0]) == nil)
    let silent = Stub.client(logins: logins) { _ in Issue.record("もう送るものはない"); return nil }
    #expect(await syncPendingRuns(store: store, client: silent) == .done)
}

@Test func neverSentRunIsDeletedWithoutAServer() async throws {
    let store = try makeStore([run()])
    try store.delete(store.all()[0].header.id)
    let client = Stub.client(logins: MemoryLogins(valid)) { _ in Issue.record("送ってはいけない"); return nil }
    #expect(await syncPendingRuns(store: store, client: client) == .done)
}

@Test func deletingWhileSendingIsNotLost() async throws {
    let store = try makeStore([run(), run(3600), run(7200)]), ids = store.all().reversed().map(\.header.id)
    let client = Stub.client(logins: MemoryLogins(valid)) { request in
        if request.httpMethod == "DELETE" { return (204, "") }
        #expect(!request.url!.path.contains(ids[2].uuidString.lowercased())) // 送る前に消した記録は送らない
        if request.url!.path.contains(ids[0].uuidString.lowercased()) {
            for id in [ids[0], ids[2]] { try! store.delete(id) }
            try! store.deleteRoute(ids[1])
        } else {
            #expect(body(request)["gps"] is NSNull && !(body(request)["score"] is NSNull))
        }
        return (200, saved)
    }
    #expect(await syncPendingRuns(store: store, client: client) == .done)
    #expect(store.pendingDeletions(for: valid.userID).contains(ids[0])) // 次の送信で消す
    #expect(await syncPendingRuns(store: store, client: client) == .done)
    #expect(store.pendingDeletions(for: valid.userID).isEmpty && store.pendingRouteDeletions(for: valid.userID).isEmpty)
    #expect(store.all().map(\.header.id) == [ids[1]] && !store.isSynced(ids[0]))
}

// MARK: 復元

/// 一覧を 2 件ずつ返す、記録の入ったサーバー
private final class FakeRuns: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    let ids: [UUID]
    init(_ count: Int) { ids = (0..<count).map { _ in UUID() } }
    func takeLog() -> [String] { lock.withLock { defer { log = [] }; return log } }

    func reply(_ request: URLRequest) -> (Int, String)? {
        let path = request.url!.path
        guard request.httpMethod == "GET" else { Issue.record("送ってはいけない"); return nil }
        if path.hasSuffix("/runs") {
            let from = query(request.url!)["cursor"].flatMap(Int.init) ?? 0, next = from + 2 < ids.count ? "\"\(from + 2)\"" : "null"
            lock.withLock { log.append("list \(from)") }
            return (200, #"{"items":[\#(ids[from..<min(from + 2, ids.count)].map { #"{"id":"\#($0)"}"# }.joined(separator: ","))],"next_cursor":\#(next)}"#)
        }
        guard let index = ids.firstIndex(where: { path.contains($0.uuidString.lowercased()) }) else { return (404, #"{"code":"not_found"}"#) }
        if path.hasSuffix("/series") {
            return (200, #"{"gps":[{"elapsed_ms":[0,1000],"lat":[35,35.1],"lon":[139,139],"altitude_m":[0,0],"accuracy_m":[5,5]}],"cadence":null,"heart_rate":null}"#)
        }
        lock.withLock { log.append("get \(index)") }
        return (200, #"""
        {"id":"\#(ids[index])","revision":2,"primary_device":"watch","started_at":"2026-09-2\#(9 - index)T14:13:20.12Z","ended_at":"2026-09-2\#(9 - index)T14:20:00.12Z",
        "time_zone":"Asia/Tokyo","distance_m":1000,"moving_ms":360000,"goal":{"type":"duration","duration_s":300,"target_pace_s":360},
        "splits":[{"split_no":1,"distance_m":1000,"moving_ms":360000,"is_valid":true}],"gps_deleted_at":\#(index == 0 ? #""2026-10-01T00:00:00Z""# : "null")}
        """#)
    }
}

@Test func missingRunsAreRestoredOnce() async throws {
    let server = FakeRuns(5), store = try makeStore([]), user = valid.userID
    let client = Stub.client(logins: MemoryLogins(valid), server.reply)
    #expect(await syncPendingRuns(store: store, client: client) == .done)
    #expect(await restoreRuns(store: store, client: client) == .done)
    #expect(server.takeLog() == ["list 0", "get 0", "get 1", "list 2", "get 2", "get 3", "list 4", "get 4"])
    #expect(store.visible().map(\.header.id) == server.ids && store.visible().allSatisfy { $0.distanceM == 1000 && $0.movingMs == 360_000 })
    #expect(server.ids.map { store.load($0)!.isRouteDeleted } == [true, false, false, false, false])
    #expect(store.load(server.ids[0])!.segments.isEmpty && store.load(server.ids[1])!.segments[0].map(\.lat) == [35, 35.1])
    #expect(store.pendingRouteDeletions(for: user).isEmpty)

    // 2 回目は新しい方だけを確かめ、端末で消した記録は戻さない。戻した記録を送り直さない
    try store.delete(server.ids[1])
    #expect(await restoreRuns(store: store, client: client) == .done)
    #expect(server.takeLog() == ["list 0"] && store.visible().count == 4)
    try store.confirmDeletion(server.ids[1])
    #expect(await syncPendingRuns(store: store, client: client) == .done)
    #expect(await restoreRuns(store: store, client: client) == .done)
    #expect(store.visible().count == 4)
}

@Test func interruptedRestorationContinues() async throws {
    let server = FakeRuns(5), store = try makeStore([]), logins = MemoryLogins(valid)
    try store.claimRuns(for: valid.userID)
    try store.setRestorationComplete(true, for: valid.userID) // 前に終えた後、古いバックアップから端末を戻した
    let failing = Stub.client(logins: logins) { request in
        server.ids[2...].contains { request.url!.path.contains($0.uuidString.lowercased()) } ? nil : server.reply(request)
    }
    #expect(await restoreRuns(store: store, client: failing) == .retryLater)
    #expect(store.visible().map(\.header.id) == Array(server.ids[..<2]) && !store.isRestorationComplete(for: valid.userID))

    let oneBroken = Stub.client(logins: logins) { request in
        request.url!.path.contains(server.ids[2].uuidString.lowercased()) ? (500, "{}") : server.reply(request)
    }
    #expect(await restoreRuns(store: store, client: oneBroken) == .retryLater)
    #expect(store.visible().count == 4)
    #expect(await restoreRuns(store: store, client: Stub.client(logins: logins, server.reply)) == .done)
    #expect(store.visible().map(\.header.id) == server.ids && store.isRestorationComplete(for: valid.userID))
}

@Test func runDeletedElsewhereIsSkipped() async throws {
    let server = FakeRuns(3), store = try makeStore([])
    let client = Stub.client(logins: MemoryLogins(valid)) { request in
        request.url!.path.contains(server.ids[1].uuidString.lowercased()) ? (404, #"{"code":"not_found"}"#) : server.reply(request)
    }
    #expect(await restoreRuns(store: store, client: client) == .done)
    #expect(store.all().map(\.header.id) == [server.ids[0], server.ids[2]])
}

// MARK: タイムラインとフォロー

@Test func timelineIsDecoded() async throws {
    let id = UUID()
    let client = Stub.client(logins: MemoryLogins(valid)) { request in
        #expect(query(request.url!) == ["cursor": "x"])
        return (200, #"""
        {"items":[{"run_id":"\#(id)","user":{"id":"\#(id)","display_name":"花子","avatar_url":null},"started_at":"2026-12-01T00:00:00Z","time_zone":"Asia/Tokyo",
        "distance_m":5000.5,"moving_ms":1800000,"avg_pace_s":360,"score_total":null,"route":[[[35.1,139.1],[35.2,139.2]]]}],"next_cursor":null}
        """#)
    }
    let page = try await client.timeline(after: "x", as: valid.userID)
    #expect(page.nextCursor == nil && page.items.map(\.id) == [id])
    #expect(page.items[0].user.displayName == "花子" && page.items[0].route == [[[35.1, 139.1], [35.2, 139.2]]] && page.items[0].scoreTotal == nil)
}

// MARK: Google ログイン

private func query(_ url: URL) -> [String: String] {
    Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
}

private func hash(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

@Test func googleLoginExchangesTheCode() async throws {
    let google = try #require(GoogleLogin(clientID: "123-abc.apps.googleusercontent.com"))
    let sent = query(google.authorizationURL), redirect = "com.googleusercontent.apps.123-abc:/oauth2redirect"
    #expect(sent["redirect_uri"] == redirect && sent["scope"] == "openid" && sent["code_challenge_method"] == "S256")
    let session = Stub.session { request in
        let body = request.httpBodyStream.map { stream -> Data in
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: 4096), n > 0 { data.append(contentsOf: buffer[..<n]) }
            return data
        } ?? request.httpBody!
        let raw = String(decoding: body, as: UTF8.self), form = query(URL(string: "x:?\(raw)")!)
        #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")
        #expect(raw.contains("4%2Fx%2By") || raw.contains("4/x%2By"))
        #expect(form["code"] == "4/x+y" && form["redirect_uri"] == redirect && form["client_secret"] == nil)
        let challenge = hash(form["code_verifier"]!).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        #expect(form["code_verifier"]!.count == 43 && challenge == sent["code_challenge"])
        return (200, #"{"id_token":"token","access_token":"unused"}"#)
    }
    let credential = try await google.credential(from: URL(string: "\(redirect)?state=\(sent["state"]!)&code=4/x%2By")!, session: session)
    #expect(credential.idToken == "token" && credential.nonce.count >= 16)
    #expect(hash(credential.nonce).map { String(format: "%02x", $0) }.joined() == sent["nonce"]) // サーバーが確かめる関係
}

@Test func googleLoginRejectsBadResponses() async throws {
    #expect(GoogleLogin(clientID: "") == nil && GoogleLogin(clientID: "abc.example.com") == nil)
    let google = try #require(GoogleLogin(clientID: "123.apps.googleusercontent.com"))
    let state = query(google.authorizationURL)["state"]!, base = "com.googleusercontent.apps.123:/oauth2redirect"
    let unused = Stub.session { _ in Issue.record("通信してはいけない"); return nil }
    for (url, failure) in [("\(base)?state=other&code=c", GoogleLogin.Failure.invalidResponse), ("\(base)?code=c", .invalidResponse),
                           ("other:/oauth2redirect?state=\(state)&code=c", .invalidResponse), ("\(base)?state=\(state)", .invalidResponse),
                           ("\(base)?state=\(state)&error=access_denied", .denied)] {
        await #expect(throws: failure) { try await google.credential(from: URL(string: url)!, session: unused) }
    }
    let ok = URL(string: "\(base)?state=\(state)&code=c")!
    for (reply, failure) in [(nil, GoogleLogin.Failure.temporary), ((503, "{}"), .temporary), ((400, #"{"error":"invalid_grant"}"#), .invalidResponse), ((200, saved), .invalidResponse)] as [((Int, String)?, GoogleLogin.Failure)] {
        await #expect(throws: failure) { try await google.credential(from: ok, session: Stub.session { _ in reply }) }
    }
}

// MARK: 本物のサーバー（server/cmd/devapi）

private let server = ProcessInfo.processInfo.environment["RUNOVA_API_URL"].flatMap(URL.init)

@Suite(.enabled(if: server != nil, "RUNOVA_API_URLがないため省略"))
struct ServerTests {
    private func login() async throws -> (APIClient, MemoryLogins) {
        let logins = MemoryLogins(), client = APIClient(baseURL: server!, logins: logins)
        _ = try await client.login(provider: "google", idToken: "dev:\(UUID())", nonce: UUID().uuidString)
        return (client, logins)
    }

    private func get(_ path: String, _ logins: MemoryLogins) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "\(server!)/\(path)")!)
        request.setValue("Bearer \(logins.load()!.tokens.accessToken)", forHTTPHeaderField: "Authorization")
        return try #require(try JSONSerialization.jsonObject(with: await URLSession.shared.data(for: request).0) as? [String: Any])
    }

    @Test func runsArriveExactlyOnce() async throws {
        let store = try makeStore([run(), run(86_400, device: .iphone, meters: 300, zone: "GMT")])
        let (client, logins) = try await login()
        #expect(try await client.me().displayName == "ランナー")
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        for run in store.all() { for _ in 0..<2 { _ = try await client.upload(run, as: client.userID!) } } // 計 3 回
        let items = try #require(try await get("runs", logins)["items"] as? [[String: Any]])
        #expect(items.count == 2)

        // サーバーに残った値が端末の計算と同じこと
        let local = store.all()[1], id = local.header.id.uuidString.lowercased()
        let detail = try await get("runs/\(id)", logins)
        #expect(abs((detail["distance_m"] as! Double) - local.distanceM) < 0.01 && detail["moving_ms"] as? Int == local.movingMs)
        #expect((detail["score"] as? [String: Any])?["total"] as? Int == local.score?.total)
        #expect((detail["splits"] as? [Any])?.count == local.splits.count)
        let series = try await get("runs/\(id)/series", logins)
        let gps = try #require(series["gps"] as? [[String: Any]])
        #expect(gps.map { ($0["elapsed_ms"] as! [Int]) } == local.segments.map { $0.map(\.ms) })
        #expect(gps.map { ($0["lat"] as! [Double]) } == local.segments.map { $0.map(\.lat) })
        #expect(series["heart_rate"] is NSNull)
    }

    @Test func followersSeeRunsAfterApproval() async throws {
        let store = try makeStore([run(meters: 3000)])
        let (runner, _) = try await login(), (fan, _) = try await login()
        let runnerID = runner.userID!, fanID = fan.userID!, name = "走者\(UUID().uuidString.prefix(8))"
        try await runner.updateProfile(from: Profile(displayName: "ランナー", defaultTargetPaceS: nil), to: Profile(displayName: name, defaultTargetPaceS: nil), as: runnerID)
        #expect(await syncPendingRuns(store: store, client: runner) == .done)

        #expect(try await fan.searchUsers(name, as: fanID).map(\.followStatus) == [.none])
        try await fan.follow(runnerID, as: fanID)
        #expect(try await fan.searchUsers(name, as: fanID).map(\.followStatus) == [.requested])
        #expect(try await fan.timeline(as: fanID).items.isEmpty)
        #expect(try await runner.follows(as: runnerID).requests.map(\.id) == [fanID])
        try await runner.approveFollower(fanID, as: runnerID)
        let posts = try await fan.timeline(as: fanID).items
        #expect(posts.map(\.id) == store.all().map(\.header.id) && posts[0].user.displayName == name && posts[0].route?.isEmpty == false)
        #expect(try await fan.follows(as: fanID).following.map(\.id) == [runnerID])
        try await runner.removeFollower(fanID, as: runnerID)
        #expect(try await fan.timeline(as: fanID).items.isEmpty)
        try await fan.unfollow(runnerID, as: fanID) // もうなくても成功する
        try await runner.approveFollower(fanID, as: runnerID)
    }

    @Test func heartRateFollowsTheConsent() async throws {
        let store = try makeStore([run(meters: 300), run(3600, meters: 300)]), (client, logins) = try await login()
        let user = client.userID!, runs = store.all()
        func sync() async -> SyncOutcome { await syncPendingRuns(store: store, client: client) }
        func onServer() async throws -> [[Int]?] {
            var all: [[Int]?] = []
            for run in runs {
                let series = try await get("runs/\(run.header.id.uuidString.lowercased())/series", logins)
                all.append((series["heart_rate"] as? [String: Any])?["bpm"] as? [Int])
            }
            return all
        }
        let bpm = runs.map { Optional($0.heartRates.map(\.bpm)) }

        #expect(await sync() == .done)
        #expect(try await onServer() == [nil, nil])
        try await client.grantHeartRateConsent(as: user) // 送信済みの分も届く
        for _ in 0..<2 { #expect(await sync() == .done) }
        #expect(try await onServer() == bpm)
        #expect(runs.map { store.serverCopy(of: $0.header.id)?.revision } == [2, 2]) // 2 回目は送っていない

        try await client.revokeHeartRateConsent(as: user)
        #expect(try await onServer() == [nil, nil])
        #expect(await sync() == .done)
        #expect(try await onServer() == [nil, nil])
        #expect(try await client.me().heartRateConsent == nil && store.all()[0].heartRates.count == bpm[0]!.count) // 端末には残る

        // 別の端末で同意し直しても、消えた分を送り直す
        try await APIClient(baseURL: server!, logins: logins).grantHeartRateConsent(as: user)
        #expect(await sync() == .done)
        #expect(try await onServer() == bpm)
    }

    @Test func deletionsReachTheServer() async throws {
        let store = try makeStore([run(), run(3600), run(7200)]), (client, logins) = try await login(), user = client.userID!
        let runs = store.all(), ids = runs.map(\.header.id)
        func path(_ id: UUID) -> String { "runs/\(id.uuidString.lowercased())" }
        _ = try await client.upload(runs[2], as: user) // 位置ごと保存されたが、応答が届かなかった
        try store.deleteRoute(ids[2])
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        #expect(try await get(path(ids[2]) + "/series", logins)["gps"] is NSNull)

        try store.delete(ids[0])
        try store.deleteRoute(ids[1])
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        #expect(try await get(path(ids[0]), logins)["code"] as? String == "not_found")
        #expect((try await get("runs", logins)["items"] as? [Any])?.count == 2)
        for id in ids[1...] {
            let detail = try await get(path(id), logins), local = try #require(store.load(id))
            #expect(try await get(path(id) + "/series", logins)["gps"] is NSNull)
            #expect(abs((detail["distance_m"] as! Double) - local.distanceM) < 0.01 && detail["gps_deleted_at"] is String)
            #expect((detail["score"] as? [String: Any])?["total"] as? Int == local.score?.total && local.score != nil)
        }
    }

    @Test func reinstalledAppGetsItsRunsBack() async throws {
        let old = try makeStore([run(), run(3600, device: .iphone, meters: 300, zone: "GMT"), run(7200)] + (3..<105).map { run(Double($0) * 3600, meters: 20) })
        let (client, logins) = try await login(), user = client.userID!
        try await client.grantHeartRateConsent(as: user)
        let removed = old.all().last!.header.id
        try old.deleteRoute(removed)
        #expect(await syncPendingRuns(store: old, client: client) == .done)

        let new = try makeStore([]), fresh = APIClient(baseURL: server!, logins: logins)
        #expect(await syncPendingRuns(store: new, client: fresh) == .done)
        #expect(await restoreRuns(store: new, client: fresh) == .done)
        let before = old.all(), after = new.all()
        #expect(after.count == 105 && after.map(\.header.id) == before.map(\.header.id))
        for (a, b) in zip(after, before) {
            #expect(a.header.device == b.header.device && a.header.goal == b.header.goal && a.header.timeZone == b.header.timeZone)
            #expect(abs(a.header.startedAt.timeIntervalSince(b.header.startedAt)) < 0.001 && abs(a.endedAt.timeIntervalSince(b.endedAt)) < 0.001)
            #expect(a.distanceM == b.distanceM && a.movingMs == b.movingMs && a.goalReached == b.goalReached)
            #expect(a.score?.total == b.score?.total && a.splits.map(\.number) == b.splits.map(\.number))
            #expect(zip(a.splits, b.splits).allSatisfy { $0.distanceM == $1.distanceM && abs($0.movingMs - $1.movingMs) <= 1 && $0.isValid == $1.isValid })
            #expect(a.segments == b.segments && a.isRouteDeleted == b.isRouteDeleted)
            #expect(a.heartRates.map(\.bpm) == b.heartRates.map(\.bpm) && a.heartRates.map(\.ms) == b.heartRates.map(\.ms))
            #expect(a.cadences.map(\.spm) == b.cadences.map(\.spm))
        }
        #expect(new.load(removed)!.isRouteDeleted)

        // 戻した記録は送り直さない。同意し直したときは、心拍数を送り直せる
        #expect(await syncPendingRuns(store: new, client: fresh) == .done)
        #expect(after.allSatisfy { new.serverCopy(of: $0.header.id)?.revision == 1 })
        try await fresh.revokeHeartRateConsent(as: user)
        try await fresh.grantHeartRateConsent(as: user)
        #expect(await syncPendingRuns(store: new, client: fresh) == .done)
        let path = "runs/\(before[104 - 2].header.id.uuidString.lowercased())"
        #expect(try await get(path, logins)["revision"] as? Int == 2)
        #expect(!(try await get(path + "/series", logins)["heart_rate"] is NSNull))
    }

    @Test func deletedAccountCanStartOver() async throws {
        let store = try makeStore([run(), run(3600)]), name = "dev:\(UUID())", logins = MemoryLogins()
        let client = APIClient(baseURL: server!, logins: logins)
        func login() async throws -> UUID { try await client.login(provider: "google", idToken: name, nonce: UUID().uuidString).id }
        let user = try await login()
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        let old = logins.load()
        try await client.deleteAccount(user)
        #expect(logins.load() == nil)
        logins.save(old) // 応答が届かなかったとして、もう一度送る
        try await client.deleteAccount(user)
        logins.save(old)
        await #expect(throws: APIError.loginRequired) { try await client.me() }
        try store.forget(user, deletingRuns: false)

        // 登録し直すと別のアカウントになり、残した記録を送れる
        let new = try await login()
        #expect(new != user)
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        #expect((try await get("runs", logins)["items"] as? [Any])?.count == 2 && store.visible().count == 2)
    }

    @Test func profileIsSavedOnTheServer() async throws {
        let logins = MemoryLogins(), client = APIClient(baseURL: server!, logins: logins)
        let me = try await client.login(provider: "google", idToken: "dev:\(UUID())", nonce: UUID().uuidString)
        #expect(await client.profile(of: me.id) == nil && me.profile.defaultTargetPaceS == nil)
        let named = Profile(displayName: "花子👟", defaultTargetPaceS: 330)
        try await client.updateProfile(from: me.profile, to: named, as: me.id)
        #expect(await client.profile(of: me.id) == named)
        #expect(await client.profile(of: UUID()) == nil)

        // 別の端末が古い値から名前だけを変えても、ペースは戻らない
        try await client.updateProfile(from: me.profile, to: Profile(displayName: "太郎", defaultTargetPaceS: nil), as: me.id)
        #expect(try await client.me().profile == Profile(displayName: "太郎", defaultTargetPaceS: 330))
        try await client.updateProfile(from: Profile(displayName: "太郎", defaultTargetPaceS: 330), to: Profile(displayName: "太郎", defaultTargetPaceS: nil), as: me.id)
        #expect(try await client.me().profile.defaultTargetPaceS == nil)

        // アプリの上限ちょうどの名前を、サーバーも受け付ける。1 文字でも超えたらどちらも断る
        let long = String(repeating: "👟", count: 50)
        try await client.updateProfile(from: me.profile, to: Profile(displayName: long, defaultTargetPaceS: nil), as: me.id)
        #expect(Profile.isValid(displayName: long) && !Profile.isValid(displayName: long + "a"))
        await #expect(throws: APIError.rejected(code: "invalid_request")) {
            try await client.updateProfile(from: me.profile, to: Profile(displayName: long + "a", defaultTargetPaceS: nil), as: me.id)
        }
    }

    @Test func avatarIsSavedOnTheServer() async throws {
        let (client, _) = try await login(), user = client.userID!
        let jpeg = try #require(AvatarImage.jpeg(from: photo(width: 800, height: 600)))
        try await client.setAvatar(jpeg, as: user)
        let version = await client.avatarVersion(of: user)
        #expect(try await client.avatar(as: user) == jpeg)
        #expect(try await client.me().avatarUrl == version ?? nil && version != .some(nil))
        try await client.setAvatar(nil, as: user)
        #expect(try await client.me().avatarUrl == nil)
        await #expect(throws: APIError.rejected(code: "not_found")) { try await client.avatar(as: user) }
    }

    @Test func lostResponseStillDeliversHeartRate() async throws {
        let store = try makeStore([run(meters: 300)]), (client, logins) = try await login(), user = client.userID!
        _ = try await client.upload(store.all()[0], as: user) // 保存されたが、応答が届かず印が付かなかった
        try await client.grantHeartRateConsent(as: user)
        #expect(await syncPendingRuns(store: store, client: client) == .retryLater)
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        #expect(!(try await get("runs/\(store.all()[0].header.id.uuidString.lowercased())/series", logins)["heart_rate"] is NSNull))
    }

    @Test func statsMatchTheServer() async throws {
        // 9/20（日）23:30 と 9/21（月）0:30 の東京、年をまたぐ週、同じ瞬間でも日付が違う土地
        let store = try makeStore([run(-85_393, meters: 1200), run(-81_793, meters: 700), run(8_720_000, meters: 900),
                                   run(-81_793, meters: 400, zone: "America/New_York")])
        let (client, logins) = try await login()
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        for unit in StatsUnit.allCases {
            let local = Stats.buckets(of: store.visible(), by: unit, minimumCount: 20, now: Date(timeIntervalSince1970: 1_800_000_000), zone: .gmt)
            let day = Date.ISO8601FormatStyle().year().month().day()
            let path = "stats?unit=\(unit.rawValue)&from=\(local[0].start.formatted(day))&to=\(local.last!.end.formatted(day))"
            let remote = try #require(try await get(path, logins)["buckets"] as? [[String: Any]])
            #expect(remote.map { $0["start_date"] as? String } == local.map { $0.start.formatted(day) })
            #expect(remote.map { $0["run_count"] as? Int } == local.map(\.runCount) && local.map(\.runCount).reduce(0, +) == 4)
            #expect(remote.map { $0["moving_ms"] as? Int } == local.map(\.movingMs))
            for (r, l) in zip(remote, local) {
                #expect(abs(r["distance_m"] as! Double - l.distanceM) < 0.01)
                #expect(abs((r["avg_pace_s"] as? Double ?? -1) - (l.averagePaceS ?? -1)) < 0.01)
            }
        }
    }

    @Test func expiredTokenIsRefreshedOnce() async throws {
        let store = try makeStore((0..<8).map { run(Double($0) * 3600, meters: 200) })
        let (client, logins) = try await login()
        let old = logins.load()!
        logins.save(old.with(accessToken: old.tokens.accessToken, expiresAt: .distantPast))
        await withTaskGroup(of: Void.self) { group in
            for run in store.all() { group.addTask { do { _ = try await client.upload(run, as: client.userID!) } catch { Issue.record(error) } } }
        }
        #expect(logins.load()?.tokens.refreshToken != old.tokens.refreshToken)
        // 端末の時計では有効でも、サーバーに断られたら交換する
        let current = logins.load()!
        logins.save(current.with(accessToken: "broken", expiresAt: .distantFuture))
        #expect(await syncPendingRuns(store: store, client: client) == .done)
    }

    @Test func logoutEndsTheSession() async throws {
        let (client, logins) = try await login(), old = logins.load()
        try await client.logout()
        #expect(logins.load() == nil && client.userID == nil)
        logins.save(old)
        await #expect(throws: APIError.loginRequired) { try await client.me() }
        #expect(logins.load() == nil)
    }

    @Test func offlineRunIsSentLater() async throws {
        let store = try makeStore([run()]), (client, logins) = try await login()
        let offline = APIClient(baseURL: URL(string: "http://127.0.0.1:1/v1")!, logins: logins)
        #expect(await syncPendingRuns(store: store, client: offline) == .retryLater)
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        #expect(store.isSynced(store.all()[0].header.id))
    }
}
