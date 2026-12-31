import Foundation

/// 距離と通りたい場所から、スタートに戻るルートや、片道のルートを作る。実際の道は road で調べる
public enum CoursePlanner {
    /// 道がなければ nil。通信などで調べられなければ投げる
    public typealias Road = @Sendable (_ from: Coordinate, _ to: Coordinate) async throws -> [Coordinate]?

    public enum Kind: Sendable, Equatable {
        /// スタートに戻る
        case loop
        /// 戻らない。ゴールがなければ、長さに合わせて決める。ゴールがあれば、長さは問わない
        case oneWay(to: Coordinate?)
    }

    /// ゴールまでの行き方。回り道の長さと、ふくらむ向き。1 つ目はいちばん近い道
    private static let ways: [(ratio: Double, angle: Double)] = [
        (1, 0), (1.15, 90), (1.15, -90), (1.3, 90), (1.3, -90), (1.3, 30), (1.3, -30), (1.3, 150), (1.3, -150), (1.5, 90), (1.5, -90),
    ]

    /// 道のりは、直線で結んだ長さよりこのくらい長い。最初の見当に使い、実際の道のりを見て直す
    private static let detour = 1.3
    /// 希望の距離との差がこれ以内なら、それ以上直さない。道を調べられる回数には限りがあるため、2 度目からは甘くする
    private static let tolerances = [0.05, 0.1, 0.15]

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

    /// その場所を通っても、希望の距離に収まるか。周回なら戻る分も入れる。ゴールが決まっていれば、まっすぐ行く倍までの回り道にする
    public static func canPass(_ place: Coordinate, from start: Coordinate, distanceM: Double, kind: Kind = .loop) -> Bool {
        let away = start.distance(to: place)
        if case .oneWay(let goal?) = kind { return away >= 50 && place.distance(to: goal) >= 50 && away + place.distance(to: goal) <= start.distance(to: goal) * 2 }
        return away >= 50 && away * (kind == .loop ? 2 : 1) * detour <= distanceM
    }

    /// 地図に描く形の違う案を、多くて count 件作る。同じ道の重なりが短い順。ゴールが決まっていれば、近い順。
    /// 結果の next を次の variant に渡すと別の案になる。shown（いま見せている案）と似たものは出さない
    public static func plans(from start: Coordinate, distanceM: Double, through place: Coordinate?, kind: Kind = .loop, variant: Int = 0,
                             avoiding shown: [CoursePlan] = [], count: Int = 3, road: @escaping Road) async -> (plans: [CoursePlan], next: Int) {
        var good: [CoursePlan] = [], poor: [CoursePlan] = []
        let hasGoal = if case .oneWay(_?) = kind { true } else { false }
        func gap(_ plan: CoursePlan) -> Double { hasGoal ? 0 : abs(plan.draft.distanceM - distanceM) }
        var next = variant, isDown = false
        // 海や川で道がつながらない向きや、似た形になる向きがあれば、次の向きで補う
        for turn in 0..<4 where good.count < count && !isDown {
            // 長く待たせないよう、数がそろっていれば、質のための作り直しは 1 度だけにする
            if turn > 1, good.count + poor.count >= count { break }
            let variants = next..<(next + count - good.count)
            let made = await withTaskGroup(of: (Int, CoursePlan?, Bool).self) { group in
                for variant in variants {
                    group.addTask {
                        let (draft, failed) = await course(from: start, distanceM: distanceM, through: place, kind: kind, variant: variant, road: road)
                        return (variant, draft.map(CoursePlan.init), failed)
                    }
                }
                return await group.reduce(into: [(Int, CoursePlan?, Bool)]()) { $0.append($1) }
            }
            guard !Task.isCancelled else { return ([], variant) }
            // 道を調べられなくなったら、続けても同じなので、できた分だけを返す
            isDown = made.contains { $0.2 }
            next = variants.upperBound
            for plan in made.sorted(by: { $0.0 < $1.0 }).compactMap(\.1) where !(shown + good + poor).contains(where: plan.resembles) {
                if gap(plan) <= distanceM * tolerances.last!, plan.overlapM <= plan.draft.distanceM * 0.2 { good.append(plan) } else { poor.append(plan) }
            }
        }
        // 足りなければ、距離の合わない案や、ほとんど往復になる案のうち、ましなもので補う
        func fault(_ plan: CoursePlan) -> Double { gap(plan) + plan.overlapM }
        poor.sort { fault($0) < fault($1) }
        let plans = (good + poor.prefix(count - good.count)).sorted { hasGoal ? $0.draft.distanceM < $1.draft.distanceM : $0.overlapM < $1.overlapM }
        // 1 つもできなければ、もう一度試せるように進めない
        return (plans, plans.isEmpty && isDown ? variant : next)
    }

    /// スタートと 2 つの地点を結ぶ三角形。周の長さを lengthM にする。
    /// place があれば必ず通る。variant を変えると、向きや、ふくらむ場所が変わる
    static func corners(from start: Coordinate, lengthM: Double, through place: Coordinate?, variant: Int) -> [Coordinate] {
        let first = place ?? start.moved(lengthM / 3, bearing: Double(variant) * 137.5 * .pi / 180)
        // もう 1 つの地点は、どこに置いても周の長さが同じになる
        let angles: [Double] = place == nil ? [90, -90] : [90, -90, 35, -35, 145, -145]
        return [first, ellipse(start, first, lengthM: lengthM - start.distance(to: first), angle: angles[variant % angles.count])]
    }

    /// a と b を焦点とする楕円の上の地点。a から b まで、そこを通って行くと lengthM になる。angle は中心から見た向きで、0 が b の側
    private static func ellipse(_ a: Coordinate, _ b: Coordinate, lengthM: Double, angle: Double) -> Coordinate {
        let side = a.distance(to: b), long = max(side, lengthM) / 2, short = sqrt(max(0, long * long - side * side / 4))
        let angle = angle * .pi / 180, bearing = a.bearing(to: b)
        return a.moved(side / 2 + long * cos(angle), bearing: bearing).moved(short * sin(angle), bearing: bearing + .pi / 2)
    }

    /// スタートの後に通る地点。最後がゴール
    private static func stops(from start: Coordinate, lengthM: Double, through place: Coordinate?, kind: Kind, variant: Int) -> [Coordinate] {
        switch kind {
        case .loop: return corners(from: start, lengthM: lengthM, through: place, variant: variant) + [start]
        case .oneWay(let goal?):
            let way = ways[variant % ways.count], from = place ?? start
            let via = way.ratio > 1 ? [ellipse(from, goal, lengthM: from.distance(to: goal) * way.ratio, angle: way.angle)] : []
            return (place.map { [$0] } ?? []) + via + [goal]
        case .oneWay(nil):
            guard let place else { return [start.moved(lengthM, bearing: Double(variant) * 137.5 * .pi / 180)] }
            // 場所を過ぎてから、来た方へは戻らずに、残りの長さだけ進む
            let angles: [Double] = [0, 70, -70, 35, -35, 105, -105]
            let bearing = start.bearing(to: place) + angles[variant % angles.count] * .pi / 180
            let rest = lengthM - start.distance(to: place)
            return rest > 0 ? [place, place.moved(rest, bearing: bearing)] : [place]
        }
    }

    /// 道が見つからなければ nil。希望の距離に合わないときは、いちばん近いものを返す。failed は、道を調べられなかったとき
    static func course(from start: Coordinate, distanceM: Double, through place: Coordinate?, kind: Kind = .loop, variant: Int, road: @escaping Road) async -> (draft: CourseDraft?, failed: Bool) {
        var best: CourseDraft?
        func error(_ draft: CourseDraft) -> Double { abs(draft.distanceM - distanceM) / distanceM }
        var length = distanceM / detour
        for tolerance in tolerances {
            guard !Task.isCancelled else { return (nil, false) }
            let stops = stops(from: start, lengthM: length, through: place, kind: kind, variant: variant)
            let made: CourseDraft?
            do { made = try await connect([start] + stops, through: place, road: road) } catch { return (best, true) }
            guard let draft = made, draft.distanceM > 0 else { break }
            if best.map({ error(draft) < error($0) }) ?? true { best = draft }
            if case .oneWay(_?) = kind { break } // 長さは問わない
            if error(draft) <= tolerance { break }
            length *= min(2, max(0.5, distanceM / draft.distanceM))
        }
        return (best, false)
    }

    private static func connect(_ points: [Coordinate], through place: Coordinate?, road: @escaping Road) async throws -> CourseDraft? {
        var draft = CourseDraft()
        let legs = points.compactMap { point in draft.add(point, searchesRoad: true).map { (id: $0.id, from: $0.from, to: point) } }
        // 待つ時間が短くなるよう、同時に調べる
        let roads = try await withThrowingTaskGroup(of: (UUID, [Coordinate]?).self) { group in
            for leg in legs { group.addTask { (leg.id, try await road(leg.from, leg.to)) } }
            return try await group.reduce(into: [(UUID, [Coordinate]?)]()) { $0.append($1) }
        }
        for (id, path) in roads {
            guard let path, path.count > 1 else { return nil }
            draft.resolve(id, road: path)
        }
        draft.trimSpurs(keeping: place)
        return draft
    }
}

/// 選んでもらうルートの案
public struct CoursePlan: Identifiable, Sendable {
    public let id = UUID()
    public let draft: CourseDraft
    /// 同じ道を 2 度通る区間の長さ（片道分）
    public let overlapM: Double
    /// 周回ならスタートから最も遠い地点、片道ならゴールの方角。北から東回りに 0〜7（45 度ごと）
    public let direction: Int
    private let samples: [Coordinate]

    private static let stepM = 20.0

    init(draft: CourseDraft) {
        self.draft = draft
        let samples = draft.path.sampled(every: Self.stepM)
        self.samples = samples
        // 続けて走る前後は、近くて当たり前なので比べない
        let repeated = samples.indices.filter { i in samples.indices.contains { abs($0 - i) > 3 && samples[$0].isWithin(12, of: samples[i]) } }
        overlapM = Double(repeated.count) * Self.stepM / 2
        if let start = samples.first, let far = draft.isLoop ? samples.max(by: { start.distance(to: $0) < start.distance(to: $1) }) : samples.last {
            direction = (Int((start.bearing(to: far) / (.pi / 4)).rounded()) + 8) % 8
        } else {
            direction = 0
        }
    }

    /// 通る道がほとんど同じ。回る向きは問わない
    func resembles(_ other: CoursePlan) -> Bool {
        func covered(_ a: [Coordinate], by b: [Coordinate]) -> Bool {
            Double(a.count { point in b.contains { $0.isWithin(40, of: point) } }) >= Double(a.count) * 0.8
        }
        return covered(samples, by: other.samples) && covered(other.samples, by: samples)
    }
}

extension [Coordinate] {
    /// 先頭から step ごとの地点。最後の地点も含める
    func sampled(every step: Double) -> [Coordinate] {
        guard var last = first else { return [] }
        var result = [last], left = step
        for next in dropFirst() {
            var gap = last.distance(to: next)
            while gap >= left, gap > 0 {
                last = last.toward(next, by: left / gap)
                result.append(last)
                gap -= left
                left = step
            }
            left -= gap
            last = next
        }
        if result.last != last { result.append(last) }
        return result
    }

    /// 先頭から meters まで。長さが足りなければ全体
    func beginning(_ meters: Double) -> [Coordinate] {
        var result = Array(prefix(1)), left = meters
        for (from, to) in zip(self, dropFirst()) {
            let gap = from.distance(to: to)
            guard gap < left else { return result + [gap > 0 ? from.toward(to, by: left / gap) : to] }
            result.append(to)
            left -= gap
        }
        return result
    }
}

extension Coordinate {
    func toward(_ other: Coordinate, by ratio: Double) -> Coordinate {
        Coordinate(lat: lat + (other.lat - lat) * ratio, lon: lon + (other.lon - lon) * ratio)
    }

    /// 何度も比べるため、離れていれば緯度だけで判断する
    func isWithin(_ meters: Double, of other: Coordinate) -> Bool {
        abs(lat - other.lat) * 111_000 <= meters && distance(to: other) <= meters
    }

    /// 数十 km までの近い範囲で使う
    func moved(_ meters: Double, bearing: Double) -> Coordinate {
        let degrees = meters / 6_371_008.8 * 180 / .pi
        return Coordinate(lat: lat + degrees * cos(bearing), lon: lon + degrees * sin(bearing) / cos(lat * .pi / 180))
    }

    /// 北を 0 とし、東回りに測った向き（ラジアン）
    func bearing(to other: Coordinate) -> Double { atan2((other.lon - lon) * cos(lat * .pi / 180), other.lat - lat) }
}
