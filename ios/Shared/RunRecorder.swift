import CoreLocation
import CoreMotion
import Foundation
import Observation
import RunCore
#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

/// 1 回の走行を記録する。センサーの値はすべてイベントとして端末に追記する。
@MainActor @Observable
final class RunRecorder: NSObject {
    enum Phase: Equatable { case idle, countdown(Int), recording, saving }

    private(set) var phase = Phase.idle
    private(set) var state: RunState?
    private(set) var nowMs = 0
    private(set) var gpsStatus = GPSStatus.good
    private(set) var storageFailed = false
    /// HealthKit を使えず、位置情報だけで記録している
    private(set) var workoutUnavailable = false
    private(set) var authorization: CLAuthorizationStatus
    private(set) var isPrecise = true
    /// 異常終了で途中になっている記録
    private(set) var unfinished: RunState?

    @ObservationIgnored var onFinish: (UUID) -> Void = { _ in }
    @ObservationIgnored private let store: RunStore
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let pedometer = CMPedometer()
    @ObservationIgnored private var journal: Journal?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var nextBatteryMs = 0
    @ObservationIgnored private var goalAnnounced = false
    #if os(watchOS)
    @ObservationIgnored private let workout = WorkoutController()
    #endif

    init(store: RunStore) {
        self.store = store
        authorization = location.authorizationStatus
        unfinished = store.all().first { !$0.isFinished }
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.distanceFilter = kCLDistanceFilterNone
        location.activityType = .fitness
        #if os(watchOS)
        workout.onHeartRate = { [weak self] date, bpm in
            guard let self, let ms = self.ms(date) else { return }
            self.record(.heartRate(ms: ms, bpm: bpm))
        }
        workout.onDistance = { [weak self] date, meters in
            guard let self, let ms = self.ms(date) else { return }
            self.record(.systemDistance(ms: ms, meters: meters))
        }
        workout.onUnavailable = { [weak self] in self?.workoutUnavailable = true }
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        #else
        location.pausesLocationUpdatesAutomatically = false
        UIDevice.current.isBatteryMonitoringEnabled = true
        #endif
    }

    var canStart: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }
    var isPaused: Bool { state?.isPaused ?? false }

    func requestPermissions() async {
        if authorization == .notDetermined { location.requestWhenInUseAuthorization() }
        #if os(watchOS)
        await workout.requestAuthorization()
        #endif
    }

    // MARK: 操作

    func start(goal: Goal) {
        guard phase == .idle, canStart, unfinished == nil else { return }
        phase = .countdown(5)
        startLocation() // 数え終わるまでに GPS を安定させる
        #if os(watchOS)
        workout.prepare()
        #endif
        countdown = Task {
            for second in stride(from: 5, to: 0, by: -1) {
                phase = .countdown(second)
                Haptic.tick.play()
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            begin(goal: goal)
        }
    }

    func cancelCountdown() {
        guard case .countdown = phase else { return }
        countdown?.cancel()
        stopSensors()
        #if os(watchOS)
        workout.discard()
        #endif
        phase = .idle
    }

    private func begin(goal: Goal) {
        #if os(watchOS)
        let device = Device.watch
        #else
        let device = Device.iphone
        #endif
        let header = RunHeader(device: device, startedAt: Date(), goal: goal)
        do {
            journal = try store.create(header)
        } catch {
            storageFailed = true
            cancelCountdown()
            return
        }
        goalAnnounced = false
        run(RunState(header: header))
        #if os(watchOS)
        workout.start(at: header.startedAt)
        #endif
        Haptic.start.play()
    }

    func togglePause() {
        guard phase == .recording, let ms = ms(Date()) else { return }
        let resuming = isPaused
        record(resuming ? .resume(ms: ms) : .pause(ms: ms))
        flush(force: true)
        #if os(watchOS)
        workout.setPaused(!resuming)
        #endif
        Haptic.tick.play()
    }

    func finish() async {
        guard phase == .recording, let ms = ms(Date()) else { return }
        phase = .saving
        stopSensors()
        record(.end(ms: ms))
        flush(force: true)
        await close(endedAt: Date())
    }

    /// 異常終了した記録の続きから計測する
    func continueUnfinished() async {
        guard phase == .idle, let run = unfinished else { return }
        do { journal = try store.reopen(run.header.id) } catch { storageFailed = true; return }
        unfinished = nil
        goalAnnounced = run.goalReached
        self.run(run)
        if let ms = ms(Date()) { record(.recovered(ms: ms)) }
        flush(force: true)
        startLocation()
        #if os(watchOS)
        await workout.recoverOrStart(paused: run.isPaused)
        #endif
    }

    #if os(watchOS)
    /// 走行中に落ちた後、watchOS に起動し直されたとき
    func recoverAfterCrash() async {
        if unfinished != nil { return await continueUnfinished() }
        // 記録は保存済みで、ワークアウトの終了だけが残っている
        if phase == .idle, await workout.recover() { await workout.finish(at: Date(), pauses: []) }
    }
    #endif

    /// 異常終了した記録を、残っているところまでで保存する
    func saveUnfinished() async {
        guard phase == .idle, let run = unfinished else { return }
        phase = .saving
        do { journal = try store.reopen(run.header.id) } catch { storageFailed = true; phase = .idle; return }
        unfinished = nil
        state = run
        record(.end(ms: run.lastMs))
        flush(force: true)
        #if os(watchOS)
        await workout.recover()
        #endif
        await close(endedAt: run.endedAt)
    }

    private func close(endedAt: Date) async {
        #if os(watchOS)
        await workout.finish(at: endedAt, pauses: state.map { run in
            let date = { (ms: Int) in run.header.startedAt.addingTimeInterval(Double(ms) / 1000) }
            return run.pauses.map { (date($0.from), $0.to.map(date)) }
        } ?? [])
        #endif
        // 最後の書き込みに失敗していたら、閉じる前にもう一度試す
        if storageFailed { flush(force: true) }
        let id = state?.header.id
        journal = nil
        state = nil
        phase = .idle
        Haptic.stop.play()
        if storageFailed {
            unfinished = store.all().first { !$0.isFinished }
        } else if let id {
            onFinish(id)
        }
    }

    // MARK: 記録

    private func run(_ state: RunState) {
        self.state = state
        nowMs = ms(Date()) ?? 0
        nextBatteryMs = 0
        gpsStatus = .good
        workoutUnavailable = false
        phase = .recording
        // 別のスレッドで呼び返されるので、メインの処理とみなされないよう @Sendable を付ける
        pedometer.startUpdates(from: Date()) { @Sendable [weak self] data, _ in
            guard let data, let cadence = data.currentCadence?.doubleValue else { return }
            let date = data.endDate
            Task { @MainActor in
                guard let self, self.phase == .recording, let ms = self.ms(date) else { return }
                self.record(.cadence(ms: ms, spm: (cadence * 600).rounded() / 10))
            }
        }
        clock = Task {
            while !Task.isCancelled {
                tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func tick() {
        guard phase == .recording, let ms = ms(Date()) else { return }
        nowMs = ms
        if ms >= nextBatteryMs {
            nextBatteryMs = ms + 60_000
            #if os(watchOS)
            let level = Double(WKInterfaceDevice.current().batteryLevel)
            #else
            let level = Double(UIDevice.current.batteryLevel)
            #endif
            if level >= 0 { record(.battery(ms: ms, level: level)) }
        }
        flush()
        let status = state?.gpsStatus(at: ms) ?? .good
        if status != gpsStatus {
            gpsStatus = status
            if status != .good { Haptic.warning.play() }
        }
        if !goalAnnounced, let state,
           state.header.goal.progress(distanceM: state.distanceM, movingMs: state.movingMs(at: ms)) >= 1 {
            goalAnnounced = true
            Haptic.goal.play()
        }
    }

    private func ms(_ date: Date) -> Int? {
        state.map { Int((date.timeIntervalSince($0.header.startedAt) * 1000).rounded()) }
    }

    private func record(_ event: Event) {
        state?.apply(event)
        do { try journal?.append(event) } catch { storageFailed = true }
    }

    private func flush(force: Bool = false) {
        do {
            try force ? journal?.flush() : journal?.flushIfNeeded()
            if journal != nil { storageFailed = false }
        } catch {
            storageFailed = true
        }
    }

    private func startLocation() {
        location.allowsBackgroundLocationUpdates = true
        location.startUpdatingLocation()
    }

    private func stopSensors() {
        clock?.cancel()
        pedometer.stopUpdates()
        location.stopUpdatingLocation()
        location.allowsBackgroundLocationUpdates = false
    }

    private func receive(_ locations: [CLLocation]) {
        guard phase == .recording else { return }
        for location in locations {
            guard let ms = ms(location.timestamp), ms >= 0 else { continue }
            record(.fix(Fix(ms: ms, lat: location.coordinate.latitude, lon: location.coordinate.longitude,
                            alt: location.altitude, acc: location.horizontalAccuracy)))
        }
    }
}

extension RunRecorder: CLLocationManagerDelegate {
    // CLLocationManager は、作られたスレッド（ここではメイン）で呼び返す
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { receive(locations) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        // 一時的な失敗でも更新は続く。届かない状態は gpsStatus で知らせる
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus, precise = manager.accuracyAuthorization == .fullAccuracy
        MainActor.assumeIsolated {
            authorization = status
            isPrecise = precise
        }
    }
}
