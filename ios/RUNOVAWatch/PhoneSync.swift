import Foundation
import Observation
import RunCore
import WatchConnectivity

/// 保存した走行を iPhone へ送る。iPhone が近くになければ、つながったときに OS が送る。
/// ただし、iPhone にアプリがないと判断されると OS は転送を取り消す。そのため、iPhone から「保存した」と
/// 返事が来るまでは送信済みにせず、接続の状態が変わったときと画面を開いたときに送り直す。
@MainActor @Observable
final class PhoneSync: NSObject {
    static let idKey = "runID"
    /// iPhone で設定した目標ペース。iPhone が近くになくても使えるよう、端末に控える
    private(set) var defaultPaceS = UserDefaults.standard.object(forKey: "defaultPaceS") as? Int
    @ObservationIgnored private let store: RunStore

    init(store: RunStore) {
        self.store = store
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func sendPending() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isCompanionAppInstalled else { return }
        let sending = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?[Self.idKey] as? String })
        for run in store.all() where run.isFinished && !store.isSynced(run.header.id) {
            let id = run.header.id
            if !sending.contains(id.uuidString) { session.transferFile(store.url(for: id), metadata: [Self.idKey: id.uuidString]) }
        }
    }

    private func apply(_ context: WatchContext) {
        guard context.defaultPaceS != defaultPaceS else { return }
        defaultPaceS = context.defaultPaceS
        UserDefaults.standard.set(defaultPaceS, forKey: "defaultPaceS")
    }

    private func confirmed(_ id: UUID) {
        try? store.markSynced(id)
    }
}

extension PhoneSync: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        let context = WatchContext(session.receivedApplicationContext) // アプリを閉じている間に届いた分
        Task { @MainActor in
            if let context { apply(context) }
            sendPending()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let context = WatchContext(applicationContext) else { return }
        Task { @MainActor in apply(context) }
    }

    nonisolated func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        Task { @MainActor in sendPending() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in sendPending() }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let id = (userInfo["saved"] as? String).flatMap(UUID.init) { Task { @MainActor in confirmed(id) } }
        // iPhone で記録か GPS ログを消した。Watch に残る控えも消す
        if let id = (userInfo["deleted"] as? String).flatMap(UUID.init) { Task { @MainActor in try? store.delete(id) } }
    }
}
