import RunCore
import SwiftUI

/// 目標の 3 項目を横に並べる。押すと選択肢が出る
struct GoalPills: View {
    @Binding var goal: Goal
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            switch goal.target {
            case .distance(let meters):
                pill("目標の種類", "距離") { GoalKindPicker(goal: $goal) }
                pill("距離", Format.km(meters), "km") { GoalAmountPicker(goal: $goal) }
            case .duration(let seconds):
                pill("目標の種類", "時間") { GoalKindPicker(goal: $goal) }
                pill("時間", "\(seconds / 60)", "分") { GoalAmountPicker(goal: $goal) }
            }
            pill("目標ペース", Format.pace(Double(goal.paceS)), "/km") { PacePicker(title: "目標ペース", paceS: $goal.paceS) }
        }
    }

    private func pill(_ name: String, _ value: String, _ unit: String = "", @ViewBuilder picker: () -> some View) -> some View {
        Menu { picker().pickerStyle(.inline).labelsHidden() } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(value).font(.headline.monospacedDigit()).foregroundStyle(Color.primary)
                    if !unit.isEmpty { Text(unit).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(value + unit)
    }
}
