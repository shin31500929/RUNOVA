import Foundation
import RunCore

/// API は「値がない」ことを null で送るよう求めるため、省略せずに書き出す。
@propertyWrapper
struct ExplicitNull<Value: Encodable & Sendable>: Encodable, Sendable {
    var wrappedValue: Value?

    init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let wrappedValue { try container.encode(wrappedValue) } else { try container.encodeNil() }
    }
}

/// PUT /runs/{run_id} の本文（api/openapi.yaml の RunUpload）
struct RunUpload: Encodable, Sendable {
    struct Goal: Encodable, Sendable {
        let type: String
        let distanceM: Double?
        let durationS: Int?
        let targetPaceS: Int
    }
    struct Score: Encodable, Sendable {
        let formulaVersion: Int
        let pacePoints: Double
        @ExplicitNull var stabilityPoints: Double?
        let goalPoints: Double
        let total: Int
    }
    struct Split: Encodable, Sendable {
        let splitNo: Int
        let distanceM: Double
        let movingMs: Int
        let isValid: Bool
    }
    struct GPSSegment: Encodable, Sendable {
        let segmentNo: Int
        let sourceDevice: Device
        let isFilled: Bool
        let elapsedMs: [Int]
        let lat, lon, altitudeM, accuracyM: [Double]
    }
    struct Cadence: Encodable, Sendable {
        let elapsedMs: [Int]
        let spm: [Double]
    }
    struct HeartRate: Encodable, Sendable {
        let elapsedMs: [Int]
        let bpm: [Int]
    }

    let revision: Int
    let primaryDevice: Device
    let startedAt, endedAt: Date
    let timeZone: String
    let distanceM: Double
    let movingMs: Int
    let goal: Goal
    let endReason: String
    @ExplicitNull var score: Score?
    let splits: [Split]
    @ExplicitNull var gps: [GPSSegment]?
    @ExplicitNull var cadence: Cadence?
    @ExplicitNull var heartRate: HeartRate?

    /// includesHeartRate は、サーバーへの保存に同意しているときだけ true にする。
    init(_ run: RunState, revision: Int = 1, includesHeartRate: Bool) {
        self.revision = revision
        primaryDevice = run.header.device
        startedAt = run.header.startedAt
        endedAt = run.endedAt
        timeZone = run.header.timeZone
        distanceM = run.distanceM
        movingMs = run.movingMs
        goal = switch run.header.goal.target {
        case .distance(let meters): Goal(type: "distance", distanceM: meters, durationS: nil, targetPaceS: run.header.goal.paceS)
        case .duration(let seconds): Goal(type: "duration", distanceM: nil, durationS: seconds, targetPaceS: run.header.goal.paceS)
        }
        endReason = run.goalReached ? "goal_reached" : "ended_early"
        score = run.score.map {
            Score(formulaVersion: RunCore.Score.formulaVersion, pacePoints: $0.pace, stabilityPoints: $0.stability,
                  goalPoints: $0.goal, total: $0.total)
        }
        splits = run.splits.map {
            Split(splitNo: $0.number, distanceM: $0.distanceM, movingMs: max(1, Int($0.movingMs.rounded())), isValid: $0.isValid)
        }
        // 2 点に満たない区間は線にならないので送らない
        let segments = run.segments.filter { $0.count >= 2 }.enumerated().map { index, fixes in
            GPSSegment(segmentNo: index + 1, sourceDevice: run.header.device, isFilled: false, elapsedMs: fixes.map(\.ms),
                       lat: fixes.map(\.lat), lon: fixes.map(\.lon),
                       altitudeM: fixes.map { min(20_000, max(-1000, $0.alt)) }, accuracyM: fixes.map(\.acc))
        }
        gps = segments.isEmpty ? nil : segments
        cadence = run.cadences.isEmpty ? nil : Cadence(elapsedMs: run.cadences.map(\.ms), spm: run.cadences.map(\.spm))
        heartRate = includesHeartRate && !run.heartRates.isEmpty
            ? HeartRate(elapsedMs: run.heartRates.map(\.ms), bpm: run.heartRates.map(\.bpm)) : nil
    }
}
