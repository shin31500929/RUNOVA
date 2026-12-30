import RunCore
import SwiftUI

@main
struct RUNOVAApp: App {
    // Watch からの記録はアプリがバックグラウンドで起動したときにも届くため、画面より先に受信を始める
    @State private var library: RunLibrary
    @State private var recorder: RunRecorder
    @State private var courses: CourseLibrary
    @State private var showsSplash: Bool
    private let sync: ServerSync?
    @State private var social: Social?
    private let health: HealthExport
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store: RunStore, courseStore: CourseStore
        do {
            store = try RunStore(directory: .runs)
            courseStore = try CourseStore(directory: .courses)
        } catch { fatalError("保存先を作れません: \(error)") }
        let library = RunLibrary(store: store), recorder = RunRecorder(store: store), sync = ServerSync.make(store: store)
        let health = HealthExport(store: store)
        let courses = CourseLibrary(store: courseStore, user: sync?.userID ?? store.lastUser)
        library.onImport = { sync?.sync() }
        library.onDelete = { sync?.sync() }
        sync?.onForget = { [weak library] in library?.deleteFromWatch($0) }
        sync?.onAccountDeletion = { [weak courses] in try courses?.forget($0, deletingCourses: $1) }
        library.sendToWatch(WatchContext(defaultPaceS: sync?.defaultTargetPaceS))
        sync?.onDefaultPaceChange = { [weak library] in library?.sendToWatch(WatchContext(defaultPaceS: $0)) }
        sync?.onChange = { [weak library] in library?.reload() }
        recorder.onFinish = { [weak library] id in
            health.add(id)
            library?.reload()
            sync?.sync()
        }
        self.sync = sync
        _social = State(initialValue: sync.map(Social.init))
        self.health = health
        _library = State(initialValue: library)
        _courses = State(initialValue: courses)
        _recorder = State(initialValue: recorder)
        // 走行中に終了してしまったときは、待たせずに再開できるようにする
        _showsSplash = State(initialValue: recorder.unfinished == nil)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView(library: library, recorder: recorder, courses: courses, sync: sync, social: social).accessibilityHidden(asksForLogin)
                // 計測やアカウント削除の画面を閉じないよう、タブと入れ替えずに重ねる
                if asksForLogin, let sync { LoginView(sync: sync).transition(.opacity) }
                if showsSplash {
                    SplashView { withAnimation(.easeOut(duration: 0.25)) { showsSplash = false } }.zIndex(1)
                }
            }
            .animation(.easeOut(duration: 0.25), value: asksForLogin)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            sync?.sync()
            health.savePending()
            Task { await social?.refreshFollows() }
        }
    }

    /// 送信先のないビルドでは求めない。走行中に終了してしまった記録は、ログインが切れていても先に再開か保存ができる
    private var asksForLogin: Bool {
        guard let sync else { return false }
        return !sync.isLoggedIn && (recorder.unfinished == nil || recorder.phase != .idle)
    }
}
