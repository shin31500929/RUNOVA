import MapKit
import RunCore
import SwiftUI

/// 「走る」タブに置く、ルートの選択
struct CourseSection: View {
    let courses: CourseLibrary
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
                NavigationLink { CourseList(courses: courses) } label: {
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
        .fullScreenCover(isPresented: $isEditing) { CourseEditor(courses: courses) { dismiss() } }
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

/// 地図をタップして地点を置き、間を道でつないでルートを作る
struct CourseEditor: View {
    let courses: CourseLibrary
    var onSave: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CourseDraft()
    @State private var position = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var followsRoads = true
    @State private var asksName = false
    @State private var name = ""
    @State private var confirmsDiscard = false
    @State private var saveFailed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                map
                panel
            }
            .navigationTitle("ルートを作る")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { if draft.points.isEmpty { dismiss() } else { confirmsDiscard = true } }
                        .confirmationDialog("作りかけのルートを破棄しますか？", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                            Button("破棄する", role: .destructive) { dismiss() }
                        }
                }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { asksName = true }.disabled(!draft.canSave) }
            }
            .alert("ルートの名前", isPresented: $asksName) {
                TextField(defaultName, text: $name)
                Button("保存") { save() }
                Button("キャンセル", role: .cancel) {}
            }
            .alert("保存できませんでした", isPresented: $saveFailed) {} message: { Text("空き容量を確認して、もう一度お試しください") }
        }
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $position) {
                UserAnnotation()
                CourseLine(path: draft.path)
                // スタートに戻ったときは、重なる最後の地点を出さない
                ForEach(Array((draft.isLoop ? draft.points.dropLast() : draft.points).enumerated()), id: \.offset) { index, point in
                    Annotation("", coordinate: point.location) {
                        Circle().fill(index == 0 ? .green : .white).stroke(index == 0 ? .white : .blue, lineWidth: 3).frame(width: 14, height: 14)
                            .accessibilityLabel(index == 0 ? "スタート" : "地点 \(index)")
                    }
                }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .onTapGesture(coordinateSpace: .global) { tapped in
                guard let place = proxy.convert(tapped, from: .global) else { return }
                add(Coordinate(lat: place.latitude, lon: place.longitude))
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 12) {
            HStack {
                Distance(meters: draft.distanceM, size: .largeTitle)
                if draft.isSearching { ProgressView() }
                Spacer()
                Toggle("道に沿う", isOn: $followsRoads).toggleStyle(.button).buttonBorderShape(.capsule)
            }
            // 地図の大きさが変わってタップがずれないよう、いつも同じ高さで出す
            Text(hint).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                Button { draft.undo() } label: { Label("1つ戻す", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity) }
                    .disabled(draft.points.isEmpty)
                Button { if let start = draft.points.first { add(start) } } label: {
                    Label("スタートへ戻る", systemImage: "arrow.trianglehead.counterclockwise").frame(maxWidth: .infinity)
                }
                .disabled(draft.points.count < 2 || draft.isLoop)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .lineLimit(1)
        }
        .padding()
        .background(.background)
    }

    private var hint: String {
        switch draft.points.count {
        case 0: "地図をタップして、スタート地点を置いてください"
        case 1: "次に通る場所を、順にタップしてください"
        default: draft.hasMissingRoad ? "道が見つからなかったところは、直線で結んでいます" : "できあがったら、右上の「保存」を押してください"
        }
    }

    private var defaultName: String { "\(Format.km(draft.distanceM)) kmのルート" }

    private func add(_ point: Coordinate) {
        guard let leg = draft.add(point, searchesRoad: followsRoads), followsRoads else { return }
        Task { draft.resolve(leg.id, road: await walkingRoad(from: leg.from, to: point)) }
        // 電波が弱いと返事に 1 分以上かかることがある。その間、保存できないままにしない
        Task {
            try? await Task.sleep(for: .seconds(10))
            draft.resolve(leg.id, road: nil)
        }
    }

    private func save() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try courses.add(Course(name: name.isEmpty ? defaultName : name, path: draft.path))
            dismiss()
            onSave()
        } catch { saveFailed = true }
    }
}

/// 歩いて行ける道。圏外のときや、見つからないときは nil
private nonisolated func walkingRoad(from: Coordinate, to: Coordinate) async -> [Coordinate]? {
    let request = MKDirections.Request()
    request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.location))
    request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.location))
    request.transportType = .walking
    guard let line = try? await MKDirections(request: request).calculate().routes.first?.polyline else { return nil }
    var locations = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: line.pointCount)
    line.getCoordinates(&locations, range: NSRange(location: 0, length: line.pointCount))
    return locations.map { Coordinate(lat: $0.latitude, lon: $0.longitude) }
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
private struct CourseLine: MapContent {
    let path: [Coordinate]

    var body: some MapContent {
        if path.count > 1, let start = path.first, let goal = path.last {
            MapPolyline(coordinates: path.map(\.location)).stroke(.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            Annotation("", coordinate: goal.location) { Circle().fill(.red).stroke(.white, lineWidth: 3).frame(width: 14, height: 14).accessibilityLabel("ゴール") }
            Annotation("", coordinate: start.location) { Circle().fill(.green).stroke(.white, lineWidth: 3).frame(width: 14, height: 14).accessibilityLabel("スタート") }
        }
    }
}

private extension Coordinate {
    nonisolated var location: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

private extension [Coordinate] {
    /// 線が端に付かないよう、少し広げた範囲
    var mapRect: MKMapRect {
        let rect = MKPolyline(coordinates: map(\.location), count: count).boundingMapRect
        let margin = Swift.max(rect.width, rect.height, 500) * 0.15
        return rect.insetBy(dx: -margin, dy: -margin)
    }
}
