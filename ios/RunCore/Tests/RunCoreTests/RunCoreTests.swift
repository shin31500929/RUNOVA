import Foundation
import Testing
@testable import RunCore

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let goal = Goal(target: .distance(meters: 1500), paceS: 360)
private func header(_ goal: Goal = goal) -> RunHeader { RunHeader(device: .watch, startedAt: start, timeZone: "Asia/Tokyo", goal: goal) }
/// 出発点から東へ meters 進んだ位置
private func fix(_ second: Double, _ meters: Double, acc: Double = 5) -> Event {
    let lon = 139.7 + meters / (6_371_008.8 * cos(35.0 * .pi / 180)) * 180 / .pi
    return .fix(Fix(ms: Int(second * 1000), lat: 35, lon: lon, alt: 10, acc: acc))
}
private func state(_ events: [Event], goal: Goal = goal) -> RunState { RunState(events: [.start(header(goal))] + events)! }
private func temporaryStore() throws -> RunStore {
    try RunStore(directory: FileManager.default.temporaryDirectory.appending(path: "runcore-\(UUID())"))
}

@Test func distanceSplitsAndScore() throws {
    // 6:00、6:18、6:36 で 500m ずつ走る。要件定義書の計算例
    var events: [Event] = [], t = 0.0, m = 0.0
    events.append(fix(0, 0))
    for seconds in [180, 189, 198] {
        for _ in 0..<seconds { t += 1; m += 500 / Double(seconds); events.append(fix(t, m)) }
    }
    events.append(fix(t + 3, m + 1500 / 198)) // 同じ速さで少し進み、1500m を確定させる
    events.append(.end(ms: Int(t + 3) * 1000))
    let run = state(events)
    #expect(abs(run.distanceM - 1500) < 8)
    #expect(run.splits.count == 3)
    #expect(zip(run.splits, [360.0, 378, 396]).allSatisfy { abs($0.paceS - $1) < 3 })
    #expect(run.goalReached)
    let score = try #require(run.score)
    #expect(score.total == 86)
}

@Test func scoreMatchesSpecification() throws {
    let splits = [360.0, 378, 396].enumerated().map { Split(number: $0 + 1, distanceM: 500, movingMs: $1 * 500, isValid: true) }
    let score = try #require(Score(splits: splits, distanceM: 1500, goal: goal, movingMs: 567_000))
    #expect(score.pace == 57.65 && score.stability == 18.52 && score.goal == 10 && score.total == 86)
    #expect(Score(splits: splits, distanceM: 999, goal: goal, movingMs: 567_000) == nil)
    let one = try #require(Score(splits: [splits[0]], distanceM: 1500, goal: goal, movingMs: 540_000))
    #expect(one.stability == nil && one.total == 100)
}

@Test func pauseExcludesTimeAndMovement() {
    var events = (0...100).map { fix(Double($0), Double($0) * 3) }
    events.append(.pause(ms: 100_000))
    events += (101...200).map { fix(Double($0), Double($0) * 3) } // 停止中の移動
    events.append(.resume(ms: 200_000))
    events.append(fix(150, 450)) // 停止中の位置が遅れて届いた
    events += (200...300).map { fix(Double($0), 600 + Double($0 - 200) * 3) }
    events.append(.end(ms: 300_000))
    let run = state(events)
    #expect(run.movingMs == 200_000)
    #expect(abs(run.distanceM - 600) < 10)
    #expect(run.segments.count == 2)
    #expect(run.averagePaceS.map { abs($0 - 333) < 6 } == true)
}

@Test func endingWhilePausedDoesNotCountThePause() {
    let run = state([fix(0, 0), fix(10, 30), .pause(ms: 10_000), .end(ms: 60_000)])
    #expect(run.movingMs == 10_000 && run.isFinished)
}

@Test func noiseIsNotCounted() {
    // 立ち止まって 2m ほど揺れても 0m。遠くへ飛んだ点と精度の悪い点も使わない
    let still = state((0...300).map { fix(Double($0), $0 % 2 == 0 ? 0 : 2) })
    #expect(still.distanceM == 0)
    var events = (0...100).map { fix(Double($0), Double($0) * 3) }
    events.insert(fix(50.5, 5000), at: 51)
    events.insert(fix(70.5, 400, acc: 80), at: 72)
    let run = state(events)
    #expect(abs(run.distanceM - 300) < 6)
    #expect(run.weakFixCount == 1 && run.segments.count == 1)
}

@Test func gapStartsNewSegmentAndInvalidatesSplit() {
    var events = (0...200).map { fix(Double($0), Double($0) * 3) }
    events += (240...600).map { fix(Double($0), Double($0) * 3) }
    events.append(.end(ms: 600_000))
    let run = state(events)
    #expect(abs(run.distanceM - 1800) < 6)
    #expect(run.segments.count == 2 && run.longestGapMs == 40_000)
    #expect(run.splits.map(\.isValid) == [true, false, true, true])
}

@Test func gpsWarnings() {
    var run = state([fix(0, 0), fix(1, 3, acc: 40)])
    #expect(run.gpsStatus(at: 10_999) == .good && run.gpsStatus(at: 11_000) == .weak)
    #expect(run.gpsStatus(at: 61_000) == .lost)
    run.apply(fix(62, 180))
    #expect(run.gpsStatus(at: 62_000) == .good)
    run.apply(.pause(ms: 63_000))
    #expect(run.gpsStatus(at: 500_000) == .good)
    run.apply(.resume(ms: 500_000))
    #expect(run.gpsStatus(at: 501_000) == .good && run.gpsStatus(at: 560_000) == .lost)
    #expect(state([]).gpsStatus(at: 60_000) == .lost)
}

@Test func currentPaceFollowsRecentSpeed() {
    var events = (0...100).map { fix(Double($0), Double($0) * 2) }
    events += (101...160).map { fix(Double($0), 200 + Double($0 - 100) * 4) }
    let run = state(events)
    #expect(run.currentPaceS(at: 160_000).map { abs($0 - 250) < 5 } == true)
    #expect(run.currentPaceS(at: 200_000) == nil)
}

@Test func journalSurvivesInterruption() throws {
    let store = try temporaryStore(), header = header()
    var journal: Journal? = try store.create(header)
    // 1 秒ごとに記録し、保存されていない分を残したまま落ちる
    for second in 0...97 {
        try journal?.append(fix(Double(second), Double(second) * 3))
        try journal?.flushIfNeeded(now: start.addingTimeInterval(Double(second)))
    }
    journal = nil
    let interrupted = try #require(store.load(header.id))
    #expect(!interrupted.isFinished && 97_000 - interrupted.lastMs <= 5000)

    // 書きかけの行があっても、続きを正しく追記できる
    let file = try FileHandle(forWritingTo: store.url(for: header.id))
    try file.seekToEnd()
    try file.write(contentsOf: Data(#"{"fix":{"_0":{"ms":98"#.utf8))
    try file.close()
    let resumed = try store.reopen(header.id)
    try resumed.append(.recovered(ms: 110_000))
    try resumed.append(fix(110, 330))
    try resumed.append(.end(ms: 111_000))
    try resumed.flush()
    let run = try #require(store.load(header.id))
    #expect(run.isFinished && run.recoveries == 1 && abs(run.distanceM - 330) < 6)
}

@Test func importIsIdempotent() throws {
    let watch = try temporaryStore(), phone = try temporaryStore(), header = header()
    let journal = try watch.create(header)
    try journal.append(.heartRate(ms: 1000, bpm: 140))
    try journal.flush()
    #expect(throws: RunStore.ImportError.self) { try phone.importFile(watch.url(for: header.id)) } // 走行中
    try journal.append(.end(ms: 2000))
    try journal.flush()
    for _ in 0..<3 { #expect(try phone.importFile(watch.url(for: header.id)) == header.id) }
    #expect(phone.all().count == 1 && phone.all()[0].heartRates.count == 1)
    #expect(!watch.isSynced(header.id))
    try watch.markSynced(header.id)
    #expect(watch.isSynced(header.id) && watch.all().count == 1)
}

@Test func twoHourRunIsSmallAndFast() throws {
    let store = try temporaryStore(), header = header()
    let journal = try store.create(header)
    for second in 0...7200 {
        try journal.append(fix(Double(second), Double(second) * 3))
        if second % 5 == 0 { try journal.append(.heartRate(ms: second * 1000, bpm: 150)) }
    }
    try journal.append(.end(ms: 7_200_000))
    try journal.flush()
    let size = try Data(contentsOf: store.url(for: header.id)).count
    let clock = ContinuousClock(), elapsed = try clock.measure { _ = try #require(store.load(header.id)) }
    print("2時間分: \(size / 1024)KB、読み込み \(elapsed)")
    #expect(size < 2_000_000)
}

// MARK: 一覧

@Test func summariesAreReusedUntilTheRunChanges() throws {
    let store = try temporaryStore(), id = try savedRun(in: store), other = try savedRun(in: store)
    let file = store.url(for: id), cache = file.deletingLastPathComponent().appending(path: "summaries.json")
    func summary() -> RunSummary? { store.visible().first { $0.header.id == id } }
    let expected = RunSummary(try #require(store.load(id)))
    #expect(expected.score != nil && expected.hasHeartRate && !expected.isRouteDeleted)
    #expect(summary() == expected && summary() == expected && store.visible().count == 2)

    // 大きさも更新日時も同じなら、中身を読まない
    let original = try Data(contentsOf: file), modifiedAt = start // 書き戻しても端数がずれない日時
    func write(_ data: Data, at date: Date) throws {
        try data.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
    try write(original, at: modifiedAt)
    #expect(summary() == expected)
    try write(Data(count: original.count), at: modifiedAt)
    #expect(summary() == expected)
    // 更新日時が変われば読み直す
    try write(Data(count: original.count), at: modifiedAt.addingTimeInterval(1))
    #expect(summary() == nil)
    try write(original, at: modifiedAt.addingTimeInterval(2))
    #expect(summary() == expected)

    // 控えが壊れていても、古い版でも、作り直す
    try Data("壊れた控え".utf8).write(to: cache)
    #expect(summary() == expected)
    let text = try String(contentsOf: cache, encoding: .utf8)
    let outdated = text.replacing("\"version\":\(SummaryCache.currentVersion)", with: "\"version\":0").replacing("\"hasHeartRate\":true", with: "\"hasHeartRate\":false")
    #expect(outdated != text)
    try Data(outdated.utf8).write(to: cache)
    #expect(summary() == expected)

    // 一覧に描くルートは間引く。GPS ログを消したら、控えにも残さない
    #expect(expected.route.first.map { (2...121).contains($0.count) } == true)
    try store.deleteRoute(id)
    #expect(summary()?.route == [])
    #expect(summary()?.isRouteDeleted == true && summary()?.distanceM == expected.distanceM && summary()?.score == expected.score)
    // 消した記録は、控えにも残さない
    try store.delete(id)
    #expect(store.visible().map(\.header.id) == [other])
    #expect(try !String(contentsOf: cache, encoding: .utf8).contains(id.uuidString))
}

@Test func unfinishedAndUnsyncedRunsAreFound() throws {
    let store = try temporaryStore(), finished = try savedRun(in: store), sent = try savedRun(in: store)
    try store.markSynced(sent)
    #expect(store.unfinished() == nil && store.unsynced() == [finished])

    let header = header(), journal = try store.create(header)
    try journal.append(fix(1, 1))
    try journal.flush()
    let file = try FileHandle(forWritingTo: store.url(for: header.id))
    try file.seekToEnd()
    try file.write(contentsOf: Data(#"{"end":{"ms":2"#.utf8)) // 終了を書いている途中で落ちた
    try file.close()
    #expect(store.unfinished()?.header.id == header.id && store.unsynced() == [finished])
    #expect(store.visible().count == 2)

    let resumed = try store.reopen(header.id)
    try resumed.append(.end(ms: 2000))
    try resumed.flush()
    #expect(store.unfinished() == nil && Set(store.unsynced()) == [finished, header.id] && store.visible().count == 3)
}

@Test func distanceSpansSkipPauses() throws {
    let store = try temporaryStore(), run = try #require(store.load(try savedRun(in: store)))
    let spans = run.distanceSpans
    #expect(abs(spans.map(\.meters).reduce(0, +) - run.distanceM) < 0.01)
    #expect(abs(spans.map { $0.toMs - $0.fromMs }.reduce(0, +) - run.movingMs) <= spans.count)
    #expect(spans.first?.fromMs == 0 && spans.last?.toMs == run.endMs)
    #expect(zip(spans, spans.dropFirst()).allSatisfy { $0.toMs <= $1.fromMs })
    #expect(spans.allSatisfy { $0.toMs <= 301_000 || $0.fromMs >= 330_000 }) // 停止していた時間を含まない
    // 停止したまま終えた記録と、動かなかった記録
    #expect(state([fix(0, 0), fix(10, 30), .pause(ms: 10_000), .end(ms: 60_000)]).distanceSpans.map(\.toMs) == [10_000])
    #expect(state([.end(ms: 5_000)]).distanceSpans.isEmpty)
}

@Test func onlyMarkedRunsAreSavedToHealth() throws {
    let store = try temporaryStore(), saved = try savedRun(in: store), deleted = try savedRun(in: store)
    _ = try savedRun(in: store) // 印のない記録
    #expect(store.pendingHealth().isEmpty)
    for id in [saved, deleted] { try store.markHealthPending(id) }
    try store.delete(deleted)
    #expect(store.pendingHealth() == [saved])
    for _ in 0..<2 { try store.confirmHealth(saved) }
    #expect(store.pendingHealth().isEmpty && store.load(saved) != nil)
}

// MARK: 削除

/// 位置の欠け、停止、心拍数を含む 2km ほどの記録
private func savedRun(in store: RunStore) throws -> UUID {
    let header = header()
    let journal = try store.create(header)
    var events = (0...300).map { fix(Double($0) + 0.123, Double($0) * 3.1) }
    events += [.heartRate(ms: 200_000, bpm: 150), .cadence(ms: 200_000, spm: 172.5), .pause(ms: 301_000), .resume(ms: 330_000)]
    events += (340...400).map { fix(Double($0), 960 + Double($0 - 340) * 2.9) }
    events += (450...700).map { fix(Double($0), 1300 + Double($0 - 450) * 2.7) }
    events += [.battery(ms: 700_100, level: 0.8), .end(ms: 699_000)] // 最後の位置より前に終了が記録された
    for event in events { try journal.append(event) }
    try journal.flush()
    return header.id
}

@Test func deletingRouteKeepsResults() throws {
    let store = try temporaryStore(), id = try savedRun(in: store), before = try #require(store.load(id))
    #expect(before.score != nil && before.segments.count > 2 && before.splits.contains { !$0.isValid })
    for _ in 0..<2 { try store.deleteRoute(id) }
    let after = try #require(store.load(id))
    #expect(after.isRouteDeleted && after.segments.isEmpty && after.isFinished)
    #expect(after.distanceM == before.distanceM && after.movingMs == before.movingMs && after.endedAt == before.endedAt)
    #expect(after.splits == before.splits && after.score == before.score && after.goalReached == before.goalReached)
    #expect(after.heartRates.map(\.bpm) == [150] && after.cadences.count == 1 && after.batteries.count == 1 && after.pauses.count == 1)
    // ファイルにも座標が残っていないこと
    let text = try String(contentsOf: store.url(for: id), encoding: .utf8)
    #expect(!text.contains("lat") && !text.contains("139.7"))
    #expect(store.isRouteDeletionPending(id))
}

@Test func unfinishedRunKeepsItsRoute() throws {
    let store = try temporaryStore(), header = header(), journal = try store.create(header)
    try journal.append(fix(1, 1))
    try journal.flush()
    #expect(throws: RunStore.DeletionError.self) { try store.deleteRoute(header.id) }
    #expect(store.load(header.id)?.segments.count == 1 && !store.isRouteDeletionPending(header.id))
}

@Test func deletedRunDoesNotComeBack() throws {
    let store = try temporaryStore(), id = try savedRun(in: store), other = try savedRun(in: store)
    let copy = FileManager.default.temporaryDirectory.appending(path: "copy-\(UUID()).jsonl")
    try FileManager.default.copyItem(at: store.url(for: id), to: copy)
    for _ in 0..<2 { try store.delete(id) }
    #expect(store.all().map(\.header.id) == [other] && store.load(id) == nil)
    #expect(try store.importFile(copy) == id) // Watch からもう一度届いた
    #expect(store.load(id) == nil && store.visible().count == 1)

    // 位置だけを消した記録にも、位置は戻らない
    try FileManager.default.copyItem(at: store.url(for: other), to: copy.appendingPathExtension("2"))
    try store.deleteRoute(other)
    try store.importFile(copy.appendingPathExtension("2"))
    #expect(store.load(other)?.segments.isEmpty == true)
}

@Test func forgettingAnAccountReleasesOrDeletesRuns() throws {
    let user = UUID(), other = UUID()
    for deletes in [false, true] {
        let store = try temporaryStore(), foreign = try savedRun(in: store)
        try store.claimRuns(for: other)
        let kept = try savedRun(in: store), gone = try savedRun(in: store)
        try store.claimRuns(for: user)
        try store.markSynced(kept)
        try store.deleteRoute(kept)
        try store.delete(gone)
        let unowned = try savedRun(in: store), unfinished = header()
        try store.create(unfinished).flush()

        var deleted: [UUID] = []
        try store.forget(user, deletingRuns: deletes) { deleted.append($0) }
        #expect(Set(deleted) == (deletes ? [kept, unowned] : []))
        #expect(Set(store.visible().map(\.header.id)) == (deletes ? [] : [kept, unowned]))
        #expect(store.load(unfinished.id) != nil && store.lastUser == nil)
        #expect(store.load(foreign) != nil && store.owner(of: foreign) == other) // 別の人の記録には触れない
        for id in [kept, gone, unowned] {
            #expect(store.owner(of: id) == nil && !store.isSynced(id) && !store.isRouteDeletionPending(id))
        }
        #expect(store.pendingDeletions(for: user).isEmpty && store.isDeleted(gone))
    }
}

@Test func watchContextSurvivesTheTransfer() throws {
    for pace in [340, nil] {
        let sent = WatchContext(defaultPaceS: pace).dictionary
        #expect(PropertyListSerialization.propertyList(sent, isValidFor: .binary)) // applicationContext で送れる型だけ
        #expect(WatchContext(sent) == WatchContext(defaultPaceS: pace))
    }
    #expect(WatchContext([:]) == nil)
}

@Test func restoredRunKeepsTheServerResult() throws {
    let store = try temporaryStore(), header = header(), user = UUID(), id = header.id
    // 位置から計算し直すと違う値になる結果。時間は一時停止を除いたもの
    let splits = [1, 2].map { Split(number: $0, distanceM: 600, movingMs: 216_000, isValid: true) }
    let segments = [0, 1].map { n in [0, 1].map { Fix(ms: n * 300_000 + $0 * 1000, lat: 35, lon: 139.7, alt: 0, acc: 5) } }
    let events: [Event] = [.start(header), .restored(RestoredResult(distanceM: 1200, movingMs: 432_000, splits: splits, segments: segments)),
                           .heartRate(ms: 1000, bpm: 150), .cadence(ms: 1000, spm: 170), .end(ms: 500_000)]
    let copy = ServerCopy(revision: 3, heartRateConsent: start)
    #expect(throws: RunStore.ImportError.self) { try store.restore(events.dropLast(), owner: user, as: copy) }
    #expect(!store.isKnown(id))
    try store.restore(events, owner: user, as: copy)
    let run = try #require(store.load(id))
    #expect(run.isRestored && run.distanceM == 1200 && run.movingMs == 432_000 && run.splits == splits && run.segments == segments)
    #expect(run.score?.total == 98 && run.endedAt == start.addingTimeInterval(500) && !run.goalReached)
    #expect(store.owner(of: id) == user && store.serverCopy(of: id) == copy && store.unsynced().isEmpty && store.unfinished() == nil)

    // 戻した記録でも、位置だけを消せる
    try store.deleteRoute(id)
    let after = try #require(store.load(id))
    #expect(after.isRouteDeleted && after.segments.isEmpty && after.movingMs == run.movingMs && after.splits == splits && after.score == run.score)
    #expect(try !String(contentsOf: store.url(for: id), encoding: .utf8).contains("139.7"))

    // 端末にある記録と、端末で消した記録には書かない
    try store.restore(events, owner: user, as: copy)
    #expect(store.load(id)?.segments.isEmpty == true)
    try store.delete(id)
    try store.restore(events, owner: user, as: copy)
    #expect(store.load(id) == nil)
}

@Test func publicRouteHidesBothEnds() {
    // 出発地を少しずつ変えても、実際の出発地と到着地から 200m 以内は決して見せない
    for i in 0..<50 {
        let home = Coordinate(lat: 35.68 + Double(i) * 0.000137, lon: 139.75 + Double(i) * 0.000211)
        func fix(_ ms: Int, _ meters: Double, _ lon: Double) -> Event {
            .fix(Fix(ms: ms, lat: home.lat + meters / 111_195, lon: home.lon + lon, alt: 10, acc: 5))
        }
        // 北へ 2km 走り、止まっている間に 200m 離れた道へ移って、家の近くへ戻る
        var events = (0..<1000).map { fix($0 * 1000, Double($0) * 2, 0) }
        events += [.pause(ms: 1_000_000), .resume(ms: 1_100_000)]
        events += (0..<1000).map { fix(1_100_000 + $0 * 1000, 2000 - Double($0) * 2, 0.0022) }
        events.append(.end(ms: 2_100_000))
        let run = state(events), route = run.publicRoute
        let ends = [home, Coordinate(lat: home.lat + 2 / 111_195, lon: home.lon + 0.0022)]
        #expect(run.segments.count == 2 && route.count == 2)
        #expect((100...310).contains(route.joined().count))
        #expect(route.joined().allSatisfy { point in ends.allSatisfy { $0.distance(to: point) >= 199 } })
    }
}

@Test func publicRouteOfShortOrEmptyRunIsEmpty() {
    #expect(state((0...60).map { fix(Double($0), Double($0) * 3) } + [.end(ms: 60_000)]).publicRoute.isEmpty)
    #expect(state([.end(ms: 1000)]).publicRoute.isEmpty)
}
