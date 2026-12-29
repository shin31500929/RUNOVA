import Foundation
import Network
import Observation
import RunAPI
import RunCore
import UIKit

/// 端末に残っている記録をサーバーへ送る。圏外なら、つながったときに送り直す。
@MainActor @Observable
final class ServerSync {
    enum Status { case synced, sending, pending, rejected }

    private(set) var isLoggedIn = false
    private(set) var isSyncing = false
    private(set) var loginFailed = false
    @ObservationIgnored private let store: RunStore
    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var needsAnotherPass = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryDelay = ServerSync.firstRetry
    private static let firstRetry = 30.0

    /// 送信先が決まっていないビルドでは nil になり、記録は端末にだけ残る。
    static func make(store: RunStore) -> ServerSync? {
        #if DEBUG && targetEnvironment(simulator)
        // 開発用のサーバー（server/cmd/devapi）は、シミュレーターからだけ届く
        return ServerSync(store: store, baseURL: URL(string: "http://127.0.0.1:8080/v1")!)
        #else
        return nil
        #endif
    }

    private init(store: RunStore, baseURL: URL) {
        self.store = store
        client = APIClient(baseURL: baseURL, tokens: KeychainTokens())
        isLoggedIn = client.isLoggedIn
        network.pathUpdateHandler = { @Sendable [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.sync() }
        }
        network.start(queue: .main)
    }

    /// 送信が終わるたびに画面へ反映されるよう、必ず isSyncing を読む。
    func status(of run: RunState) -> Status {
        let sending = isSyncing
        if store.isSynced(run.header.id) { return .synced }
        if store.isRejected(run.header.id) { return .rejected }
        return sending ? .sending : .pending
    }

    func sync() {
        guard !isSyncing else { return needsAnotherPass = true } // 送信中に増えた記録も送る
        isLoggedIn = client.isLoggedIn
        guard isLoggedIn else { return }
        retry?.cancel()
        isSyncing = true
        Task {
            // 走り終えてすぐ画面を閉じても、送り終えるまでの時間をもらう
            let background = UIApplication.shared.beginBackgroundTask()
            var outcome: SyncOutcome
            repeat {
                needsAnotherPass = false
                outcome = await syncPendingRuns(store: store, client: client)
            } while needsAnotherPass && outcome == .done
            isSyncing = false
            isLoggedIn = client.isLoggedIn
            if outcome == .retryLater { scheduleRetry() } else { retryDelay = Self.firstRetry }
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    private func scheduleRetry() {
        let delay = retryDelay
        retryDelay = min(delay * 2, 600)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.sync() }
        }
    }

    func logout() async {
        retry?.cancel()
        try? await client.logout()
        isLoggedIn = client.isLoggedIn
    }

    #if DEBUG
    func developmentLogin() async {
        do {
            _ = try await client.login(provider: "google", idToken: "dev:simulator", nonce: UUID().uuidString)
            loginFailed = false
        } catch {
            loginFailed = true
        }
        sync()
    }
    #endif
}
