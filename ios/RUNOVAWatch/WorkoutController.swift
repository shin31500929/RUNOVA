import Foundation
import HealthKit

/// HealthKit のワークアウト。バックグラウンドでの計測と心拍数の取得に使う。
/// 使えない場合も、位置情報だけで記録を続けられるように失敗を外へ投げない。
@MainActor
final class WorkoutController: NSObject {
    var onHeartRate: (Date, Int) -> Void = { _, _ in }
    var onDistance: (Date, Double) -> Void = { _, _ in }
    var onUnavailable: () -> Void = {}

    private let health = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?

    private static let configuration: HKWorkoutConfiguration = {
        let value = HKWorkoutConfiguration()
        value.activityType = .running
        value.locationType = .outdoor
        return value
    }()

    func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let distance = HKQuantityType(.distanceWalkingRunning), energy = HKQuantityType(.activeEnergyBurned)
        try? await health.requestAuthorization(toShare: [.workoutType(), distance, energy],
                                               read: [HKQuantityType(.heartRate), distance, energy])
    }

    func prepare() {
        guard let session = try? HKWorkoutSession(healthStore: health, configuration: Self.configuration) else { return }
        attach(session)
        session.prepare()
    }

    func start(at date: Date) {
        guard let session, let builder else { return onUnavailable() }
        session.startActivity(with: date)
        Task {
            do { try await builder.beginCollection(at: date) } catch { onUnavailable() }
        }
    }

    func setPaused(_ paused: Bool) { paused ? session?.pause() : session?.resume() }

    /// 異常終了の後も動いているワークアウトにつなぎ直す
    @discardableResult
    func recover() async -> Bool {
        guard let session = try? await health.recoverActiveWorkoutSession() else { return false }
        attach(session)
        return true
    }

    func recoverOrStart(paused: Bool) async {
        // 許可がなくてもワークアウト自体にはつながることがあり、失敗としては届かない
        if health.authorizationStatus(for: .workoutType()) != .sharingAuthorized { onUnavailable() }
        if await recover() { return }
        prepare()
        start(at: Date())
        if paused { setPaused(true) }
    }

    func finish(at date: Date, pauses: [(from: Date, to: Date?)]) async {
        guard let session, let builder else { return }
        self.session = nil
        self.builder = nil
        session.end()
        do {
            let missing = Self.missingEvents(pauses: pauses, recorded: builder.workoutEvents)
            if !missing.isEmpty { try await builder.addWorkoutEvents(missing) }
            try await builder.endCollection(at: date)
            _ = try await builder.finishWorkout()
        } catch {
            builder.discardWorkout() // 書き込みを許可されていない。走行の記録は別に保存済み
        }
    }

    /// 異常終了から復元した後の一時停止と再開は、ワークアウトに記録されないことがある。その分を返す。
    private static func missingEvents(pauses: [(from: Date, to: Date?)], recorded: [HKWorkoutEvent]) -> [HKWorkoutEvent] {
        let expected = pauses.flatMap { pause in
            [(HKWorkoutEventType.pause, pause.from)] + (pause.to.map { [(HKWorkoutEventType.resume, $0)] } ?? [])
        }
        return expected.filter { type, date in
            !recorded.contains { $0.type == type && abs($0.dateInterval.start.timeIntervalSince(date)) < 3 }
        }
        .map { HKWorkoutEvent(type: $0, dateInterval: DateInterval(start: $1, duration: 0), metadata: nil) }
    }

    func discard() {
        session?.end()
        builder?.discardWorkout()
        session = nil
        builder = nil
    }

    private func attach(_ session: HKWorkoutSession) {
        let builder = session.associatedWorkoutBuilder()
        if builder.dataSource == nil {
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: health, workoutConfiguration: Self.configuration)
        }
        session.delegate = self
        builder.delegate = self
        self.session = session
        self.builder = builder
    }

    private func stopped(_ stopped: HKWorkoutSession) {
        guard session === stopped else { return } // 自分で終えたときは session が nil
        onUnavailable()
    }
}

extension WorkoutController: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(_ session: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        // 別のアプリがワークアウトを始めると、システムがこちらを終わらせる
        if toState == .ended { Task { @MainActor in stopped(session) } }
    }

    nonisolated func workoutSession(_ session: HKWorkoutSession, didFailWithError error: any Error) {
        Task { @MainActor in stopped(session) }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let heartRate = HKQuantityType(.heartRate), distance = HKQuantityType(.distanceWalkingRunning)
        if types.contains(heartRate), let statistics = workoutBuilder.statistics(for: heartRate),
           let value = statistics.mostRecentQuantity(), let date = statistics.mostRecentQuantityDateInterval()?.end {
            let bpm = Int(value.doubleValue(for: .count().unitDivided(by: .minute())).rounded())
            Task { @MainActor in onHeartRate(date, bpm) }
        }
        if types.contains(distance), let statistics = workoutBuilder.statistics(for: distance), let sum = statistics.sumQuantity() {
            let meters = sum.doubleValue(for: .meter()), date = statistics.endDate
            Task { @MainActor in onDistance(date, meters) }
        }
    }
}
