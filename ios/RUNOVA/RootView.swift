import RunCore
import SwiftUI

/// 画面下の 3 つのタブ。計測中は、タブを隠して計測の画面だけを見せる。
struct RootView: View {
    let library: RunLibrary
    let recorder: RunRecorder
    let courses: CourseLibrary
    let sync: ServerSync?
    let social: Social?
    @State private var tab = AppTab.run
    @State private var showsRecording = false

    private enum AppTab { case timeline, run, profile }

    var body: some View {
        TabView(selection: $tab) {
            Tab("タイムライン", systemImage: "house", value: AppTab.timeline) { TimelineTab(social: social) }
            Tab("走る", systemImage: "figure.run", value: AppTab.run) { RunSetupView(recorder: recorder, courses: courses, library: library, defaultPaceS: sync?.defaultTargetPaceS, isReady: sync?.isLoggedIn != false) }
            Tab("プロフィール", systemImage: "person.crop.circle", value: AppTab.profile) { AccountView(library: library, sync: sync, social: social) }
                .badge(social?.follows?.requests.count ?? 0) // 届いたフォローの申請
        }
        .fullScreenCover(isPresented: $showsRecording) { RecordView(recorder: recorder, course: courses.selected) }
        .onChange(of: recorder.phase) { old, new in
            switch new {
            case .countdown, .recording: showsRecording = true
            case .saving: break
            case .idle:
                showsRecording = false
                if case .countdown = old { return }
                // 保存できたら、いま走った記録を見せる。できなければ、もう一度保存できる画面に残る
                if recorder.unfinished == nil { tab = .profile }
            }
        }
        .onChange(of: sync?.isLoggedIn) { _, isLoggedIn in
            social?.reset()
            guard isLoggedIn == true else { return }
            courses.use(sync?.userID)
            tab = .run // ログインし直したら、最初の画面から始める
            Task { await social?.refreshFollows() }
        }
    }
}
