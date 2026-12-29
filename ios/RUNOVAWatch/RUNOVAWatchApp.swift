import RunCore
import SwiftUI
import WatchKit

final class AppDelegate: NSObject, WKApplicationDelegate {
    let store: RunStore
    let recorder: RunRecorder
    let sync: PhoneSync

    override init() {
        do { store = try RunStore(directory: .runs) } catch { fatalError("保存先を作れません: \(error)") }
        recorder = RunRecorder(store: store)
        sync = PhoneSync(store: store)
        super.init()
        recorder.onFinish = { [sync] _ in sync.sendPending() }
    }

    func applicationDidBecomeActive() { sync.sendPending() }

    /// 走行中に落ちると、watchOS がアプリを起動し直してここを呼ぶ
    func handleActiveWorkoutRecovery() {
        Task { await recorder.recoverAfterCrash() }
    }
}

@main
struct RUNOVAWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup { WatchRootView(recorder: delegate.recorder, sync: delegate.sync) }
    }
}
