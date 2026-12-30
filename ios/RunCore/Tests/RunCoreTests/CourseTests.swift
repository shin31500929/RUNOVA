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
    draft.resolve(first.id, road: nil) // 待ちきれなかった
    #expect(draft.canSave && draft.hasMissingRoad && abs(draft.distanceM - 300) < 0.1)
    draft.resolve(first.id, road: [north(0), north(-100), north(300)])
    draft.resolve(first.id, road: nil) // 見つかった道は消さない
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
