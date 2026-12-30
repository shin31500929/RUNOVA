import RunCore
import SwiftUI

/// カウントダウンから保存まで。タブの上に重ねて出し、終わると RootView が閉じる
struct RecordView: View {
    let recorder: RunRecorder
    /// 走る前に選んだルート
    let course: Course?
    @State private var confirmsFinish = false

    var body: some View {
        switch recorder.phase {
        case .idle: Color.clear // 閉じる途中
        case .countdown(let second):
            VStack(spacing: 40) {
                Text("\(second)").font(.system(size: 180, weight: .bold, design: .rounded))
                Button("やめる", role: .cancel) { recorder.cancelCountdown() }.controlSize(.large)
            }
        case .recording: recording
        case .saving: ProgressView("保存しています")
        }
    }

    @ViewBuilder private var recording: some View {
        if let state = recorder.state {
            VStack(spacing: 28) {
                RecordingWarning(recorder: recorder)
                if let course { CourseMap(course: course) } else { Spacer() }
                metric("km", Format.km(state.distanceM), size: 96)
                HStack {
                    metric("時間", Format.duration(ms: state.movingMs(at: recorder.nowMs)), size: 40)
                    metric("今のペース", Format.pace(state.currentPaceS(at: recorder.nowMs)), size: 40)
                    metric("平均ペース", Format.pace(state.averagePaceS), size: 40)
                }
                ProgressView(value: min(1, state.header.goal.progress(distanceM: state.distanceM, movingMs: state.movingMs(at: recorder.nowMs))))
                if course == nil { Spacer() }
                HStack(spacing: 16) {
                    Button { recorder.togglePause() } label: {
                        Label(recorder.isPaused ? "再開" : "一時停止", systemImage: recorder.isPaused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { confirmsFinish = true } label: { Label("終了", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).tint(.red)
                }
                .controlSize(.large)
            }
            .padding()
            .confirmationDialog("走行を終了しますか？", isPresented: $confirmsFinish, titleVisibility: .visible) {
                Button("終了して保存", role: .destructive) { Task { await recorder.finish() } }
            }
        }
    }

    private func metric(_ title: String, _ value: String, size: CGFloat) -> some View {
        VStack {
            Text(value).font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
