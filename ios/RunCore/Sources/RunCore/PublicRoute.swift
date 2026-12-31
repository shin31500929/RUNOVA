import Foundation

extension RunState {
    /// ほかの人に見せてよいルート。見せる部分がなければ空。
    /// タイムラインと同じ範囲だけを見せるため、サーバーの run.PublicRoute と同じ計算にする
    public var publicRoute: [[Coordinate]] {
        publicSegments(segments.map { $0.map { Coordinate(lat: $0.lat, lon: $0.lon) } })
    }
}

// 自宅などが知られないよう、出発地と到着地のまわりを隠す。
// 中心を荒い格子の交点にずらすので（最大で約 160m）、実際の地点から少なくとも 200m は隠れる
private let hiddenRadiusM = 360.0
private let hiddenGridDeg = 0.002

private func publicSegments(_ segments: [[Coordinate]]) -> [[Coordinate]] {
    let fixes = segments.joined()
    guard let first = fixes.first, let last = segments.last(where: { !$0.isEmpty })?.last else { return [] }
    let hidden = [first, last].map {
        Coordinate(lat: ($0.lat / hiddenGridDeg).rounded() * hiddenGridDeg, lon: ($0.lon / hiddenGridDeg).rounded() * hiddenGridDeg)
    }
    let total = segments.reduce(0.0) { sum, segment in
        zip(segment, segment.dropFirst()).reduce(sum) { $0 + $1.0.distance(to: $1.1) }
    }
    let spacing = max(10, total / 300)

    var lines: [[Coordinate]] = [], line: [Coordinate] = []
    func flush() {
        if line.count > 1 { lines.append(line) }
        line = []
    }
    for segment in segments {
        for (index, point) in segment.enumerated() {
            if hidden.contains(where: { $0.distance(to: point) < hiddenRadiusM }) {
                flush()
            } else if line.last.map({ $0.distance(to: point) >= spacing }) ?? true || index == segment.count - 1 {
                line.append(point)
            }
        }
        flush()
    }
    return lines
}
