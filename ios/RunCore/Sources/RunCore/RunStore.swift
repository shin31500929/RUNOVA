import Foundation

/// 1 行に 1 イベントを追記するファイル。途中で落ちても、書き終えた行までは残る。
public final class Journal {
    /// 要件は 5 秒以内の間隔で保存すること
    static let flushInterval: TimeInterval = 4

    private let handle: FileHandle
    private var buffer = Data()
    private var lastFlush: Date

    fileprivate init(url: URL, now: Date) throws {
        handle = try FileHandle(forUpdating: url)
        lastFlush = now
        // 書きかけの最後の行を捨てる
        let data = try handle.readToEnd() ?? Data()
        let end = data.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? 0
        try handle.truncate(atOffset: UInt64(end))
        try handle.seekToEnd()
    }

    public func append(_ event: Event) throws {
        buffer.append(try JSONEncoder().encode(event))
        buffer.append(UInt8(ascii: "\n"))
    }

    public func flushIfNeeded(now: Date = Date()) throws {
        if abs(now.timeIntervalSince(lastFlush)) >= Self.flushInterval { try flush(now: now) }
    }

    public func flush(now: Date = Date()) throws {
        lastFlush = now
        guard !buffer.isEmpty else { return }
        let offset = try handle.offset()
        do {
            try handle.write(contentsOf: buffer)
            try handle.synchronize()
        } catch {
            // 途中まで書いた分を戻し、次の保存でまとめて書き直す
            try? handle.truncate(atOffset: offset)
            _ = try? handle.seekToEnd()
            throw error
        }
        buffer.removeAll(keepingCapacity: true)
    }

    deinit { try? handle.close() }
}

/// サーバーに保存された内容
public struct ServerCopy: Codable, Sendable, Equatable {
    public let revision: Int
    /// 心拍数も保存したとき、もとになった同意の日時。撤回して同意し直すと、送り直しが必要だとわかる
    public let heartRateConsent: Date?

    public init(revision: Int, heartRateConsent: Date?) {
        self.revision = revision
        self.heartRateConsent = heartRateConsent
    }
}

public struct RunStore: Sendable {
    public enum ImportError: Error { case invalidFile }
    public enum DeletionError: Error { case unreadable }
    private let directory: URL

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func url(for id: UUID) -> URL { directory.appending(path: "\(id.uuidString).jsonl") }
    private func mark(_ id: UUID, _ kind: String) -> URL { directory.appending(path: "\(id.uuidString).\(kind)") }

    public func create(_ header: RunHeader) throws -> Journal {
        try Data().write(to: url(for: header.id), options: .withoutOverwriting)
        let journal = try Journal(url: url(for: header.id), now: header.startedAt)
        try journal.append(.start(header))
        try journal.flush(now: header.startedAt)
        return journal
    }

    public func reopen(_ id: UUID) throws -> Journal { try Journal(url: url(for: id), now: Date()) }

    public func load(_ id: UUID) -> RunState? { Self.read(url(for: id)) }

    /// 新しい順
    public func all() -> [RunState] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "jsonl" }.compactMap(Self.read).filter { !isDeleted($0.header.id) }
            .sorted { $0.header.startedAt > $1.header.startedAt }
    }

    /// 異常終了で途中になっている記録。走り終えた記録は末尾だけを見て飛ばす
    public func unfinished() -> RunState? {
        ids(with: "jsonl").filter { !isDeleted($0) && !Self.endsWithEnd(url(for: $0)) }.compactMap(load)
            .filter { !$0.isFinished }.max { $0.header.startedAt < $1.header.startedAt }
    }

    /// 走り終えて、まだ送り先に保存されていない記録
    public func unsynced() -> [UUID] {
        ids(with: "jsonl").filter { !isSynced($0) && !isDeleted($0) && load($0)?.isFinished == true }
    }

    /// 別の端末から届いた記録を保存する。同じ走行が何度届いても 1 件のままにする。
    @discardableResult
    public func importFile(_ source: URL) throws -> UUID {
        guard let run = Self.read(source), run.isFinished else { throw ImportError.invalidFile }
        let id = run.header.id
        if isDeleted(id) { return id } // 削除した後に届いても、元に戻さない
        if load(id)?.isFinished != true { try Data(contentsOf: source).write(to: url(for: id), options: .atomic) }
        return id
    }

    /// 送り先（Watch なら iPhone、iPhone ならサーバー）に保存された
    public func markSynced(_ id: UUID) throws { try Data().write(to: mark(id, "synced")) }
    public func isSynced(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: mark(id, "synced").path) }

    public func markSynced(_ id: UUID, as copy: ServerCopy) throws {
        try JSONEncoder().encode(copy).write(to: mark(id, "synced"), options: .atomic)
    }

    /// 未送信なら nil。中身のない印は、心拍数を送らなかったころのもの
    public func serverCopy(of id: UUID) -> ServerCopy? {
        guard isSynced(id) else { return nil }
        return (try? Data(contentsOf: mark(id, "synced"))).flatMap { try? JSONDecoder().decode(ServerCopy.self, from: $0) }
            ?? ServerCopy(revision: 1, heartRateConsent: nil)
    }

    /// 送り先に受け付けられなかった。送り直しても変わらない
    public func markRejected(_ id: UUID) throws { try Data().write(to: mark(id, "rejected")) }
    public func isRejected(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: mark(id, "rejected").path) }

    // MARK: ヘルスケア

    /// この端末で走り終え、まだヘルスケアに保存していない。
    /// 印のない記録（Watch から届いた記録や、この機能より前の記録）は保存の対象にしない
    public func markHealthPending(_ id: UUID) throws { try Data().write(to: mark(id, "health-pending")) }
    public func pendingHealth() -> [UUID] { ids(with: "health-pending").filter { !isDeleted($0) } }
    public func confirmHealth(_ id: UUID) throws { try removeFiles(of: id, kinds: ["health-pending"]) }

    // MARK: 削除

    /// 記録を端末から消す。遅れて届いた分を受け付けないよう、走行 ID だけの印を残す。
    /// 持ち主のある記録では持ち主の印も残し、サーバーから消せたら confirmDeletion で消す。
    public func delete(_ id: UUID) throws {
        try Data().write(to: mark(id, "deleted"))
        try removeFiles(of: id, kinds: ["jsonl", "synced", "rejected", "route-deletion", "health-pending"])
    }

    public func isDeleted(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: mark(id, "deleted").path) }

    /// サーバーからまだ消せていない記録
    public func pendingDeletions(for user: UUID) -> [UUID] { ids(with: "deleted").filter { owner(of: $0) == user } }

    public func confirmDeletion(_ id: UUID) throws { try removeFiles(of: id, kinds: ["jsonl", "synced", "rejected", "route-deletion", "owner"]) }

    /// 位置だけを消し、距離、時間、区間、スコアは残す。
    public func deleteRoute(_ id: UUID) throws {
        guard !isDeleted(id), let data = try? Data(contentsOf: url(for: id)), let run = Self.read(data), run.isFinished else { throw DeletionError.unreadable }
        guard !run.isRouteDeleted else { return }
        var events = [Event.start(run.header), .routeDeleted(RouteSummary(distanceM: run.distanceM, splits: run.splits))]
        for event in Self.events(data) {
            switch event {
            case .start, .fix, .routeDeleted, .end: continue
            case .restored(var result):
                result.segments = []
                events.append(.restored(result))
            default: events.append(event)
            }
        }
        events.append(.end(ms: run.endMs!))
        let new = try Self.data(events)
        // 消した位置は戻せないため、結果が変わらないことを確かめてから置き換える
        guard let check = Self.read(new), check.isRouteDeleted, check.segments.isEmpty, check.header == run.header, check.distanceM == run.distanceM, check.movingMs == run.movingMs,
              check.endMs == run.endMs, check.splits == run.splits, check.score == run.score else { throw DeletionError.unreadable }
        // 先に印を付け、途中で落ちてもサーバーへの削除を忘れない
        try Data().write(to: mark(id, "route-deletion"))
        try new.write(to: url(for: id), options: .atomic)
    }

    /// サーバーの GPS ログをまだ消せていない
    public func isRouteDeletionPending(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: mark(id, "route-deletion").path) }
    public func pendingRouteDeletions(for user: UUID) -> [UUID] { ids(with: "route-deletion").filter { owner(of: $0) == user } }
    public func confirmRouteDeletion(_ id: UUID) throws { try removeFiles(of: id, kinds: ["route-deletion"]) }

    private func ids(with kind: String) -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == kind }.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }

    private func removeFiles(of id: UUID, kinds: [String]) throws {
        for kind in kinds {
            do { try FileManager.default.removeItem(at: mark(id, kind)) } catch CocoaError.fileNoSuchFile {}
        }
    }

    // MARK: サーバーからの復元

    /// 端末にあるか、端末で消した記録。サーバーから戻さない
    public func isKnown(_ id: UUID) -> Bool { isDeleted(id) || FileManager.default.fileExists(atPath: url(for: id).path) }

    /// サーバーから取得した記録を、送信済みの記録として保存する。端末にある記録や、端末で消した記録は変えない。
    public func restore(_ events: [Event], owner user: UUID, as copy: ServerCopy) throws {
        let data = try Self.data(events)
        guard let run = Self.read(data), run.isFinished else { throw ImportError.invalidFile }
        let id = run.header.id
        guard !isKnown(id) else { return }
        // 途中で落ちても、持ち主のない記録や未送信の記録に見えないよう、本体は最後に書く
        try Data(user.uuidString.utf8).write(to: mark(id, "owner"), options: .atomic)
        try markSynced(id, as: copy)
        try data.write(to: url(for: id), options: .atomic)
    }

    private func restorationMark(_ user: UUID) -> URL { directory.appending(path: "restored-\(user.uuidString)") }

    /// サーバーの記録をすべて確かめ終えたことがあり、その後に戻しかけの記録もない
    public func isRestorationComplete(for user: UUID) -> Bool { FileManager.default.fileExists(atPath: restorationMark(user).path) }

    public func setRestorationComplete(_ isComplete: Bool, for user: UUID) throws {
        if isComplete { return try Data().write(to: restorationMark(user)) }
        do { try FileManager.default.removeItem(at: restorationMark(user)) } catch CocoaError.fileNoSuchFile {}
    }

    // MARK: 持ち主

    /// 最後にログインしたアカウント。ログアウトしても残る
    public var lastUser: UUID? { Self.readID(directory.appending(path: "last-user")) }

    /// 記録の持ち主。ログインせずに走った記録では、次のログインまで nil
    public func owner(of id: UUID) -> UUID? { Self.readID(mark(id, "owner")) }

    /// 持ち主のない記録を、ログイン中のアカウントのものにする。一度決まった持ち主は変えない。
    public func claimRuns(for user: UUID) throws {
        for run in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where run.pathExtension == "jsonl" {
            let file = run.deletingPathExtension().appendingPathExtension("owner")
            // 読めないファイルは「持ち主なし」とみなさず、そのままにする
            if !FileManager.default.fileExists(atPath: file.path) { try Data(user.uuidString.utf8).write(to: file, options: .atomic) }
        }
        try Data(user.uuidString.utf8).write(to: directory.appending(path: "last-user"), options: .atomic)
    }

    /// サーバーのアカウントを消した後に、そのアカウントとのつながりを端末から消す。
    /// 記録を残すなら、ログインする前に走った記録と同じ「持ち主なし」に戻す。残さないなら、走り終えた記録を消す。
    /// 消した記録は onDelete に渡す。1 件の失敗でほかを止めず、最後にエラーを投げる。
    public func forget(_ user: UUID, deletingRuns: Bool, onDelete: (UUID) -> Void = { _ in }) throws {
        var failure: (any Error)?
        for id in Set(ids(with: "jsonl") + ids(with: "owner")) {
            let hasOwner = FileManager.default.fileExists(atPath: mark(id, "owner").path)
            guard hasOwner ? owner(of: id) == user : !isDeleted(id) else { continue }
            do {
                // 走っている途中の記録は消さない
                if deletingRuns, !isDeleted(id), load(id)?.isFinished != false {
                    try delete(id)
                    onDelete(id)
                }
                try removeFiles(of: id, kinds: ["synced", "rejected", "route-deletion", "owner"])
            } catch { failure = error }
        }
        do { try setRestorationComplete(false, for: user) } catch { failure = error }
        if lastUser == user {
            do { try FileManager.default.removeItem(at: directory.appending(path: "last-user")) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    /// 履歴に出す記録。新しい順。別のアカウントの記録は、端末には残るが見せない。
    public func visible() -> [RunSummary] {
        let user = lastUser
        return summaries().filter { run in
            !FileManager.default.fileExists(atPath: mark(run.header.id, "owner").path) || owner(of: run.header.id) == user
        }
        .sorted { $0.header.startedAt > $1.header.startedAt }
    }

    /// 走り終えた記録の控え。変わった記録だけを読み直す
    private func summaries() -> [RunSummary] {
        let file = directory.appending(path: "summaries.json"), keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let old = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(SummaryCache.self, from: $0) }
        let known = old?.version == SummaryCache.currentVersion ? old!.entries : [:]
        var new = SummaryCache(), changed = false
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? [] where url.pathExtension == "jsonl" {
            // 内容より先に調べる。読んでいる間に変わったら、次に読み直す
            guard let values = try? url.resourceValues(forKeys: keys), let size = values.fileSize, let modifiedAt = values.contentModificationDate else { continue }
            let name = url.lastPathComponent
            if let entry = known[name], entry.size == size, entry.modifiedAt == modifiedAt {
                new.entries[name] = entry
            } else if let run = autoreleasepool(invoking: { Self.read(url) }), run.isFinished {
                new.entries[name] = .init(size: size, modifiedAt: modifiedAt, summary: RunSummary(run))
                changed = true
            }
        }
        // 控えられなくても、次に計算し直すだけで済む。消した記録の控えは残さない
        if changed || new.entries.count != known.count { try? JSONEncoder().encode(new).write(to: file, options: .atomic) }
        return new.entries.values.map(\.summary).filter { !isDeleted($0.header.id) }
    }

    private static func readID(_ url: URL) -> UUID? {
        (try? String(contentsOf: url, encoding: .utf8)).flatMap(UUID.init)
    }

    private static func read(_ url: URL) -> RunState? {
        (try? Data(contentsOf: url)).flatMap(read)
    }

    /// 最後の行が終了のイベントか
    private static func endsWithEnd(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd() else { return false }
        defer { try? handle.close() }
        try? handle.seek(toOffset: size - min(size, 256))
        guard let line = (try? handle.readToEnd())?.split(separator: UInt8(ascii: "\n")).last,
              case .end = try? JSONDecoder().decode(Event.self, from: line) else { return false }
        return true
    }

    private static func read(_ data: Data) -> RunState? { RunState(events: events(data)) }

    private static func data(_ events: [Event]) throws -> Data {
        let encoder = JSONEncoder()
        return try events.reduce(into: Data()) { $0 += try encoder.encode($1) + [UInt8(ascii: "\n")] }
    }

    private static func events(_ data: Data) -> some Sequence<Event> {
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).lazy.compactMap { try? decoder.decode(Event.self, from: $0) }
    }
}
