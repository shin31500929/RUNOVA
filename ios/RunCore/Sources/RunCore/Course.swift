import Foundation

public struct Coordinate: Codable, Hashable, Sendable {
    public let lat: Double
    public let lon: Double

    public init(lat: Double, lon: Double) { (self.lat, self.lon) = (lat, lon) }

    public func distance(to other: Coordinate) -> Double {
        let rad = Double.pi / 180
        let dLat = (other.lat - lat) * rad, dLon = (other.lon - lon) * rad
        let h = pow(sin(dLat / 2), 2) + cos(lat * rad) * cos(other.lat * rad) * pow(sin(dLon / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, sqrt(h)))
    }
}

/// 走る前に地図で作ったルート
public struct Course: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let path: [Coordinate]
    public let distanceM: Double
    /// 作ったアカウント。ログインせずに作ったものは、次のログインまで nil
    public internal(set) var owner: UUID?

    public init(id: UUID = UUID(), name: String, path: [Coordinate]) {
        (self.id, self.name, self.path) = (id, name, path)
        distanceM = path.length
    }

    /// 目標にする距離。GPS の誤差で最後に少し足りなくならないよう、100m 未満を切り捨てる
    public var goalDistanceM: Double { max(100, (distanceM / 100).rounded(.down) * 100) }
}

extension [Coordinate] {
    var length: Double { zip(self, dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) } }
}

/// 作っている途中のルート。地点を順に足し、間を道か直線で結ぶ
public struct CourseDraft: Equatable, Sendable {
    public enum Link: Sendable { case straight, searching, road, noRoad }

    private struct Leg: Equatable {
        let id: UUID
        var to: Coordinate
        var path: [Coordinate]
        var link: Link
    }

    private var start: Coordinate?
    private var legs: [Leg] = []

    public init() {}

    public var points: [Coordinate] { (start.map { [$0] } ?? []) + legs.map(\.to) }
    public var path: [Coordinate] { legs.flatMap(\.path) }
    public var distanceM: Double { path.length }
    public var isSearching: Bool { legs.contains { $0.link == .searching } }
    /// 道が見つからず、直線で結んだところがある
    public var hasMissingRoad: Bool { legs.contains { $0.link == .noRoad } }
    /// スタートに戻っている
    public var isLoop: Bool { !legs.isEmpty && legs.last?.to == start }
    public var canSave: Bool { distanceM > 0 && !isSearching }

    /// 地点を足す。道を探すなら、見つかるまで直線で結んでおき、結果を resolve に渡す。最初の地点では nil を返す
    @discardableResult
    public mutating func add(_ point: Coordinate, searchesRoad: Bool) -> (id: UUID, from: Coordinate)? {
        guard let from = points.last else {
            start = point
            return nil
        }
        guard point != from else { return nil }
        let leg = Leg(id: UUID(), to: point, path: [from, point], link: searchesRoad ? .searching : .straight)
        legs.append(leg)
        return (leg.id, from)
    }

    /// 道が見つからなければ nil を渡す。探している間に消した地点の結果は捨てる
    public mutating func resolve(_ id: UUID, road: [Coordinate]?) {
        guard let index = legs.firstIndex(where: { $0.id == id }) else { return }
        if let road, road.count > 1 {
            legs[index].path = road
            legs[index].link = .road
        } else {
            legs[index].link = .noRoad
        }
    }

    /// 地点に寄るためだけに同じ道を行って戻るところを省き、地点を道の分かれ目に移す。place には寄ったままにする
    mutating func trimSpurs(keeping place: Coordinate?) {
        guard legs.count > 1 else { return }
        for index in legs.indices.dropLast() where legs[index].to != place {
            // 地点から、来た道を戻る向きと、次へ進む向きに同じだけ進み、並んでいる間は同じ道とみなす。
            // 地図の線は、同じ道でも点の置き方が違うことがあるため、点どうしでは比べない
            let step = 10.0, back = Array(legs[index].path.reversed()), ahead = legs[index + 1].path
            var near = 0, exact = 0
            for (count, pair) in zip(back.sampled(every: step), ahead.sampled(every: step)).enumerated() {
                let gap = pair.0.distance(to: pair.1)
                guard gap <= 15 else { break }
                near = count
                if gap <= 3 { exact = count }
            }
            let shared = Double(exact > 1 ? exact : near) * step
            let backLength = back.length, aheadLength = ahead.length
            guard shared >= step * 2, shared < backLength, shared < aheadLength else { continue }
            legs[index].path = Array(back.reversed()).beginning(backLength - shared)
            legs[index + 1].path = Array(Array(ahead.reversed()).beginning(aheadLength - shared).reversed())
            legs[index].to = legs[index].path.last!
        }
    }

    public mutating func undo() {
        if legs.popLast() == nil { start = nil }
    }
}

/// 作ったルートを端末に保存する。サーバーには送らない
public struct CourseStore: Sendable {
    private let file: URL

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appending(path: "courses.json")
    }

    /// 新しい順。持ち主のないルートは、ログイン中のアカウントのものにする
    public func courses(for user: UUID?) throws -> [Course] {
        var all = try read()
        if let user, all.contains(where: { $0.owner == nil }) {
            for index in all.indices where all[index].owner == nil { all[index].owner = user }
            try write(all)
        }
        return all.filter { $0.owner == user }.reversed()
    }

    public func add(_ course: Course, owner: UUID?) throws {
        var course = course
        course.owner = owner
        try write(try read() + [course])
    }

    public func delete(_ id: UUID) throws { try write(try read().filter { $0.id != id }) }

    /// アカウントを消した後に、つながりを消す。ルートを残すなら「持ち主なし」に戻す
    public func forget(_ user: UUID, deletingCourses: Bool) throws {
        var all = try read()
        if deletingCourses { all.removeAll { $0.owner == user } }
        for index in all.indices where all[index].owner == user { all[index].owner = nil }
        try write(all)
    }

    /// 読めないファイルは「空」とみなさず、上書きしない
    private func read() throws -> [Course] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([Course].self, from: Data(contentsOf: file))
    }

    private func write(_ courses: [Course]) throws { try JSONEncoder().encode(courses).write(to: file, options: .atomic) }
}
