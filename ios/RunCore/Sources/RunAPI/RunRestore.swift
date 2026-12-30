import Foundation
import RunCore

/// GET /runs/{run_id} と /series の応答のうち、端末の記録に戻すのに使う項目
struct RunDownload: Sendable {
    struct Detail: Decodable, Sendable {
        struct Goal: Decodable, Sendable {
            let type: String
            let distanceM: Double?
            let durationS: Int?
            let targetPaceS: Int
        }
        struct Split: Decodable, Sendable {
            let splitNo: Int
            let distanceM: Double
            let movingMs: Int
            let isValid: Bool
        }
        let id: UUID
        let revision: Int
        let primaryDevice: Device
        let startedAt, endedAt: Date
        let timeZone: String
        let distanceM: Double
        let movingMs: Int
        let goal: Goal
        let splits: [Split]
        let gpsDeletedAt: Date?
    }
    struct Series: Decodable, Sendable {
        struct GPSSegment: Decodable, Sendable {
            let elapsedMs: [Int]
            let lat, lon, altitudeM, accuracyM: [Double]
        }
        struct Cadence: Decodable, Sendable {
            let elapsedMs: [Int]
            let spm: [Double]
        }
        struct HeartRate: Decodable, Sendable {
            let elapsedMs: [Int]
            let bpm: [Int]
        }
        let gps: [GPSSegment]?
        let cadence: Cadence?
        let heartRate: HeartRate?
    }

    let detail: Detail
    let series: Series

    /// 端末の記録ファイルに書く内容。アプリの知らない目標や、長さのそろわない列なら nil
    var events: [Event]? {
        let target: Goal.Target
        switch (detail.goal.type, detail.goal.distanceM, detail.goal.durationS) {
        case ("distance", let meters?, _): target = .distance(meters: meters)
        case ("duration", _, let seconds?): target = .duration(seconds: seconds)
        default: return nil
        }
        let gps = detail.gpsDeletedAt == nil ? series.gps ?? [] : []
        guard gps.allSatisfy({ s in [s.lat, s.lon, s.altitudeM, s.accuracyM].allSatisfy { $0.count == s.elapsedMs.count } }),
              series.cadence.map({ $0.elapsedMs.count == $0.spm.count }) ?? true,
              series.heartRate.map({ $0.elapsedMs.count == $0.bpm.count }) ?? true else { return nil }

        let splits = detail.splits.map { Split(number: $0.splitNo, distanceM: $0.distanceM, movingMs: Double($0.movingMs), isValid: $0.isValid) }
        let segments = gps.map { s in
            s.elapsedMs.indices.map { Fix(ms: s.elapsedMs[$0], lat: s.lat[$0], lon: s.lon[$0], alt: s.altitudeM[$0], acc: s.accuracyM[$0]) }
        }
        var events = [Event.start(RunHeader(id: detail.id, device: detail.primaryDevice, startedAt: detail.startedAt, timeZone: detail.timeZone,
                                            goal: Goal(target: target, paceS: detail.goal.targetPaceS)))]
        if detail.gpsDeletedAt != nil { events.append(.routeDeleted(RouteSummary(distanceM: detail.distanceM, splits: splits))) }
        events.append(.restored(RestoredResult(distanceM: detail.distanceM, movingMs: detail.movingMs, splits: splits, segments: segments)))
        if let s = series.heartRate { events += zip(s.elapsedMs, s.bpm).map { .heartRate(ms: $0, bpm: $1) } }
        if let s = series.cadence { events += zip(s.elapsedMs, s.spm).map { .cadence(ms: $0, spm: $1) } }
        return events + [.end(ms: Int((detail.endedAt.timeIntervalSince(detail.startedAt) * 1000).rounded()))]
    }
}

/// サーバーにあって端末にない記録を、新しい順に戻す。機種変更やアプリの入れ直しの後に、履歴を元どおりにするため。
/// 端末で消した記録は戻さない。すべて戻し終えた後は、一覧の新しい方だけを確かめる。
/// onRestore には、これから戻す記録があるとわかったときに 0、その後は戻した件数を渡す。
public func restoreRuns(store: RunStore, client: APIClient, onRestore: @Sendable (Int) async -> Void = { _ in }) async -> SyncOutcome {
    guard let userID = client.userID else { return .loginRequired }
    let wasComplete = store.isRestorationComplete(for: userID)
    var cursor: String?, restored = 0, isRestoring = false, remains = false, failuresInRow = 0
    do {
        repeat {
            let page = try await client.runIDs(after: cursor, as: userID)
            let missing = page.ids.filter { !store.isKnown($0) }
            if missing.isEmpty, wasComplete, !isRestoring { return .done }
            if !missing.isEmpty, !isRestoring {
                // 途中で止まったら、次は最後のページまで確かめ直す
                try store.setRestorationComplete(false, for: userID)
                isRestoring = true
                await onRestore(0)
            }
            for id in missing {
                do {
                    let consent = await client.heartRateConsent(of: userID) ?? nil
                    let run = try await client.download(id, as: userID)
                    if Task.isCancelled { return .retryLater } // アカウントの削除を始めた
                    failuresInRow = 0
                    guard let run else { continue } // 別の端末で消した
                    guard let events = run.events else { remains = true; continue }
                    try store.restore(events, owner: userID, as: ServerCopy(revision: run.detail.revision,
                                                                            heartRateConsent: run.series.heartRate == nil ? nil : consent?.grantedAt))
                    restored += 1
                    await onRestore(restored)
                } catch APIError.loginRequired {
                    return .loginRequired
                } catch {
                    // 1 件だけの失敗でほかの記録を止めない。続けて失敗したら圏外とみなす
                    remains = true
                    failuresInRow += 1
                    if failuresInRow == 2 { return .retryLater }
                }
            }
            cursor = page.next
        } while cursor != nil
        if !remains { try store.setRestorationComplete(true, for: userID) }
    } catch APIError.loginRequired {
        return .loginRequired
    } catch {
        return .retryLater
    }
    return remains ? .retryLater : .done
}
