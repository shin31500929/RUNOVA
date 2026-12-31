import RunCore
import SwiftUI

/// 目標の入力。端末に残し、次の走行の初期値にする。
struct GoalPicker: View {
    @Binding var goal: Goal

    var body: some View {
        GoalKindPicker(goal: $goal)
        GoalAmountPicker(goal: $goal)
        PacePicker(title: "目標ペース", paceS: $goal.paceS)
    }

    private static let key = "lastGoal"

    static func lastGoal() -> Goal {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Goal.self, from: $0) }
            ?? Goal(target: .distance(meters: 5000), paceS: 360)
    }

    /// 走る前の画面の初期値。デフォルトの目標ペースがあれば、前回のペースより優先する
    static func initialGoal(defaultPaceS: Int?) -> Goal {
        var goal = lastGoal()
        if let defaultPaceS { goal.paceS = defaultPaceS }
        return goal
    }

    static func remember(_ goal: Goal) {
        UserDefaults.standard.set(try? JSONEncoder().encode(goal), forKey: key)
    }
}

/// 距離と時間のどちらを目標にするか
struct GoalKindPicker: View {
    @Binding var goal: Goal

    var body: some View {
        Picker("種類", selection: isDistance) {
            Text("距離").tag(true)
            Text("時間").tag(false)
        }
    }

    private var isDistance: Binding<Bool> {
        Binding {
            if case .distance = goal.target { true } else { false }
        } set: {
            goal.target = $0 ? .distance(meters: 5000) : .duration(seconds: 1800)
        }
    }
}

struct GoalAmountPicker: View {
    @Binding var goal: Goal

    var body: some View {
        switch goal.target {
        case .distance(let meters):
            Picker("距離", selection: Binding(get: { Int(meters) }, set: { goal.target = .distance(meters: Double($0)) })) {
                ForEach(distances(including: Int(meters)), id: \.self) { Text("\(Format.km(Double($0))) km").tag($0) }
            }
        case .duration(let seconds):
            Picker("時間", selection: Binding(get: { seconds }, set: { goal.target = .duration(seconds: $0) })) {
                ForEach(Array(stride(from: 5, through: 300, by: 5)), id: \.self) { Text("\($0)分").tag($0 * 60) }
            }
        }
    }

    /// ルートの距離など、500m 刻みでない値が入っていれば加える
    private func distances(including meters: Int) -> [Int] { Set(stride(from: 500, through: 42_000, by: 500)).union([meters]).sorted() }
}

struct PacePicker: View {
    let title: String
    @Binding var paceS: Int

    var body: some View {
        Picker(title, selection: $paceS) {
            ForEach(options, id: \.self) { Text("\(Format.pace(Double($0))) /km").tag($0) }
        }
    }

    /// サーバーは 1 秒刻みで広い範囲を受け付けるため、選択肢にない値が設定されていれば加える
    private var options: [Int] { Set(stride(from: 150, through: 720, by: 5)).union([paceS]).sorted() }
}

/// 走行中の警告。複数あるときは、記録を失うおそれが大きいものを優先する。
struct RecordingWarning: View {
    let recorder: RunRecorder

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.footnote)
        }
    }

    private var text: String? {
        if recorder.storageFailed { return "端末に保存できません。空き容量を確認してください" }
        switch recorder.gpsStatus {
        case .lost: return "GPSを受信できません"
        case .weak: return "GPSの精度が低下しています"
        case .good: break
        }
        if !recorder.isPrecise { return "「正確な位置情報」がオフです" }
        return recorder.workoutUnavailable ? "ヘルスケアを使えません。心拍数は記録されません" : nil
    }
}

extension URL {
    static var runs: URL { applicationSupportDirectory.appending(path: "Runs") }
    static var courses: URL { applicationSupportDirectory.appending(path: "Courses") }
}
