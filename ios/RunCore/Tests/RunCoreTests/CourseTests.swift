import Foundation
import Testing
@testable import RunCore

/// 緯度 35 度で、北へ meters 進んだ位置
private func north(_ meters: Double) -> Coordinate { Coordinate(lat: 35 + meters / 6_371_008.8 * 180 / .pi, lon: 139.7) }

@Test func draftJoinsPointsWithRoadsOrLines() throws {
    var draft = CourseDraft()
    let begun = draft.add(north(0), searchesRoad: true)
    #expect(begun == nil && draft.points.count == 1 && !draft.canSave)
    let added = draft.add(north(300), searchesRoad: true)
    let first = try #require(added)
    #expect(first.from == north(0) && draft.isSearching && !draft.canSave)
    #expect(abs(draft.distanceM - 300) < 0.1) // 見つかるまでは直線

    // 遠回りの道
    draft.resolve(first.id, road: [north(0), north(-100), north(300)])
    #expect(abs(draft.distanceM - 500) < 0.1 && draft.canSave && !draft.hasMissingRoad)

    draft.add(north(400), searchesRoad: false)
    #expect(abs(draft.distanceM - 600) < 0.1 && draft.canSave && !draft.isLoop)
    let repeated = draft.add(north(400), searchesRoad: false)
    #expect(repeated == nil) // 同じ地点は足さない

    let closing = draft.add(north(0), searchesRoad: true)
    let last = try #require(closing)
    draft.resolve(last.id, road: nil)
    #expect(draft.isLoop && draft.hasMissingRoad && draft.canSave && abs(draft.distanceM - 1000) < 0.1)
}

@Test func draftUndoIgnoresLateRoads() throws {
    var draft = CourseDraft()
    draft.add(north(0), searchesRoad: true)
    let added = draft.add(north(300), searchesRoad: true)
    let leg = try #require(added)
    draft.undo()
    draft.resolve(leg.id, road: [north(0), north(300)])
    #expect(draft.points == [north(0)] && draft.path.isEmpty && !draft.isSearching)
    draft.undo()
    #expect(draft == CourseDraft())
    draft.undo()
    #expect(draft == CourseDraft())
}

@Test func courseGoalDropsTheLastMeters() {
    #expect(Course(name: "", path: [north(0), north(5280)]).goalDistanceM == 5200)
    #expect(Course(name: "", path: [north(0), north(30)]).goalDistanceM == 100)
}

@Test func coursesBelongToAnAccount() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "courses-\(UUID())")
    let store = try CourseStore(directory: directory), a = UUID(), b = UUID()
    let first = Course(name: "1", path: [north(0), north(1000)]), second = Course(name: "2", path: [north(0), north(2000)])
    #expect(try store.courses(for: a).isEmpty)
    try store.add(first, owner: nil)
    #expect(try store.courses(for: nil).map(\.id) == [first.id])
    try store.add(second, owner: a)
    #expect(try store.courses(for: a).map(\.id) == [second.id, first.id])
    #expect(try store.courses(for: b).isEmpty && store.courses(for: nil).isEmpty)

    try store.delete(second.id)
    try store.forget(a, deletingCourses: false)
    #expect(try store.courses(for: b).map(\.id) == [first.id])
    try store.forget(b, deletingCourses: true)
    #expect(try store.courses(for: b).isEmpty && store.courses(for: nil).isEmpty)

    // 壊れたファイルを空とみなして上書きしない
    let file = directory.appending(path: "courses.json")
    try Data("broken".utf8).write(to: file)
    #expect(throws: (any Error).self) { try store.add(first, owner: a) }
    #expect(try String(contentsOf: file, encoding: .utf8) == "broken")
}

@Test func distanceIsReadFromTheText() {
    func read(_ text: String) -> Double? { CoursePlanner.target(in: text).map { Goal(target: $0, paceS: 360).distanceM } }
    #expect(read("公園を通って5km") == 5000 && read("３．５キロくらい") == 3500 && read("10 km走りたい") == 10_000)
    #expect(read("800m") == 800 && read("800メートル") == 800)
    #expect(read("30分走る") == 5000 && read("1時間30分") == 15_000) // 6:00 /km
    #expect(read("川沿いを軽く") == nil)
}

@Test func plannedLoopMatchesTheDistance() async throws {
    let start = north(0)
    // 直線の 1.6 倍の道のりになる道
    let winding: CoursePlanner.Road = { from, to in
        let half = from.distance(to: to) / 2
        let middle = from.moved(half, bearing: from.bearing(to: to)).moved(half * sqrt(1.6 * 1.6 - 1), bearing: from.bearing(to: to) + .pi / 2)
        return [from, middle, to]
    }
    for variant in 0..<6 {
        let draft = try #require(await CoursePlanner.course(from: start, distanceM: 5000, through: nil, variant: variant, road: winding).draft)
        #expect(abs(draft.distanceM - 5000) <= 250 && draft.isLoop && draft.canSave && draft.points.count == 4)

        let place = north(900)
        let passing = try #require(await CoursePlanner.course(from: start, distanceM: 5000, through: place, variant: variant, road: winding).draft)
        #expect(abs(passing.distanceM - 5000) <= 250 && passing.points.contains(place) && passing.isLoop)
    }
    #expect(CoursePlanner.canPass(north(900), from: start, distanceM: 5000))
    #expect(!CoursePlanner.canPass(north(3000), from: start, distanceM: 5000) && !CoursePlanner.canPass(north(10), from: start, distanceM: 5000))
}

@Test func plannerTurnsAwayFromTheSea() async {
    // 北には道がない
    let coast: CoursePlanner.Road = { from, to in max(from.lat, to.lat) > north(100).lat ? nil : [from, to] }
    let plans = await CoursePlanner.plans(from: north(0), distanceM: 3000, through: nil, road: coast).plans
    #expect(plans.count == 3 && plans.allSatisfy { $0.draft.isLoop && $0.draft.path.allSatisfy { $0.lat <= north(100).lat } })
    #expect(await CoursePlanner.plans(from: north(0), distanceM: 3000, through: nil) { _, _ in nil }.plans.isEmpty)
}

@Test func threePlansDiffer() async {
    let straight: CoursePlanner.Road = { from, to in [from, to] }
    for place in [nil, north(900)] {
        let (first, next) = await CoursePlanner.plans(from: north(0), distanceM: 5000, through: place, road: straight)
        let (second, _) = await CoursePlanner.plans(from: north(0), distanceM: 5000, through: place, variant: next, avoiding: first, road: straight)
        #expect(first.count == 3 && second.count == 3)
        #expect((first + second).allSatisfy { abs($0.draft.distanceM - 5000) <= 250 && $0.overlapM < 100 })
        for (index, plan) in first.enumerated() {
            #expect(!(first[(index + 1)...] + second).contains(where: plan.resembles))
        }
    }
}

@Test func oneWayPlansEndAway() async {
    // 直線の 1.5 倍の道のりになる道
    let winding: CoursePlanner.Road = { from, to in
        let bearing = from.bearing(to: to), half = from.distance(to: to) / 2
        return [from, from.moved(half, bearing: bearing).moved(half * sqrt(1.5 * 1.5 - 1), bearing: bearing + .pi / 2), to]
    }
    for place in [nil, north(900)] {
        let (first, next) = await CoursePlanner.plans(from: north(0), distanceM: 5000, through: place, kind: .oneWay(to: nil), road: winding)
        let (second, _) = await CoursePlanner.plans(from: north(0), distanceM: 5000, through: place, kind: .oneWay(to: nil), variant: next, avoiding: first, road: winding)
        #expect(first.count == 3 && second.count == 3)
        for plan in first + second {
            let goal = plan.draft.points.last!
            #expect(abs(plan.draft.distanceM - 5000) <= 250 && !plan.draft.isLoop && goal.distance(to: north(0)) > 1500)
            #expect(place == nil || plan.draft.points.contains(place!))
            #expect(plan.direction == (Int((north(0).bearing(to: goal) / (.pi / 4)).rounded()) + 8) % 8)
        }
    }
    // 戻らない分、遠い場所も通れる
    #expect(CoursePlanner.canPass(north(3000), from: north(0), distanceM: 5000, kind: .oneWay(to: nil)))
}

@Test func oneWayPlansReachTheChosenGoal() async {
    let straight: CoursePlanner.Road = { from, to in [from, to] }
    let goal = north(0).moved(3000, bearing: 1), near = north(0).moved(1500, bearing: 0.7)
    for place in [nil, near] {
        // 選んだ長さは使わない
        let (first, next) = await CoursePlanner.plans(from: north(0), distanceM: 500, through: place, kind: .oneWay(to: goal), road: straight)
        let (second, _) = await CoursePlanner.plans(from: north(0), distanceM: 500, through: place, kind: .oneWay(to: goal), variant: next, avoiding: first, road: straight)
        #expect(first.count == 3 && second.count == 3)
        for plan in first + second {
            #expect(plan.draft.points.first == north(0) && plan.draft.points.last == goal && plan.draft.distanceM < 5000)
            #expect(place == nil || plan.draft.points.contains(place!))
        }
        #expect(first[0].draft.points.count == (place == nil ? 2 : 3)) // いちばん近い道が先頭
        #expect(first[0].draft.distanceM < first[1].draft.distanceM)
    }
    #expect(CoursePlanner.canPass(near, from: north(0), distanceM: 0, kind: .oneWay(to: goal)))
    #expect(!CoursePlanner.canPass(north(-3000), from: north(0), distanceM: 0, kind: .oneWay(to: goal)))
}

@Test func plannerStopsWhenRoadsCannotBeRead() async {
    // 7 回調べたところで、使えなくなる
    actor Limit {
        var calls = 0
        func use() throws { calls += 1; if calls > 7 { throw CancellationError() } }
    }
    let limit = Limit()
    let road: CoursePlanner.Road = { from, to in try await limit.use(); return [from, to] }
    let (plans, _) = await CoursePlanner.plans(from: north(0), distanceM: 5000, through: nil, road: road)
    #expect(!plans.isEmpty)
    #expect(await limit.calls <= 18) // 3 案を、長さを直して 2 度ずつ調べるまで
    let (none, next) = await CoursePlanner.plans(from: north(0), distanceM: 5000, through: nil, variant: 3, road: road)
    #expect(none.isEmpty && next == 3)
}

@Test func plansShowTheOverlapAndDirection() throws {
    // 東へ 1km 行って、同じ道を戻る
    let east = north(0).moved(1000, bearing: .pi / 2)
    var draft = CourseDraft()
    draft.add(north(0), searchesRoad: false)
    draft.add(east, searchesRoad: false)
    draft.add(north(0), searchesRoad: false)
    let plan = CoursePlan(draft: draft)
    #expect(abs(plan.overlapM - 1000) < 80 && plan.direction == 2)
}

@Test func plannedCourseSkipsDeadEnds() throws {
    // 北へ 300m の分かれ目から、100m 奥の地点に寄って戻る
    func made() throws -> CourseDraft {
        var draft = CourseDraft()
        draft.add(north(0), searchesRoad: true)
        let going = draft.add(north(400), searchesRoad: true)
        draft.resolve(try #require(going).id, road: [north(0), north(300), north(350), north(400)])
        let east = Coordinate(lat: north(300).lat, lon: 139.71)
        let coming = draft.add(east, searchesRoad: true)
        draft.resolve(try #require(coming).id, road: [north(400), north(370), north(300), east]) // 同じ道でも、点の置き方は違う
        return draft
    }
    var draft = try made()
    let before = draft.distanceM
    draft.trimSpurs(keeping: nil)
    #expect(abs(before - draft.distanceM - 200) < 0.1 && draft.points[1].distance(to: north(300)) < 0.5 && draft.points.count == 3)

    var kept = try made()
    kept.trimSpurs(keeping: north(400))
    #expect(kept.distanceM == before && kept.points[1] == north(400))
}
