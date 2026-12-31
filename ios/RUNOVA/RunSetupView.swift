import RunCore
import SwiftUI

/// 「走る」タブ。目標を決めて計測を始める。途中で終わった記録があれば、先に再開か保存をする。
struct RunSetupView: View {
    let recorder: RunRecorder
    let courses: CourseLibrary
    let library: RunLibrary
    let defaultPaceS: Int?
    /// ログインの画面が重なっている間は、許可を求めない
    let isReady: Bool
    @State private var goal: Goal
    @State private var isCreatingCourse = false

    init(recorder: RunRecorder, courses: CourseLibrary, library: RunLibrary, defaultPaceS: Int?, isReady: Bool) {
        self.recorder = recorder
        self.courses = courses
        self.library = library
        self.defaultPaceS = defaultPaceS
        self.isReady = isReady
        _goal = State(initialValue: GoalPicker.initialGoal(defaultPaceS: defaultPaceS))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let run = recorder.unfinished { unfinished(run) }
                    CourseSection(courses: courses, goal: goal) { isCreatingCourse = true }
                    startButton
                    GoalPills(goal: $goal)
                    NavigationLink { StatsView(runs: library.runs) } label: { WeekCard(runs: library.runs) }.buttonStyle(.plain)
                }
                .padding([.horizontal, .bottom])
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("走る")
        }
        .fullScreenCover(isPresented: $isCreatingCourse) { CourseEditor(courses: courses, goal: goal) }
        // タブを開いたままログインやプロフィールで変わったとき。ほかの項目は選んだまま残す
        .onChange(of: defaultPaceS) { goal.paceS = GoalPicker.initialGoal(defaultPaceS: defaultPaceS).paceS }
        // ルートを選んだら、その距離を目標にする。後から変えてもよい
        .onChange(of: courses.selected) { _, course in if let course { goal.target = .distance(meters: course.goalDistanceM) } }
        .task(id: isReady && recorder.unfinished == nil) { if isReady, recorder.unfinished == nil { await recorder.requestPermissions() } }
    }

    private func unfinished(_ run: RunState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("途中の記録があります").font(.headline)
            Text("\(Format.km(run.distanceM)) km · \(Format.duration(ms: run.movingMs))").monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button { Task { await recorder.continueUnfinished() } } label: { Text("続ける").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { Task { await recorder.saveUnfinished() } } label: { Text("ここまでで保存").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .disabled(recorder.phase != .idle)
    }

    @ViewBuilder private var startButton: some View {
        Button {
            GoalPicker.remember(goal)
            recorder.start(goal: goal)
        } label: {
            Label("スタート", systemImage: "figure.run").font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(!recorder.canStart || recorder.unfinished != nil || recorder.phase != .idle)
        if recorder.authorization == .denied || recorder.authorization == .restricted {
            Text("走るには、設定アプリで位置情報を許可してください").font(.footnote).foregroundStyle(.secondary)
        } else if recorder.storageFailed {
            Text("端末に保存できません。空き容量を確認してください").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
