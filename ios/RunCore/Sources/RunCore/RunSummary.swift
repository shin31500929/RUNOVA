import Foundation

/// 履歴と集計に出す値。位置や心拍数の列を読まずに一覧を出せるよう、記録ファイルとは別に控える。
public struct RunSummary: Codable, Hashable, Sendable {
    public let header: RunHeader
    public let distanceM: Double
    public let movingMs: Int
    public let score: Int?
    public let hasHeartRate: Bool
    public let isRouteDeleted: Bool
    /// 一覧に小さく描くための、間引いたルート。途切れた所で分ける
    public let route: [[Coordinate]]

    public init(_ run: RunState) {
        header = run.header
        distanceM = run.distanceM
        movingMs = run.movingMs
        score = run.score?.total
        hasHeartRate = !run.heartRates.isEmpty
        isRouteDeleted = run.isRouteDeleted
        route = Self.thinned(run.segments)
    }

    /// 全体で 60〜120 点ほどにする。控えを小さくするため、位置は約 1m に丸める
    private static func thinned(_ segments: [[Fix]]) -> [[Coordinate]] {
        let step = max(1, segments.reduce(0) { $0 + $1.count } / 60)
        func rounded(_ degrees: Double) -> Double { (degrees * 100_000).rounded() / 100_000 }
        return segments.filter { $0.count > 1 }.map { fixes in
            fixes.enumerated().filter { $0.offset % step == 0 || $0.offset == fixes.count - 1 }
                .map { Coordinate(lat: rounded($0.element.lat), lon: rounded($0.element.lon)) }
        }
    }

    public var averagePaceS: Double? { distanceM > 0 ? Double(movingMs) / distanceM : nil }
}

/// 控えのファイル。なくなっても、記録ファイルから作り直せる
struct SummaryCache: Codable {
    /// RunSummary の項目や、距離・時間・スコアの計算を変えたら上げる。古い控えは捨てて計算し直す
    static let currentVersion = 2

    struct Entry: Codable {
        /// 記録ファイルが控えた後に変わっていないかを確かめる
        let size: Int
        let modifiedAt: Date
        let summary: RunSummary
    }
    var version = currentVersion
    var entries: [String: Entry] = [:]
}
