import Foundation
import Testing
@testable import RunAPI
@testable import RunCore

private final class MemoryTokens: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: Tokens?
    init(_ tokens: Tokens? = nil) { self.tokens = tokens }
    func load() -> Tokens? { lock.withLock { tokens } }
    func save(_ tokens: Tokens?) { lock.withLock { self.tokens = tokens } }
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

// MARK: 失敗したときの扱い

private final class Stub: URLProtocol, @unchecked Sendable {
    typealias Reply = @Sendable (URLRequest) -> (Int, String)?
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]

    static func client(tokens: MemoryTokens, _ reply: @escaping Reply) -> APIClient {
        let host = UUID().uuidString.lowercased()
        lock.withLock { replies[host] = reply }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return APIClient(baseURL: URL(string: "http://\(host)/v1")!, tokens: tokens, session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let (status, body) = Self.lock.withLock({ Self.replies[request.url!.host()!] })!(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private let valid = Tokens(accessToken: "a", accessTokenExpiresAt: .distantFuture, refreshToken: "r")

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
    ((200, "{}"), .done, 3, 0),
] as [((Int, String)?, SyncOutcome, Int, Int)])
func responsesAreHandled(reply: (Int, String)?, outcome: SyncOutcome, synced: Int, rejected: Int) async throws {
    let store = try makeStore([run(), run(3600), run(7200)]), tokens = MemoryTokens(valid)
    #expect(await syncPendingRuns(store: store, client: Stub.client(tokens: tokens) { _ in reply }) == outcome)
    let ids = store.all().map(\.header.id)
    #expect(ids.count == 3 && ids.filter(store.isSynced).count == synced && ids.filter(store.isRejected).count == rejected)
    #expect((tokens.load() == nil) == (outcome == .loginRequired))
}

@Test func oneBrokenRunDoesNotBlockOthers() async throws {
    let store = try makeStore([run(), run(3600), run(7200)])
    let broken = store.all()[1].header.id
    let client = Stub.client(tokens: MemoryTokens(valid)) { $0.url!.path.contains(broken.uuidString.lowercased()) ? (500, "{}") : (200, "{}") }
    #expect(await syncPendingRuns(store: store, client: client) == .retryLater)
    #expect(store.all().map(\.header.id).filter { !store.isSynced($0) } == [broken])
}

@Test func unfinishedRunIsNotSent() async throws {
    let store = try makeStore([run().dropLast()])
    let client = Stub.client(tokens: MemoryTokens(valid)) { _ in Issue.record("送ってはいけない"); return (200, "{}") }
    #expect(await syncPendingRuns(store: store, client: client) == .done)
}

// MARK: 本物のサーバー（server/cmd/devapi）

private let server = ProcessInfo.processInfo.environment["RUNOVA_API_URL"].flatMap(URL.init)

@Suite(.enabled(if: server != nil, "RUNOVA_API_URLがないため省略"))
struct ServerTests {
    private func login() async throws -> (APIClient, MemoryTokens) {
        let tokens = MemoryTokens(), client = APIClient(baseURL: server!, tokens: tokens)
        _ = try await client.login(provider: "google", idToken: "dev:\(UUID())", nonce: UUID().uuidString)
        return (client, tokens)
    }

    private func get(_ path: String, _ tokens: MemoryTokens) async throws -> [String: Any] {
        var request = URLRequest(url: server!.appending(path: path))
        request.setValue("Bearer \(tokens.load()!.accessToken)", forHTTPHeaderField: "Authorization")
        return try #require(try JSONSerialization.jsonObject(with: await URLSession.shared.data(for: request).0) as? [String: Any])
    }

    @Test func runsArriveExactlyOnce() async throws {
        let store = try makeStore([run(), run(86_400, device: .iphone, meters: 300, zone: "GMT")])
        let (client, tokens) = try await login()
        #expect(try await client.me().displayName == "ランナー")
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        for run in store.all() { for _ in 0..<2 { try await client.upload(run) } } // 計 3 回
        let items = try #require(try await get("runs", tokens)["items"] as? [[String: Any]])
        #expect(items.count == 2)

        // サーバーに残った値が端末の計算と同じこと
        let local = store.all()[1], id = local.header.id.uuidString.lowercased()
        let detail = try await get("runs/\(id)", tokens)
        #expect(abs((detail["distance_m"] as! Double) - local.distanceM) < 0.01 && detail["moving_ms"] as? Int == local.movingMs)
        #expect((detail["score"] as? [String: Any])?["total"] as? Int == local.score?.total)
        #expect((detail["splits"] as? [Any])?.count == local.splits.count)
        let series = try await get("runs/\(id)/series", tokens)
        let gps = try #require(series["gps"] as? [[String: Any]])
        #expect(gps.map { ($0["elapsed_ms"] as! [Int]) } == local.segments.map { $0.map(\.ms) })
        #expect(gps.map { ($0["lat"] as! [Double]) } == local.segments.map { $0.map(\.lat) })
        #expect(series["heart_rate"] is NSNull)
    }

    @Test func expiredTokenIsRefreshedOnce() async throws {
        let store = try makeStore((0..<8).map { run(Double($0) * 3600, meters: 200) })
        let (client, tokens) = try await login()
        let old = tokens.load()!
        tokens.save(Tokens(accessToken: old.accessToken, accessTokenExpiresAt: .distantPast, refreshToken: old.refreshToken))
        await withTaskGroup(of: Void.self) { group in
            for run in store.all() { group.addTask { do { try await client.upload(run) } catch { Issue.record(error) } } }
        }
        #expect(tokens.load()?.refreshToken != old.refreshToken)
        // 端末の時計では有効でも、サーバーに断られたら交換する
        let current = tokens.load()!
        tokens.save(Tokens(accessToken: "broken", accessTokenExpiresAt: .distantFuture, refreshToken: current.refreshToken))
        #expect(await syncPendingRuns(store: store, client: client) == .done)
    }

    @Test func logoutEndsTheSession() async throws {
        let (client, tokens) = try await login(), old = tokens.load()
        try await client.logout()
        #expect(tokens.load() == nil && !client.isLoggedIn)
        tokens.save(old)
        await #expect(throws: APIError.loginRequired) { try await client.me() }
        #expect(tokens.load() == nil)
    }

    @Test func offlineRunIsSentLater() async throws {
        let store = try makeStore([run()]), (client, tokens) = try await login()
        let offline = APIClient(baseURL: URL(string: "http://127.0.0.1:1/v1")!, tokens: tokens)
        #expect(await syncPendingRuns(store: store, client: offline) == .retryLater)
        #expect(await syncPendingRuns(store: store, client: client) == .done)
        #expect(store.isSynced(store.all()[0].header.id))
    }
}
