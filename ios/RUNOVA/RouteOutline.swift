import SwiftUI

/// 走ったルートの形。縦横とも 0〜1 に収め、北を上にする
struct RouteOutline: Shape {
    private let lines: [[CGPoint]]

    /// 位置がなければ nil
    nonisolated init?(_ segments: [[(lat: Double, lon: Double)]]) {
        let fixes = segments.joined()
        guard fixes.count > 1, let south = fixes.map(\.lat).min(), let north = fixes.map(\.lat).max(),
              let west = fixes.map(\.lon).min(), let east = fixes.map(\.lon).max() else { return nil }
        // 経度 1 度の長さは、緯度が高いほど短い
        let shrink = cos((south + north) / 2 * .pi / 180)
        let width = (east - west) * shrink, height = north - south, size = max(width, height)
        guard size > 0 else { return nil }
        let step = max(1, fixes.count / 200) // 小さく描くので間引く
        lines = segments.map { segment in
            segment.enumerated().filter { $0.offset % step == 0 || $0.offset == segment.count - 1 }.map { _, fix in
                CGPoint(x: ((fix.lon - west) * shrink + (size - width) / 2) / size, y: (north - fix.lat + (size - height) / 2) / size)
            }
        }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let toRect = CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2).scaledBy(x: side, y: side)
        return Path { path in for line in lines { path.addLines(line) } }.applying(toRect)
    }
}
