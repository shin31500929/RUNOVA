import Foundation

/// 距離と通りたい場所から、スタートに戻るルートを作る。実際の道は road で調べる
public enum CoursePlanner {
    public typealias Road = @Sendable (_ from: Coordinate, _ to: Coordinate) async -> [Coordinate]?

    /// 道のりは、直線で結んだ長さよりこのくらい長い。最初の見当に使い、実際の道のりを見て直す
    private static let detour = 1.3
    /// 希望の距離との差がこれ以内なら、それ以上直さない
    private static let tolerance = 0.05

    /// 文章に書かれた距離か時間。「5km」「3.5キロ」「800m」「1時間30分」など
    public static func target(in text: String) -> Goal.Target? {
        let text = (text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text).lowercased()
        func number(before unit: String) -> Double? {
            guard let range = text.range(of: "[0-9]+(\\.[0-9]+)?(?=\\s*(\(unit)))", options: .regularExpression) else { return nil }
            return Double(text[range])
        }
        // 半角に直すと、カタカナも半角になる
        if let km = number(before: "km|k|ｷﾛ|㎞") { return .distance(meters: km * 1000) }
        let hours = number(before: "時間"), minutes = number(before: "分")
        if hours != nil || minutes != nil { return .duration(seconds: Int(((hours ?? 0) * 60 + (minutes ?? 0)) * 60)) }
        return number(before: "m|ﾒｰﾄﾙ").map { .distance(meters: $0) }
    }

    /// その場所を通って戻っても、希望の距離に収まるか
    public static func canPass(_ place: Coordinate, from start: Coordinate, distanceM: Double) -> Bool {
        let away = start.distance(to: place)
        return away >= 50 && away * 2 * detour <= distanceM
    }

    /// スタートと 2 つの地点を結ぶ三角形。周の長さを lengthM にする。
    /// place があれば必ず通る。variant を変えると、向きや、ふくらむ側が変わる
    static func corners(from start: Coordinate, lengthM: Double, through place: Coordinate?, variant: Int) -> [Coordinate] {
        let first = place ?? start.moved(lengthM / 3, bearing: Double(variant) * 137.5 * .pi / 180)
        let side = start.distance(to: first), rest = max(side, lengthM - side) // 残りの 2 辺
        let height = sqrt(max(0, rest * rest - side * side)) / 2
        let bearing = start.bearing(to: first), turn = variant.isMultiple(of: 2) ? Double.pi / 2 : -Double.pi / 2
        let second = start.moved(side / 2, bearing: bearing).moved(height, bearing: bearing + turn)
        return variant / 2 % 2 == 0 || place == nil ? [first, second] : [second, first]
    }

    /// 道が見つからなければ nil。希望の距離に合わないときは、いちばん近いものを返す
    public static func loop(from start: Coordinate, distanceM: Double, through place: Coordinate?, variant: Int, road: Road) async -> CourseDraft? {
        var best: CourseDraft?
        func error(_ draft: CourseDraft) -> Double { abs(draft.distanceM - distanceM) / distanceM }
        // 海や川で道がつながらないときは、向きを変えて試す
        for shape in 0..<6 {
            var length = distanceM / detour
            for _ in 0..<3 {
                guard !Task.isCancelled else { return nil }
                let corners = corners(from: start, lengthM: length, through: place, variant: variant + shape)
                guard let draft = await connect([start] + corners + [start], through: place, road: road), draft.distanceM > 0 else { break }
                if best.map({ error(draft) < error($0) }) ?? true { best = draft }
                if error(draft) <= tolerance { return draft }
                length *= min(2, max(0.5, distanceM / draft.distanceM))
            }
            // 道はあるのに距離が合わないときは、地図に何度も問い合わせず、近いもので終える
            if let best, shape >= 2 || error(best) <= tolerance * 3 { return best }
        }
        return best
    }

    private static func connect(_ points: [Coordinate], through place: Coordinate?, road: Road) async -> CourseDraft? {
        var draft = CourseDraft()
        for point in points {
            guard let leg = draft.add(point, searchesRoad: true) else { continue }
            guard let path = await road(leg.from, point), path.count > 1 else { return nil }
            draft.resolve(leg.id, road: path)
        }
        draft.trimSpurs(keeping: place)
        return draft
    }
}

extension Coordinate {
    /// 数十 km までの近い範囲で使う
    func moved(_ meters: Double, bearing: Double) -> Coordinate {
        let degrees = meters / 6_371_008.8 * 180 / .pi
        return Coordinate(lat: lat + degrees * cos(bearing), lon: lon + degrees * sin(bearing) / cos(lat * .pi / 180))
    }

    /// 北を 0 とし、東回りに測った向き（ラジアン）
    func bearing(to other: Coordinate) -> Double { atan2((other.lon - lon) * cos(lat * .pi / 180), other.lat - lat) }
}
