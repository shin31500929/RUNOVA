import Foundation
import Observation
import RunCore
import WatchConnectivity

/// 端末内の履歴。Watch から届いた記録もここで受け取る。
@MainActor @Observable
final class RunLibrary: NSObject {
    private(set) var runs: [RunState] = []
    private(set) var importFailed = false
    @ObservationIgnored var onImport: () -> Void = {}
    @ObservationIgnored var onDelete: () -> Void = {}
    @ObservationIgnored private nonisolated let store: RunStore

    init(store: RunStore) {
        self.store = store
        super.init()
        reload()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    func reload() { runs = store.visible() }
    func file(for run: RunState) -> URL { store.url(for: run.header.id) }

    func delete(_ run: RunState) throws {
        defer { reload() }
        try store.delete(run.header.id)
        deleted(run)
    }

    /// 地図などに使う位置だけを消す。距離やスコアは残る
    func deleteRoute(of run: RunState) throws {
        defer { reload() }
        try store.deleteRoute(run.header.id)
        deleted(run)
    }

    private func deleted(_ run: RunState) {
        if run.header.device == .watch { deleteFromWatch([run.header.id]) }
        onDelete()
    }

    /// Watch には転送後も控えが残っている
    func deleteFromWatch(_ ids: [UUID]) {
        guard WCSession.isSupported() else { return }
        for id in ids { WCSession.default.transferUserInfo(["deleted": id.uuidString]) }
    }

    private func received(failed: Bool) {
        importFailed = failed
        reload()
        onImport()
    }
}

extension RunLibrary: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() } // Watch を切り替えたとき

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // 届いたファイルはこの処理を抜けると消えるため、先に保存する
        let id = try? store.importFile(file.fileURL)
        if let id {
            let isDeleted = store.isDeleted(id) || store.load(id)?.isRouteDeleted == true
            session.transferUserInfo([isDeleted ? "deleted" : "saved": id.uuidString])
        }
        Task { @MainActor in received(failed: id == nil) }
    }
}
