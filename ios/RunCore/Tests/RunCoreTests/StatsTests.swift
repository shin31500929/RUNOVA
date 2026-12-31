import Foundation
import Testing
@testable import RunCore

private func run(_ start: String, zone: String = "Asia/Tokyo", meters: Double, seconds: Int) -> RunSummary {
    let header = RunHeader(device: .iphone, startedAt: try! Date(start, strategy: .iso8601), timeZone: zone,
                           goal: Goal(target: .distance(meters: 1000), paceS: 360))
    let steps = seconds / 5
    let fixes = (0...steps).map { Event.fix(Fix(ms: $0 * 5000, lat: 35 + meters / Double(steps) * Double($0) / 111_195, lon: 139.7, alt: 0, acc: 5)) }
    return RunSummary(RunState(events: [.start(header)] + fixes + [.end(ms: seconds * 1000)])!)
}

private func day(_ date: Date) -> String { date.formatted(.iso8601.year().month().day()) }

@Test func weeksStartOnMondayInTheRunnersPlace() {
    let now = try! Date("2026-12-29T03:00:00Z", strategy: .iso8601)
    let runs = [run("2026-12-27T14:30:00Z", meters: 1000, seconds: 300), // 東京では日曜 23:30
                run("2026-12-27T15:30:00Z", meters: 2000, seconds: 800), // 東京では月曜 0:30
                run("2026-12-27T15:30:00Z", zone: "Europe/London", meters: 500, seconds: 200)] // 日曜の昼
    let weeks = Stats.buckets(of: runs, by: .week, now: now, zone: TimeZone(identifier: "Asia/Tokyo")!)
    #expect(weeks.map { day($0.start) } == ["2026-12-21", "2026-12-28"] && weeks.map(\.runCount) == [2, 1])
    #expect(day(weeks[1].end) == "2027-01-03") // 年をまたいでも 1 週間
    #expect(abs(weeks[0].averagePaceS! - 500 / 1.5) < 1) // ペースの単純平均（350）ではない
    let days = weeks.map { Stats.dailyDistances(of: runs, in: $0).map { Int(($0 / 100).rounded()) } }
    #expect(days == [[0, 0, 0, 0, 0, 0, 15], [20, 0, 0, 0, 0, 0, 0]])
}

@Test func emptyPeriodsAreIncluded() {
    let now = try! Date("2026-03-31T12:00:00Z", strategy: .iso8601)
    let months = Stats.buckets(of: [run("2025-12-01T00:00:00Z", meters: 1000, seconds: 300)], by: .month, now: now, zone: .gmt)
    #expect(months.map { day($0.start) } == ["2025-12-01", "2026-01-01", "2026-02-01", "2026-03-01"])
    #expect(months.map(\.runCount) == [1, 0, 0, 0] && months[1].averagePaceS == nil)
    let years = Stats.buckets(of: [], by: .year, minimumCount: 5, now: now, zone: .gmt)
    #expect(years.map { day($0.start) } == ["2022-01-01", "2023-01-01", "2024-01-01", "2025-01-01", "2026-01-01"])
}

@Test func runDatedTomorrowIsStillCounted() {
    let now = try! Date("2026-12-31T13:00:00Z", strategy: .iso8601)
    let years = Stats.buckets(of: [run("2026-12-31T12:00:00Z", zone: "Pacific/Auckland", meters: 1000, seconds: 300)], by: .year, now: now, zone: .gmt)
    #expect(years.map { day($0.start) } == ["2026-01-01", "2027-01-01"] && years.map(\.runCount) == [0, 1])
}
