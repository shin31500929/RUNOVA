import Foundation
import Observation
import RunCore
import WatchConnectivity

/// 端末内の履歴。Watch から届いた記録もここで受け取る。
@MainActor @Observable
final class RunLibrary: NSObject {
    private(set) var runs: [RunSummary] = []
    /// 起動してから一度でも読み終えたか
    private(set) var isLoaded = false
    private(set) var importFailed = false
    @ObservationIgnored var onImport: () -> Void = {}
    @ObservationIgnored var onDelete: () -> Void = {}
    @ObservationIgnored private var watchContext: WatchContext?
    @ObservationIgnored private nonisolated let store: RunStore
    @ObservationIgnored private let reader: Reader
    @ObservationIgnored private var outlines: [RunSummary: RouteOutline] = [:]
    @ObservationIgnored private var reloads = 0

    init(store: RunStore) {
        self.store = store
        reader = Reader(store: store)
        super.init()
        reload()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    /// 記録が多くても画面を止めないよう、読むのは別のスレッドで行う
    func reload() {
        reloads += 1
        let current = reloads
        Task {
            let runs = await reader.visible()
            guard current == reloads else { return } // 後から始めた読み込みの結果を使う
            self.runs = runs
            isLoaded = true
        }
    }

    /// 地図や区間など、一覧にない内容も読む
    nonisolated func load(_ id: UUID) async -> RunState? { store.load(id) }

    /// 一覧に描くルートの形。GPS ログを消すと控え（RunSummary）が変わるので、古い形は使われない
    func outline(of run: RunSummary) async -> RouteOutline? {
        guard !run.isRouteDeleted else { return nil }
        if let known = outlines[run] { return known }
        let outline = await readOutline(run.header.id)
        outlines[run] = outline
        return outline
    }

    private nonisolated func readOutline(_ id: UUID) async -> RouteOutline? { 
        store.load(id).flatMap { RouteOutline($0.segments.map { $0.map { ($0.lat, $0.lon) } }) }
    }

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

    /// 設定を Watch に送る。まだ送れなければ、送れるようになったときに最新のものを送る
    func sendToWatch(_ context: WatchContext) {
        watchContext = context
        sendWatchContext()
    }

    private func sendWatchContext() {
        guard let watchContext, WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled else { return }
        try? session.updateApplicationContext(watchContext.dictionary)
    }

    private func received(failed: Bool) {
        importFailed = failed
        reload()
        onImport()
    }
}

/// 控えのファイルを同時に書かないよう、1 つずつ読む
private actor Reader {
    let store: RunStore
    init(store: RunStore) { self.store = store }
    func visible() -> [RunSummary] { store.visible() }
}

extension RunLibrary: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        Task { @MainActor in sendWatchContext() }
    }

    /// Watch のアプリが後から入ったとき
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in sendWatchContext() }
    }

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
