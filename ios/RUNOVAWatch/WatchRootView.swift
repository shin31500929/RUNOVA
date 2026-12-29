import RunCore
import SwiftUI

struct WatchRootView: View {
    let recorder: RunRecorder
    let sync: PhoneSync

    var body: some View {
        switch recorder.phase {
        case .idle:
            if let run = recorder.unfinished { RecoveryView(recorder: recorder, run: run) } else { SetupView(recorder: recorder, defaultPaceS: sync.defaultPaceS) }
        case .countdown(let second):
            VStack {
                Text("\(second)").font(.system(size: 90, weight: .bold, design: .rounded)).contentTransition(.numericText())
                Button("やめる", role: .cancel) { recorder.cancelCountdown() }
            }
        case .recording: RecordingView(recorder: recorder)
        case .saving: ProgressView("保存しています")
        }
    }
}

private struct SetupView: View {
    let recorder: RunRecorder
    let defaultPaceS: Int?
    @State private var goal: Goal

    init(recorder: RunRecorder, defaultPaceS: Int?) {
        self.recorder = recorder
        self.defaultPaceS = defaultPaceS
        _goal = State(initialValue: GoalPicker.initialGoal(defaultPaceS: defaultPaceS))
    }

    var body: some View {
        NavigationStack {
            Form {
                Button {
                    GoalPicker.remember(goal)
                    recorder.start(goal: goal)
                } label: {
                    Label("スタート", systemImage: "figure.run").frame(maxWidth: .infinity)
                }
                .listItemTint(.green)
                .disabled(!recorder.canStart)
                if recorder.authorization == .denied || recorder.authorization == .restricted {
                    Text("設定で位置情報を許可してください").font(.footnote)
                }
                if recorder.storageFailed { Text("端末に保存できません。空き容量を確認してください").font(.footnote) }
                GoalPicker(goal: $goal)
            }
            .navigationTitle("RUNOVA")
        }
        // この画面を開いている間に iPhone で変わったとき。ほかの項目は選んだまま残す
        .onChange(of: defaultPaceS) { goal.paceS = GoalPicker.initialGoal(defaultPaceS: defaultPaceS).paceS }
        .task { await recorder.requestPermissions() }
    }
}

private struct RecoveryView: View {
    let recorder: RunRecorder
    let run: RunState

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("途中の記録があります").font(.headline)
                Text("\(Format.km(run.distanceM)) km · \(Format.duration(ms: run.movingMs))").monospacedDigit()
                Button("続ける") { Task { await recorder.continueUnfinished() } }.tint(.green)
                Button("ここまでで保存") { Task { await recorder.saveUnfinished() } }
            }
        }
    }
}

private struct RecordingView: View {
    let recorder: RunRecorder
    @State private var confirmsFinish = false

    var body: some View {
        TabView {
            metrics
            controls
        }
        .tabViewStyle(.verticalPage)
    }

    @ViewBuilder private var metrics: some View {
        if let state = recorder.state {
            VStack(alignment: .leading, spacing: 2) {
                RecordingWarning(recorder: recorder)
                Text(Format.duration(ms: state.movingMs(at: recorder.nowMs))).foregroundStyle(recorder.isPaused ? .gray : .yellow)
                Text("\(Format.km(state.distanceM)) km")
                Text("\(Format.pace(state.currentPaceS(at: recorder.nowMs))) /km")
                HStack {
                    Label(recent(state.heartRates.last?.ms) ? "\(state.heartRates.last!.bpm)" : "--", systemImage: "heart.fill")
                    Label(recent(state.cadences.last?.ms) ? "\(Int(state.cadences.last!.spm))" : "--", systemImage: "shoeprints.fill")
                }
                .font(.title3)
            }
            .font(.system(.title, design: .rounded).monospacedDigit())
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 10) // 右端のページ印と重ねない
        }
    }

    /// 古い値を今の値のように見せない
    private func recent(_ ms: Int?) -> Bool { ms.map { recorder.nowMs - $0 < 20_000 } ?? false }

    private var controls: some View {
        VStack {
            Button(recorder.isPaused ? "再開" : "一時停止", systemImage: recorder.isPaused ? "play.fill" : "pause.fill") { recorder.togglePause() }
                .tint(.yellow)
            Button("終了", systemImage: "stop.fill") { confirmsFinish = true }.tint(.red)
        }
        .confirmationDialog("走行を終了しますか？", isPresented: $confirmsFinish) {
            Button("終了して保存", role: .destructive) { Task { await recorder.finish() } }
        }
    }
}
