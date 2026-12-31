import Foundation

public enum StatsUnit: String, CaseIterable, Sendable {
    case week, month, year

    var component: Calendar.Component {
        switch self {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }
}

/// 1 つの週・月・年の集計。決まりはサーバーの GET /stats と同じにする。
public struct StatsBucket: Sendable, Equatable, Identifiable {
    /// 期間の最初の日と最後の日。時差の影響を受けないよう、日付を UTC の 0 時で表す
    public let start: Date
    public let end: Date
    public fileprivate(set) var runCount = 0
    public fileprivate(set) var distanceM = 0.0
    public fileprivate(set) var movingMs = 0

    public var id: Date { start }
    /// 記録ごとのペースの平均ではなく、合計時間 ÷ 合計距離
    public var averagePaceS: Double? { distanceM > 0 ? Double(movingMs) / distanceM : nil }
}

public enum Stats {
    /// 日付だけを扱う暦。週は月曜始まり
    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        return calendar
    }()

    /// その土地での日付
    static func day(of date: Date, in zone: TimeZone) -> Date {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        return calendar.date(from: local.dateComponents([.year, .month, .day], from: date))!
    }

    /// 古い順。記録のない期間も 0 件で入れ、最後は now を含む期間にする。
    /// 最初の記録が新しくても、minimumCount 個の期間を返す。
    public static func buckets(of runs: [RunSummary], by unit: StatsUnit, minimumCount: Int = 1,
                               now: Date = Date(), zone: TimeZone = .current) -> [StatsBucket] {
        func start(_ day: Date) -> Date { calendar.dateInterval(of: unit.component, for: day)!.start }
        func next(_ start: Date, _ count: Int = 1) -> Date { calendar.date(byAdding: unit.component, value: count, to: start)! }

        let starts = runs.map { start(day(of: $0.header.startedAt, in: TimeZone(identifier: $0.header.timeZone) ?? .gmt)) }
        let current = start(day(of: now, in: zone))
        // 時差のある土地で走ると、記録の日付が今日より先になることがある
        let last = max(current, starts.max() ?? current)
        var first = min(next(current, 1 - minimumCount), starts.min() ?? current)

        var buckets: [StatsBucket] = [], index: [Date: Int] = [:]
        while first <= last {
            index[first] = buckets.count
            buckets.append(StatsBucket(start: first, end: calendar.date(byAdding: .day, value: -1, to: next(first))!))
            first = next(first)
        }
        for (run, start) in zip(runs, starts) {
            let i = index[start]!
            buckets[i].runCount += 1
            buckets[i].distanceM += run.distanceM
            buckets[i].movingMs += run.movingMs
        }
        return buckets
    }

    /// 週の各日に走った距離。月曜から 7 日分
    public static func dailyDistances(of runs: [RunSummary], in week: StatsBucket) -> [Double] {
        var days = Array(repeating: 0.0, count: 7)
        for run in runs {
            let day = day(of: run.header.startedAt, in: TimeZone(identifier: run.header.timeZone) ?? .gmt)
            if let i = calendar.dateComponents([.day], from: week.start, to: day).day, days.indices.contains(i), day >= week.start { days[i] += run.distanceM }
        }
        return days
    }
}
