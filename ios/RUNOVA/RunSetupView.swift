import RunCore
import SwiftUI

/// 「走る」タブ。目標を決めて計測を始める。途中で終わった記録があれば、先に再開か保存をする。
struct RunSetupView: View {
    let recorder: RunRecorder
    let defaultPaceS: Int?
    /// ログインの画面が重なっている間は、許可を求めない
    let isReady: Bool
    @State private var goal: Goal

    init(recorder: RunRecorder, defaultPaceS: Int?, isReady: Bool) {
        self.recorder = recorder
        self.defaultPaceS = defaultPaceS
        self.isReady = isReady
        _goal = State(initialValue: GoalPicker.initialGoal(defaultPaceS: defaultPaceS))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let run = recorder.unfinished {
                    Section("途中の記録があります") {
                        LabeledContent("\(Format.km(run.distanceM)) km", value: Format.duration(ms: run.movingMs)).monospacedDigit()
                        Button("続ける") { Task { await recorder.continueUnfinished() } }
                        Button("ここまでで保存") { Task { await recorder.saveUnfinished() } }
                    }
                    .disabled(recorder.phase != .idle)
                }
                Section("目標") { GoalPicker(goal: $goal) }
                Section {
                    Button {
                        GoalPicker.remember(goal)
                        recorder.start(goal: goal)
                    } label: {
                        Label("スタート", systemImage: "figure.run").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!recorder.canStart || recorder.unfinished != nil || recorder.phase != .idle)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    if recorder.authorization == .denied || recorder.authorization == .restricted {
                        Text("走るには、設定アプリで位置情報を許可してください")
                    } else if recorder.storageFailed {
                        Text("端末に保存できません。空き容量を確認してください")
                    }
                }
            }
            .navigationTitle("走る")
        }
        // タブを開いたままログインやプロフィールで変わったとき。ほかの項目は選んだまま残す
        .onChange(of: defaultPaceS) { goal.paceS = GoalPicker.initialGoal(defaultPaceS: defaultPaceS).paceS }
        .task(id: isReady && recorder.unfinished == nil) { if isReady, recorder.unfinished == nil { await recorder.requestPermissions() } }
    }
}
