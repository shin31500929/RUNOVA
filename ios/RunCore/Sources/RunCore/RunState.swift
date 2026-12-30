import Foundation

public struct Split: Codable, Hashable, Sendable {
    public var number: Int
    public var distanceM: Double
    public var movingMs: Double
    /// GPS が長く欠けた区間は false。スコアには使わない
    public var isValid: Bool

    public init(number: Int, distanceM: Double, movingMs: Double, isValid: Bool) {
        (self.number, self.distanceM, self.movingMs, self.isValid) = (number, distanceM, movingMs, isValid)
    }

    public var paceS: Double { movingMs / distanceM }
}

/// 停止を挟まない時間帯に進んだ距離。時刻は開始からの経過時間
public struct DistanceSpan: Hashable, Sendable {
    public let fromMs: Int
    public let toMs: Int
    public let meters: Double
}

public enum GPSStatus: Hashable, Sendable { case good, weak, lost }

/// イベントを順に適用した結果。走行中の表示にも、保存後の集計にも使う。
public struct RunState: Sendable {
    /// これより精度が悪い位置は、保存はするが距離には使わない
    public static let maxAccuracyM = 30.0
    /// これ以上欠けたら別の区間に分ける
    public static let gapMs = 30_000
    static let splitM = 500.0
    /// 立ち止まったときの揺れを距離に足さないための最小の移動量
    static let minStepM = 5.0
    static let maxSpeedMPS = 12.5

    public let header: RunHeader
    public private(set) var distanceM = 0.0
    public private(set) var segments: [[Fix]] = []
    public private(set) var heartRates: [(ms: Int, bpm: Int)] = []
    public private(set) var cadences: [(ms: Int, spm: Double)] = []
    public private(set) var systemDistanceM: Double?
    public private(set) var batteries: [(ms: Int, level: Double)] = []
    public private(set) var recoveries = 0
    public private(set) var fixCount = 0
    public private(set) var weakFixCount = 0
    public private(set) var longestGapMs = 0
    public private(set) var endMs: Int?
    public private(set) var lastMs = 0

    /// to が nil なら停止中。停止したまま終えた場合も nil のまま
    public private(set) var pauses: [(from: Int, to: Int?)] = []
    private var routeSummary: RouteSummary?
    private var restored: RestoredResult?
    private var anchor: Fix?
    private var lastUsable: Fix?
    private var lastSeenMs = 0
    private var weakSinceMs: Int?
    private var closedSplits: [Split] = []
    private var splitStartMovingMs = 0.0
    private var splitHasGap = false
    /// 直近のペースを出すための通過記録
    private var recent: [(movingMs: Double, distanceM: Double)] = []

    public init(header: RunHeader) { self.header = header }

    public init?(events: some Sequence<Event>) {
        var state: RunState?
        for event in events {
            if state == nil, case .start(let header) = event { state = RunState(header: header) } else { state?.apply(event) }
        }
        guard let state else { return nil }
        self = state
    }

    public var isPaused: Bool { pauses.last.map { $0.to == nil } ?? false }
    public var isFinished: Bool { endMs != nil }
    public var isRouteDeleted: Bool { routeSummary != nil }
    /// サーバーから戻した記録。計測の診断に使う値は残っていない
    public var isRestored: Bool { restored != nil }
    public var endedAt: Date { header.startedAt.addingTimeInterval(Double(endMs ?? lastMs) / 1000) }

    public mutating func apply(_ event: Event) {
        guard endMs == nil, event.ms >= 0 else { return }
        switch event {
        case .start: return
        case .routeDeleted(let summary):
            routeSummary = summary
            distanceM = summary.distanceM
        case .restored(let result):
            restored = result
            distanceM = result.distanceM
            segments = result.segments
        case .fix(let fix): if routeSummary == nil, restored == nil { add(fix) }
        case .heartRate(let ms, let bpm):
            if (20...250).contains(bpm), ms >= heartRates.last?.ms ?? 0 { heartRates.append((ms, bpm)) }
        case .cadence(let ms, let spm):
            if (0...1000).contains(spm), ms >= cadences.last?.ms ?? 0 { cadences.append((ms, spm)) }
        case .systemDistance(_, let meters): systemDistanceM = meters
        case .battery(let ms, let level): batteries.append((ms, level))
        case .pause(let ms):
            if !isPaused { pauses.append((max(ms, pauses.last?.to ?? 0), nil)) }
        case .resume(let ms):
            guard isPaused, let from = pauses.last?.from else { return }
            pauses[pauses.count - 1].to = max(ms, from)
            // 停止中に位置が届かなくても、再開直後に喪失とみなさない
            lastSeenMs = max(lastSeenMs, ms)
            weakSinceMs = nil
        case .recovered: recoveries += 1
        case .end(let ms): endMs = max(ms, lastMs)
        }
        lastMs = max(lastMs, event.ms)
    }

    /// 一時停止を除いた時間
    public func movingMs(at ms: Int) -> Int {
        let end = min(ms, endMs ?? ms)
        return pauses.reduce(end) { $0 - max(0, min($1.to ?? end, end) - $1.from) }
    }

    public var movingMs: Int { restored?.movingMs ?? movingMs(at: endMs ?? lastMs) }
    public var averagePaceS: Double? { distanceM > 0 ? Double(movingMs) / distanceM : nil }
    public var goalReached: Bool { header.goal.progress(distanceM: distanceM, movingMs: movingMs) >= 1 }

    /// 直近 30 秒ほどのペース
    public func currentPaceS(at ms: Int) -> Double? {
        let now = Double(movingMs(at: ms))
        guard let last = recent.last, now - last.movingMs < 15_000,
              let first = recent.first(where: { now - $0.movingMs <= 30_000 }),
              last.distanceM - first.distanceM >= 10 else { return nil }
        return (last.movingMs - first.movingMs) / (last.distanceM - first.distanceM)
    }

    public func gpsStatus(at ms: Int) -> GPSStatus {
        if isPaused || isFinished { return .good }
        if ms - lastSeenMs >= 60_000 { return .lost }
        if let weakSinceMs, ms - weakSinceMs >= 10_000 { return .weak }
        return .good
    }

    /// 500m ごとの区間。最後の 100m 未満は直前の区間に含める。
    public var splits: [Split] {
        if let splits = routeSummary?.splits ?? restored?.splits { return splits }
        let rest = distanceM - Double(closedSplits.count) * Self.splitM
        let restMs = Double(movingMs) - splitStartMovingMs
        var all = closedSplits
        if rest < 100, var last = all.popLast() {
            last.distanceM += rest
            last.movingMs += restMs
            last.isValid = last.isValid && !splitHasGap
            all.append(last)
        } else if rest > 0, restMs > 0 {
            all.append(Split(number: all.count + 1, distanceM: rest, movingMs: restMs, isValid: !splitHasGap))
        }
        return all
    }

    /// 距離を、走っていた時間帯ごとに分けたもの。区間の中では同じ速さだったとみなす
    public var distanceSpans: [DistanceSpan] {
        var active: [(from: Int, to: Int)] = [], from = 0
        let end = endMs ?? lastMs
        for pause in pauses {
            if pause.from > from { active.append((from, pause.from)) }
            from = pause.to ?? end
        }
        if end > from { active.append((from, end)) }

        var spans: [DistanceSpan] = [], splitStart = 0.0
        for split in splits where split.movingMs > 0 {
            let splitEnd = splitStart + split.movingMs
            var activeStart = 0.0 // 停止を除いた時間での位置
            for (from, to) in active {
                let low = max(splitStart, activeStart), high = min(splitEnd, activeStart + Double(to - from))
                if high > low {
                    spans.append(DistanceSpan(fromMs: from + Int((low - activeStart).rounded()), toMs: from + Int((high - activeStart).rounded()),
                                              meters: split.distanceM * (high - low) / split.movingMs))
                }
                activeStart += Double(to - from)
            }
            splitStart = splitEnd
        }
        return spans
    }

    private func wasPaused(at ms: Int) -> Bool { pauses.contains { ms >= $0.from && ms < $0.to ?? .max } }
    private func pausedBetween(_ a: Int, _ b: Int) -> Bool { pauses.contains { $0.from < b && $0.to ?? .max > a } }

    private mutating func add(_ fix: Fix) {
        guard !wasPaused(at: fix.ms) else { return }
        fixCount += 1
        lastSeenMs = max(lastSeenMs, fix.ms)
        guard fix.acc >= 0, fix.acc <= Self.maxAccuracyM else {
            weakFixCount += 1
            weakSinceMs = weakSinceMs ?? fix.ms
            return
        }
        weakSinceMs = nil
        guard let last = lastUsable, let from = anchor else {
            longestGapMs = max(longestGapMs, fix.ms)
            return begin(at: fix)
        }
        guard fix.ms > last.ms else { return }
        // 停止中の移動は距離に含めない
        if pausedBetween(last.ms, fix.ms) { return begin(at: fix) }

        let step = from.distance(to: fix)
        // 一瞬だけ遠くへ飛んだ位置を除く。時間がたてば許容範囲が広がるので、止まり続けることはない
        guard step <= Self.maxSpeedMPS * Double(fix.ms - from.ms) / 1000 + fix.acc else { return }
        let gap = fix.ms - last.ms
        longestGapMs = max(longestGapMs, gap)
        if gap >= Self.gapMs {
            segments.append([fix]) // 欠けた間は直線で結んだ距離を足す
        } else {
            segments[segments.count - 1].append(fix)
        }
        lastUsable = fix
        if step >= Self.minStepM || gap >= Self.gapMs {
            advance(by: step, from: from, to: fix, hasGap: gap >= Self.gapMs)
            anchor = fix
        }
    }

    private mutating func begin(at fix: Fix) {
        segments.append([fix])
        anchor = fix
        lastUsable = fix
        recent = [(Double(movingMs(at: fix.ms)), distanceM)]
    }

    private mutating func advance(by step: Double, from: Fix, to: Fix, hasGap: Bool) {
        let startM = distanceM, startMs = Double(movingMs(at: from.ms)), stepMs = Double(movingMs(at: to.ms)) - startMs
        distanceM += step
        splitHasGap = splitHasGap || hasGap
        while distanceM >= Double(closedSplits.count + 1) * Self.splitM {
            let boundary = Double(closedSplits.count + 1) * Self.splitM
            let crossedMs = startMs + stepMs * (boundary - startM) / step
            closedSplits.append(Split(number: closedSplits.count + 1, distanceM: Self.splitM,
                                      movingMs: crossedMs - splitStartMovingMs, isValid: !splitHasGap))
            splitStartMovingMs = crossedMs
            splitHasGap = hasGap
        }
        recent.append((startMs + stepMs, distanceM))
        if recent.count > 60 { recent.removeFirst(recent.count - 60) }
    }
}
