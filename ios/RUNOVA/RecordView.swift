import RunCore
import SwiftUI

struct RecordView: View {
    let recorder: RunRecorder
    @Environment(\.dismiss) private var dismiss
    @State private var goal: Goal
    @State private var confirmsFinish = false

    init(recorder: RunRecorder, defaultPaceS: Int?) {
        self.recorder = recorder
        var goal = GoalPicker.lastGoal()
        if let defaultPaceS { goal.paceS = defaultPaceS }
        _goal = State(initialValue: goal)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch recorder.phase {
                case .idle: setup
                case .countdown(let second):
                    VStack(spacing: 40) {
                        Text("\(second)").font(.system(size: 180, weight: .bold, design: .rounded))
                        Button("やめる", role: .cancel) { recorder.cancelCountdown() }.controlSize(.large)
                    }
                case .recording: recording
                case .saving: ProgressView("保存しています")
                }
            }
            .toolbar {
                if recorder.phase == .idle { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
            }
        }
        .onChange(of: recorder.phase) { old, new in
            // 保存は一瞬で終わり、saving を経ずに変わって見えることがある
            if old == .recording || old == .saving, new == .idle { dismiss() }
        }
    }

    private var setup: some View {
        Form {
            Section("目標") { GoalPicker(goal: $goal) }
            Section {
                Button {
                    GoalPicker.remember(goal)
                    recorder.start(goal: goal)
                } label: {
                    Label("スタート", systemImage: "figure.run").font(.headline).frame(maxWidth: .infinity)
                }
                .disabled(!recorder.canStart)
            } footer: {
                if recorder.authorization == .denied || recorder.authorization == .restricted {
                    Text("走るには、設定アプリで位置情報を許可してください")
                } else if recorder.storageFailed {
                    Text("端末に保存できません。空き容量を確認してください")
                }
            }
        }
        .navigationTitle("走る")
        .task { await recorder.requestPermissions() }
    }

    @ViewBuilder private var recording: some View {
        if let state = recorder.state {
            VStack(spacing: 28) {
                RecordingWarning(recorder: recorder)
                Spacer()
                metric("km", Format.km(state.distanceM), size: 96)
                HStack {
                    metric("時間", Format.duration(ms: state.movingMs(at: recorder.nowMs)), size: 40)
                    metric("今のペース", Format.pace(state.currentPaceS(at: recorder.nowMs)), size: 40)
                    metric("平均ペース", Format.pace(state.averagePaceS), size: 40)
                }
                ProgressView(value: min(1, state.header.goal.progress(distanceM: state.distanceM, movingMs: state.movingMs(at: recorder.nowMs))))
                Spacer()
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
