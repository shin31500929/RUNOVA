import RunCore
import SwiftUI

/// 走行の数値の見せ方。値を上に大きく、名前を下に小さく置く
struct Figure: View {
    let name: String
    let value: String
    var unit = ""

    var body: some View {
        VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.headline.monospacedDigit())
                if !unit.isEmpty { Text(unit).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// 数値を同じ幅で横に並べ、間を線で区切る
struct FigureColumns<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            Group(subviews: content) { columns in
                ForEach(columns) { column in
                    if column.id != columns.first?.id { Divider() }
                    column
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 画面でいちばん見せたい数値
struct HeroFigure: View {
    let value: String
    let unit: String
    @ScaledMetric(relativeTo: .largeTitle) private var size = 56

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
            Text(unit).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.5)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// 灰色の背景に置く白いカード
    func card() -> some View { background(Color(.secondarySystemGroupedBackground)).clipShape(.rect(cornerRadius: 22)) }
}

/// 距離。数字を目立たせ、単位は控えめにする
struct Distance: View {
    let meters: Double
    let size: Font.TextStyle

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(Format.km(meters)).font(.system(size, design: .rounded, weight: .bold).monospacedDigit())
            Text("km").font(.subheadline.weight(.semibold)).opacity(0.7)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

extension Date {
    /// 走った土地の日時。「12月29日(火) 7:20」のように出し、今年でなければ年も付ける
    func runDate(in timeZone: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
        var style = Date.FormatStyle.dateTime.month().day().weekday().hour().minute()
        if !calendar.isDate(self, equalTo: .now, toGranularity: .year) { style = style.year() }
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = Locale(identifier: "ja_JP") // 画面の言葉は日本語だけなので、日付もそろえる
        return formatted(style)
    }
}
