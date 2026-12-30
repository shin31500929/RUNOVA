import Foundation

public enum Device: String, Codable, Sendable { case iphone, watch }

public struct Goal: Codable, Hashable, Sendable {
    public enum Target: Codable, Hashable, Sendable {
        case distance(meters: Double)
        case duration(seconds: Int)
    }
    public var target: Target
    /// 秒/km
    public var paceS: Int

    public init(target: Target, paceS: Int) {
        self.target = target
        self.paceS = paceS
    }

    /// 走る距離。時間の目標では、目標ペースで進む距離
    public var distanceM: Double {
        switch target {
        case .distance(let meters): meters
        case .duration(let seconds): Double(seconds) / Double(paceS) * 1000
        }
    }

    /// 目標に対する割合。1 以上なら達成。
    public func progress(distanceM: Double, movingMs: Int) -> Double {
        switch target {
        case .distance(let meters): distanceM / meters
        case .duration(let seconds): Double(movingMs) / Double(seconds * 1000)
        }
    }
}

public struct RunHeader: Codable, Hashable, Sendable {
    public let id: UUID
    public let device: Device
    public let startedAt: Date
    public let timeZone: String
    public let goal: Goal

    public init(id: UUID = UUID(), device: Device, startedAt: Date, timeZone: String = TimeZone.current.identifier, goal: Goal) {
        self.id = id
        self.device = device
        self.startedAt = startedAt
        self.timeZone = timeZone
        self.goal = goal
    }
}

public struct Fix: Codable, Hashable, Sendable {
    /// 開始からの経過時間。一時停止中も進む（API の elapsed_ms と同じ）
    public let ms: Int
    public let lat: Double
    public let lon: Double
    public let alt: Double
    /// 水平精度（m）。負なら無効な位置
    public let acc: Double

    public init(ms: Int, lat: Double, lon: Double, alt: Double, acc: Double) {
        (self.ms, self.lat, self.lon, self.alt, self.acc) = (ms, lat, lon, alt, acc)
    }

    func distance(to other: Fix) -> Double {
        Coordinate(lat: lat, lon: lon).distance(to: Coordinate(lat: other.lat, lon: other.lon))
    }
}

/// GPS ログを消す前に確定した結果。位置は含まない
public struct RouteSummary: Codable, Hashable, Sendable {
    public let distanceM: Double
    public let splits: [Split]

    public init(distanceM: Double, splits: [Split]) { (self.distanceM, self.splits) = (distanceM, splits) }
}

/// サーバーから戻した記録の結果。一時停止の位置などはサーバーにないため、端末で計算し直さずにこの値を使う
public struct RestoredResult: Codable, Hashable, Sendable {
    public let distanceM: Double
    public let movingMs: Int
    public let splits: [Split]
    /// GPS ログを消すときに空にする
    public internal(set) var segments: [[Fix]]

    public init(distanceM: Double, movingMs: Int, splits: [Split], segments: [[Fix]]) {
        (self.distanceM, self.movingMs, self.splits, self.segments) = (distanceM, movingMs, splits, segments)
    }
}

/// 走行中に起きたこと。端末にはこの列を保存し、距離やスコアはここから計算する。一覧用の控え（RunSummary）も、ここから作り直せる。
public enum Event: Codable, Hashable, Sendable {
    case start(RunHeader)
    case fix(Fix)
    case heartRate(ms: Int, bpm: Int)
    case cadence(ms: Int, spm: Double)
    /// OS が推定した累計距離。GPS から計算した距離との比較用
    case systemDistance(ms: Int, meters: Double)
    /// 電池残量（0〜1）
    case battery(ms: Int, level: Double)
    case pause(ms: Int)
    case resume(ms: Int)
    /// 異常終了の後に記録を再開した
    case recovered(ms: Int)
    case end(ms: Int)
    /// GPS ログを消した記録で、位置の代わりに残す結果
    case routeDeleted(RouteSummary)
    /// サーバーから戻した記録で、位置の列の代わりに置く結果
    case restored(RestoredResult)

    var ms: Int {
        switch self {
        case .start, .routeDeleted, .restored: 0
        case .fix(let fix): fix.ms
        case .heartRate(let ms, _), .cadence(let ms, _), .systemDistance(let ms, _), .battery(let ms, _),
             .pause(let ms), .resume(let ms), .recovered(let ms), .end(let ms): ms
        }
    }
}
