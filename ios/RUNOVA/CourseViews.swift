import MapKit
import RunCore
import SwiftUI

/// 「走る」タブに置く、ルートの選択
struct CourseSection: View {
    let courses: CourseLibrary
    /// 希望に距離がないとき、ルートの距離に使う
    let goal: Goal
    let onCreate: () -> Void

    var body: some View {
        Section {
            if let course = courses.selected {
                Map(initialPosition: .rect(course.path.mapRect), interactionModes: []) { CourseLine(path: course.path) }
                    .id(course.id)
                    .frame(height: 150)
                    .allowsHitTesting(false)
                    .listRowInsets(EdgeInsets())
                    .accessibilityHidden(true)
            }
            if courses.courses.isEmpty {
                Button(action: onCreate) { Label("ルートを作る", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            } else {
                NavigationLink { CourseList(courses: courses, goal: goal) } label: {
                    if let course = courses.selected {
                        LabeledContent(course.name, value: "\(Format.km(course.distanceM)) km").monospacedDigit()
                    } else {
                        LabeledContent("ルート", value: "なし")
                    }
                }
            }
        } header: {
            Text("ルート")
        }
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
