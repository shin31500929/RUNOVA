import Foundation

/// 履歴と集計に出す値。位置や心拍数の列を読まずに一覧を出せるよう、記録ファイルとは別に控える。
public struct RunSummary: Codable, Hashable, Sendable {
    public let header: RunHeader
    public let distanceM: Double
    public let movingMs: Int
    public let score: Int?
    public let hasHeartRate: Bool
    public let isRouteDeleted: Bool

    public init(_ run: RunState) {
        header = run.header
        distanceM = run.distanceM
        movingMs = run.movingMs
        score = run.score?.total
        hasHeartRate = !run.heartRates.isEmpty
        isRouteDeleted = run.isRouteDeleted
    }

    public var averagePaceS: Double? { distanceM > 0 ? Double(movingMs) / distanceM : nil }
}

/// 控えのファイル。なくなっても、記録ファイルから作り直せる
struct SummaryCache: Codable {
    /// RunSummary の項目や、距離・時間・スコアの計算を変えたら上げる。古い控えは捨てて計算し直す
    static let currentVersion = 1

    struct Entry: Codable {
        /// 記録ファイルが控えた後に変わっていないかを確かめる
        let size: Int
        let modifiedAt: Date
        let summary: RunSummary
    }
    var version = currentVersion
    var entries: [String: Entry] = [:]
}
