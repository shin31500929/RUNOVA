import MapKit
import RunCore
import SwiftUI

/// 「走る」タブの先頭に置く、ルートのカード。
/// 選んでいなければ、近くの地図を見せてルート作成へ誘う。選んでいれば、そのルートを見せる
struct CourseSection: View {
    let courses: CourseLibrary
    /// 希望に距離がないとき、ルートの長さに使う
    let goal: Goal
    let onCreate: () -> Void

    var body: some View {
        Section {
            if let course = courses.selected {
                card(title: course.name, detail: "\(Format.km(course.distanceM)) km") {
                    Map(initialPosition: .rect(course.path.mapRect), interactionModes: []) { CourseLine(path: course.path) }.id(course.id)
                }
                .listRowInsets(EdgeInsets())
                .accessibilityElement(children: .combine)
                Button("新しいルートを作る", systemImage: "plus", action: onCreate)
            } else {
                Button(action: onCreate) {
                    card(title: "ルートを作る", detail: "\(lengthText)のルートを3案から選べます", showsPlus: true) {
                        Map(initialPosition: .userLocation(fallback: .automatic), interactionModes: []) { UserAnnotation() }
                    }
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("ルートを作る")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onCreate() }
            }
            if !courses.courses.isEmpty {
                NavigationLink { CourseList(courses: courses, goal: goal) } label: {
                    LabeledContent { Text("\(courses.courses.count)件") } label: { Label("保存したルート", systemImage: "list.bullet") }
                }
            }
        }
    }

    private var lengthText: String {
        switch goal.target {
        case .distance(let meters): "\(Format.km(meters)) km"
        case .duration(let seconds): "\(seconds / 60)分"
        }
    }

    private func card(title: String, detail: String, showsPlus: Bool = false, @ViewBuilder map: () -> some View) -> some View {
        map()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(height: 190)
            .overlay(alignment: .bottom) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.title3.bold()).lineLimit(1)
                        Text(detail).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer()
                    if showsPlus { Image(systemName: "plus.circle.fill").font(.largeTitle).foregroundStyle(.white, .tint) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial)
            }
            .contentShape(.rect)
    }
}

/// 作ったルートの一覧。選ぶと「走る」に戻る
private struct CourseList: View {
    let courses: CourseLibrary
    let goal: Goal
    @Environment(\.dismiss) private var dismiss
    @State private var isEditing = false
    @State private var deletionFailed = false

    var body: some View {
        List {
            Section {
                Button { isEditing = true } label: { Label("新しいルートを作る", systemImage: "plus") }
            }
            Section {
                row(nil)
                ForEach(courses.courses) { row($0) }
                    .onDelete { offsets in
                        do { for course in offsets.map({ courses.courses[$0] }) { try courses.delete(course) } } catch { deletionFailed = true }
                    }
            } footer: {
                Text("ルートはこの端末にだけ保存されます。左にスワイプすると削除できます。")
            }
        }
        .navigationTitle("ルート")
        .navigationBarTitleDisplayMode(.inline)
        .alert("削除できませんでした", isPresented: $deletionFailed) {} message: { Text("もう一度お試しください") }
        .fullScreenCover(isPresented: $isEditing) { CourseEditor(courses: courses, goal: goal) { dismiss() } }
    }

    private func row(_ course: Course?) -> some View {
        let isSelected = courses.selected?.id == course?.id
        return Button {
            courses.select(course)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                if let course {
                    if let outline = RouteOutline([course.path.map { ($0.lat, $0.lon) }]) {
                        outline.stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).frame(width: 36, height: 36)
                    }
                    VStack(alignment: .leading) {
                        Text(course.name)
                        Text("\(Format.km(course.distanceM)) km").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                } else {
                    Text("ルートなしで走る")
                }
                Spacer()
                if isSelected { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true) }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 計測中に見る、選んだルートと今いる場所
struct CourseMap: View {
    let course: Course
    @State private var position = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var showsAll = false

    var body: some View {
        Map(position: $position) {
            CourseLine(path: course.path)
            UserAnnotation()
        }
        .overlay(alignment: .topTrailing) {
            Button {
                showsAll.toggle()
                withAnimation { position = showsAll ? .rect(course.path.mapRect) : .userLocation(fallback: .automatic) }
            } label: {
                Image(systemName: showsAll ? "location.fill" : "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
            }
            .background(.regularMaterial, in: .circle)
            .padding(8)
            .accessibilityLabel(showsAll ? "今いる場所を見る" : "ルート全体を見る")
        }
        .clipShape(.rect(cornerRadius: 16))
    }
}

/// ルートの線と、スタート、ゴール
struct CourseLine: MapContent {
    let path: [Coordinate]

    var body: some MapContent {
        if path.count > 1, let start = path.first, let goal = path.last {
            MapPolyline(coordinates: path.map(\.location)).stroke(.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            // 1 周して戻るルートでは、重なるゴールを出さない
            if start.distance(to: goal) > 30 {
                Annotation("", coordinate: goal.location) { Circle().fill(.red).stroke(.white, lineWidth: 3).frame(width: 14, height: 14).accessibilityLabel("ゴール") }
            }
            Annotation("", coordinate: start.location) { Circle().fill(.green).stroke(.white, lineWidth: 3).frame(width: 14, height: 14).accessibilityLabel("スタート") }
        }
    }
}

extension Coordinate {
    nonisolated var location: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

extension [Coordinate] {
    /// 線が端に付かないよう、少し広げた範囲
    var mapRect: MKMapRect {
        let rect = MKPolyline(coordinates: map(\.location), count: count).boundingMapRect
        let margin = Swift.max(rect.width, rect.height, 500) * 0.15
        return rect.insetBy(dx: -margin, dy: -margin)
    }
}
