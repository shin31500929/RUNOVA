import HealthKit
import RunCore
import UIKit

/// iPhone で測った記録をヘルスケアに保存する。Watch の記録は Watch が保存するため、ここでは扱わない。
@MainActor
final class HealthExport {
    private let health = HKHealthStore()
    private let store: RunStore
    private var task: Task<Void, Never>?

    init(store: RunStore) { self.store = store }

    static func requestAuthorization() async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let workout = HKObjectType.workoutType(), route = HKSeriesType.workoutRoute()
        // ルートを付けるには、ワークアウトとルートの読み取りの許可も求めるよう Apple が定めている
        try? await HKHealthStore().requestAuthorization(toShare: [workout, route, HKQuantityType(.distanceWalkingRunning)],
                                                        read: [workout, route])
    }

    /// 走り終えた記録を保存する。失敗しても、次にアプリを開いたときに保存し直す
    func add(_ id: UUID) {
        try? store.markHealthPending(id)
        savePending()
    }

    func savePending() {
        let previous = task
        task = Task {
            await previous?.value // 同じ記録を同時に保存しない
            // 走り終えてすぐ画面を閉じても、保存し終えるまでの時間をもらう
            let background = UIApplication.shared.beginBackgroundTask()
            for id in store.pendingHealth() { await save(id) }
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    private func save(_ id: UUID) async {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        switch health.authorizationStatus(for: .workoutType()) {
        case .sharingAuthorized: break
        case .sharingDenied: return confirm(id) // 後で許可されても、許可する前の記録は保存しない
        default: return
        }
        // 画面がロックされている間は、エラーも出ずに保存されないことがある
        guard UIApplication.shared.isProtectedDataAvailable, let run = await load(id), run.isFinished,
              let workout = await saveWorkout(run) else { return }
        await health.saveRoute(of: run, to: workout)
        confirm(id)
    }

    private func confirm(_ id: UUID) { try? store.confirmHealth(id) }

    private nonisolated func load(_ id: UUID) async -> RunState? { store.load(id) }

    private func saveWorkout(_ run: RunState) async -> HKWorkout? {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .running
        configuration.locationType = .outdoor
        let builder = HKWorkoutBuilder(healthStore: health, configuration: configuration, device: .local())
        // 途中で終了して保存し直しても 2 件にならないよう、同じ識別子で新しい版として保存し、前のものと置き換える
        let version = Int(Date().timeIntervalSince1970)
        func sync(_ name: String) -> [String: Any] {
            [HKMetadataKeySyncIdentifier: "\(run.header.id.uuidString)\(name)", HKMetadataKeySyncVersion: version]
        }
        do {
            try await builder.beginCollection(at: run.header.startedAt)
            let distance = HKQuantityType(.distanceWalkingRunning)
            if health.authorizationStatus(for: distance) == .sharingAuthorized {
                let samples = run.distanceSpans.enumerated().map { index, span in
                    HKQuantitySample(type: distance, quantity: HKQuantity(unit: .meter(), doubleValue: span.meters),
                                     start: run.date(span.fromMs), end: run.date(span.toMs),
                                     device: .local(), metadata: sync("-distance-\(index)"))
                }
                if !samples.isEmpty { try await builder.addSamples(samples) }
            }
            let events = run.workoutEvents
            if !events.isEmpty { try await builder.addWorkoutEvents(events) }
            var metadata = sync("")
            metadata[HKMetadataKeyTimeZone] = run.header.timeZone
            metadata[HKMetadataKeyIndoorWorkout] = false
            try await builder.addMetadata(metadata)
            try await builder.endCollection(at: run.endedAt)
            return try await builder.finishWorkout()
        } catch {
            builder.discardWorkout()
            return nil
        }
    }
}
