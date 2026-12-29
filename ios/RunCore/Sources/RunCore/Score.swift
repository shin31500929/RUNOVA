import Foundation

public struct Score: Hashable, Sendable {
    public static let formulaVersion = 1
    public let pace: Double
    /// 有効な区間が 2 つ未満なら nil
    public let stability: Double?
    public let goal: Double
    public let total: Int

    /// 1km 未満、または使える区間がないときは nil
    public init?(splits: [Split], distanceM: Double, goal target: Goal, movingMs: Int) {
        let valid = splits.filter { $0.isValid && $0.distanceM > 0 && $0.movingMs > 0 }
        guard distanceM >= 1000, !valid.isEmpty else { return nil }
        // full までは満点、zero 以上は 0 点、間は直線
        func rate(_ value: Double, full: Double, zero: Double) -> Double { min(1, max(0, (zero - value) / (zero - full))) }
        func round2(_ value: Double) -> Double { (value * 100).rounded() / 100 }

        let targetS = Double(target.paceS)
        let weight = valid.reduce(0) { $0 + $1.distanceM }
        pace = round2(70 * valid.reduce(0) {
            $0 + $1.distanceM * rate(abs($1.paceS - targetS) / targetS, full: 0.03, zero: 0.20)
        } / weight)
        goal = round2(10 * min(1, target.progress(distanceM: distanceM, movingMs: movingMs)))
        if valid.count >= 2 {
            let paces = valid.map(\.paceS), mean = paces.reduce(0, +) / Double(paces.count)
            let deviation = (paces.reduce(0) { $0 + pow($1 - mean, 2) } / Double(paces.count)).squareRoot()
            stability = round2(20 * rate(deviation / mean, full: 0.03, zero: 0.15))
        } else {
            stability = nil
        }
        let sum = if let stability { pace + stability + goal } else { (pace + goal) * 100 / 80 }
        total = Int(sum.rounded())
    }
}

extension RunState {
    public var score: Score? { Score(splits: splits, distanceM: distanceM, goal: header.goal, movingMs: movingMs) }
}
