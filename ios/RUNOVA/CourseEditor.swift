import MapKit
import RunCore
import SwiftUI

/// スタートと、距離か時間を選ぶとルートができる。希望を書けば AI が読んで加える。できたルートは、地図をタップして手でも直せる
struct CourseEditor: View {
    let courses: CourseLibrary
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CourseDraft()
    @State private var position = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var followsRoads = true
    /// 今いる場所から始める。false なら、地図に置いた地点から始める
    @State private var startsHere = true
    /// 作るルートの長さ。時間なら、目標ペースで進む距離にする
    @State private var length: Goal
    @State private var wish = ""
    /// 今のルートのもとになった希望。「別の案」で使う
    @State private var request: CourseMaker.Request?
    @State private var variant = 0
    @State private var making: Task<Void, Never>?
    @State private var problem: String?
    @State private var asksName = false
    @State private var name = ""
    @State private var confirmsDiscard = false
    @State private var saveFailed = false
    @FocusState private var isWriting: Bool

    init(courses: CourseLibrary, goal: Goal, onSave: @escaping () -> Void = {}) {
        self.courses = courses
        self.onSave = onSave
        _length = State(initialValue: goal)
    }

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
                ToolbarItem(placement: .confirmationAction) { Button("保存") { asksName = true }.disabled(!draft.canSave || making != nil) }
            }
            .alert("ルートの名前", isPresented: $asksName) {
                TextField(defaultName, text: $name)
                Button("保存") { save() }
                Button("キャンセル", role: .cancel) {}
            }
            .alert("保存できませんでした", isPresented: $saveFailed) {} message: { Text("空き容量を確認して、もう一度お試しください") }
        }
        .onDisappear { making?.cancel() }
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
                guard !isWriting else { return isWriting = false }
                guard making == nil, let place = proxy.convert(tapped, from: .global) else { return }
                if draft.points.isEmpty { startsHere = false }
                add(Coordinate(lat: place.latitude, lon: place.longitude))
            }
            .overlay {
                if making != nil {
                    VStack(spacing: 12) {
                        ProgressView("ルートを考えています")
                        Button("やめる") { stop() }
                    }
                    .padding(20)
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 12) {
            HStack {
                Distance(meters: draft.distanceM, size: .largeTitle)
                if draft.isSearching { ProgressView() }
                Spacer()
                if request != nil {
                    Button("別の案", systemImage: "arrow.triangle.2.circlepath") { make(another: true) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
            // 地図の大きさが変わってタップがずれないよう、いつも同じ高さで出す
            Text(hint).font(.footnote).foregroundStyle(problem == nil ? Color.secondary : .red).lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            conditions
            HStack {
                if CourseAI.problem == nil {
                    TextField("AIへの希望（なくてもよい）例: 公園を通る", text: $wish)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.go)
                        .focused($isWriting)
                        .onSubmit { if canMake { make(another: false) } }
                }
                Button { make(another: false) } label: {
                    Label("作る", systemImage: "sparkles").frame(maxWidth: CourseAI.problem == nil ? nil : .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canMake)
            }
            if let reason = CourseAI.problem {
                Text(reason).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("1つ戻す", systemImage: "arrow.uturn.backward") { draft.undo() }.disabled(draft.points.isEmpty)
                Button("スタートへ戻る", systemImage: "arrow.trianglehead.counterclockwise") { if let start = draft.points.first { add(start) } }
                    .disabled(draft.points.count < 2 || draft.isLoop)
                Spacer()
                Toggle("道に沿う", isOn: $followsRoads).toggleStyle(.button)
            }
            .buttonStyle(.bordered)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .padding()
        .background(.background)
        .disabled(making != nil)
    }

    /// スタートと長さ
    private var conditions: some View {
        HStack(alignment: .top) {
            condition("スタート") {
                Picker("スタート", selection: Binding(get: { startsHere }, set: { choose(startsHere: $0) })) {
                    Text("現在地").tag(true)
                    Text("地図で選ぶ").tag(false)
                }
            }
            condition("決め方") {
                Picker("決め方", selection: Binding(get: { isDistance }, set: { length.target = $0 ? .distance(meters: 5000) : .duration(seconds: 1800) })) {
                    Text("距離").tag(true)
                    Text("時間").tag(false)
                }
            }
            switch length.target {
            case .distance(let meters):
                condition("距離") {
                    Picker("距離", selection: Binding(get: { Int(meters) }, set: { length.target = .distance(meters: Double($0)) })) {
                        ForEach(options(from: 500, through: 42_000, by: 500, including: Int(meters)), id: \.self) { Text("\(Format.km(Double($0))) km").tag($0) }
                    }
                }
            case .duration(let seconds):
                condition("時間（約\(Format.km(length.distanceM)) km）") {
                    Picker("時間", selection: Binding(get: { seconds }, set: { length.target = .duration(seconds: $0) })) {
                        ForEach(options(from: 300, through: 18_000, by: 300, including: seconds), id: \.self) { Text("\($0 / 60)分").tag($0) }
                    }
                }
            }
        }
        .pickerStyle(.menu)
    }

    private func condition(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).accessibilityHidden(true)
            picker().fixedSize()
        }
        .frame(maxWidth: .infinity)
    }

    private func options(from: Int, through: Int, by step: Int, including value: Int) -> [Int] {
        Set(stride(from: from, through: through, by: step)).union([value]).sorted()
    }

    private var isDistance: Bool { if case .distance = length.target { true } else { false } }

    /// 地図で選ぶときは、次のタップをスタートにする
    private func choose(startsHere: Bool) {
        if !startsHere, self.startsHere {
            draft = CourseDraft()
            request = nil
        }
        self.startsHere = startsHere
        problem = nil
    }

    private var canMake: Bool { startsHere || !draft.points.isEmpty }

    private var hint: String {
        if let problem { return problem }
        if draft.hasMissingRoad { return "道が見つからなかったところは、直線で結んでいます" }
        if let request, draft.isLoop {
            if let note = request.note { return note }
            if let place = request.placeName { return "\(place)を通ります。地図をタップすると、続きを足せます" }
        }
        switch draft.points.count {
        case 0:
            return startsHere ? "現在地から出て、戻ってくるルートを作ります" : "地図をタップして、スタートを置いてください"
        case 1: return "置いた地点から出て、戻ってくるルートを作ります。続けてタップすると、自分でつなげます"
        default: return "できあがったら、右上の「保存」を押してください"
        }
    }

    private var defaultName: String { "\(Format.km(draft.distanceM)) kmのルート" }

    // MARK: 自動で作る

    private func make(another: Bool) {
        isWriting = false
        problem = nil
        let here = CLLocationManager().location.map { Coordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
        // 「別の案」は、今のルートと同じ地点から作る
        guard let start = startsHere && !another ? here : draft.points.first ?? here else {
            return problem = "現在地がわかりません。スタートを「地図で選ぶ」にして、地図をタップしてください"
        }
        let wish = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        // 希望に「5km」や「30分」と書いてあれば、選んだ長さもそれに合わせる
        if !another, let written = CoursePlanner.target(in: wish) { length.target = written }
        let distance = min(42_195, max(500, length.distanceM))
        making = Task {
            defer { if !Task.isCancelled { making = nil } }
            do {
                if another { variant += 1 } else {
                    variant = 0
                    let new = wish.isEmpty || CourseAI.problem != nil ? CourseMaker.Request(distanceM: distance)
                        : try await CourseMaker.request(for: wish, distanceM: distance, from: start)
                    guard !Task.isCancelled else { return }
                    request = new
                    name = new.name
                }
                guard let request else { return }
                let made = await CourseMaker.course(for: request, from: start, variant: variant)
                guard !Task.isCancelled else { return }
                guard let made else { return problem = "ルートを作れませんでした。通信を確認するか、距離や場所を変えてお試しください" }
                draft = made
                withAnimation { position = .rect(made.path.mapRect) }
            } catch {
                if !Task.isCancelled { problem = "AIが希望を読み取れませんでした。言い方を変えてお試しください" }
            }
        }
    }

    private func stop() {
        making?.cancel()
        making = nil
    }

    // MARK: 手で直す

    private func add(_ point: Coordinate) {
        problem = nil
        guard let leg = draft.add(point, searchesRoad: followsRoads), followsRoads else { return }
        Task { draft.resolve(leg.id, road: await CourseMaker.walkingRoad(from: leg.from, to: point)) }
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
