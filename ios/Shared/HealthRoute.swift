import CoreLocation
import HealthKit
import RunCore

/// iPhone と Watch の両方で使う、走行の記録からヘルスケアの値への変換
extension RunState {
    func date(_ ms: Int) -> Date { header.startedAt.addingTimeInterval(Double(ms) / 1000) }

    /// 一時停止と再開
    var workoutEvents: [HKWorkoutEvent] {
        pauses.flatMap { pause in
            [(HKWorkoutEventType.pause, pause.from)] + (pause.to.map { [(HKWorkoutEventType.resume, $0)] } ?? [])
        }
        .map { HKWorkoutEvent(type: $0, dateInterval: DateInterval(start: date($1), duration: 0), metadata: nil) }
    }

    /// 距離の計算に使った位置だけ。GPS ログを消した記録では空になる
    var routeLocations: [CLLocation] {
        segments.joined().map {
            // 高度の精度は記録していないため、不明（負の値）とする
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon), altitude: $0.alt,
                       horizontalAccuracy: $0.acc, verticalAccuracy: -1, timestamp: date($0.ms))
        }
    }
}

extension HKHealthStore {
    /// 保存済みのワークアウトにルートを付ける。許可がないか失敗したときは、ルートのないワークアウトのまま残す
    func saveRoute(of run: RunState, to workout: HKWorkout) async {
        let locations = run.routeLocations
        guard !locations.isEmpty, authorizationStatus(for: HKSeriesType.workoutRoute()) == .sharingAuthorized else { return }
        let builder = HKWorkoutRouteBuilder(healthStore: self, device: .local())
        do {
            for start in stride(from: 0, to: locations.count, by: 1000) {
                try await builder.insertRouteData(Array(locations[start..<min(start + 1000, locations.count)]))
            }
            _ = try await builder.finishRoute(with: workout, metadata: nil)
        } catch {
            builder.discard()
        }
    }
}
