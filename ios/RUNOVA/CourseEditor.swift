import MapKit
import RunCore
import SwiftUI

/// 周回か片道か、スタートと、距離か時間を選ぶと、ルートの案が 3 つできる。希望を書けば AI が読んで加える。
/// 選んだ案は、そのまま使うか、地図をタップして手で直す。はじめから自分で描くこともできる
struct CourseEditor: View {
    private enum Stage { case conditions, choosing, drawing }

    let courses: CourseLibrary
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stage = Stage.conditions
    @State private var position = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var problem: String?

    /// 今いる場所から始める。false なら、地図に置いた pin から始める
    @State private var startsHere = true
    @State private var pin: Coordinate?
    /// 作るルートの長さ。時間なら、目標ペースで進む距離にする
    @State private var length: Goal
    @State private var isOneWay = false
    /// 片道のゴールを地図で選ぶ。false なら、長さに合わせて決める
    @State private var picksGoal = false
    @State private var goal: Coordinate?
    @State private var wish = ""

    @State private var plans: [CoursePlan] = []
    @State private var chosenID: CoursePlan.ID?
    /// 今の案のもとになった条件。「別の案」で使う
    @State private var source: (request: CourseMaker.Request, start: Coordinate)?
    /// 次の「別の案」で使う番号
    @State private var nextVariant = 0
    /// 地図が混み合い、待っている
    @State private var isSlow = false
    @State private var making: Task<Void, Never>?

    /// 手で描いているルート
    @State private var draft = CourseDraft()
    @State private var followsRoads = true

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
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { if plans.isEmpty, draft.path.isEmpty { dismiss() } else { confirmsDiscard = true } }
                        .confirmationDialog("作りかけのルートを破棄しますか？", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                            Button("破棄する", role: .destructive) { dismiss() }
                        }
                }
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

    private var title: String {
        switch stage {
        case .conditions: "ルートを作る"
        case .choosing: "ルートを選ぶ"
        case .drawing: "ルートを描く"
        }
    }

    // MARK: 地図

    private var map: some View {
        MapReader { proxy in
            Map(position: $position) {
                UserAnnotation()
                switch stage {
                case .conditions:
                    if !startsHere, let pin { dot(pin, .green, "スタート") }
                    if needsGoal, let goal { dot(goal, .red, "ゴール") }
                case .choosing:
                    // 選んでいない案も薄く出し、違いを見られるようにする
                    ForEach(plans.filter { $0.id != chosenID }) { plan in
                        MapPolyline(coordinates: plan.draft.path.map(\.location)).stroke(.gray.opacity(0.5), lineWidth: 4)
                    }
                    if let chosen { CourseLine(path: chosen.draft.path) }
                case .drawing:
                    CourseLine(path: draft.path)
                    // スタートに戻ったときは、重なる最後の地点を出さない
                    ForEach(Array((draft.isLoop ? draft.points.dropLast() : draft.points).enumerated()), id: \.offset) { index, point in
                        dot(point, index == 0 ? .green : .white, index == 0 ? "スタート" : "地点 \(index)")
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
                let point = Coordinate(lat: place.latitude, lon: place.longitude)
                switch stage {
                case .conditions:
                    problem = nil
                    // スタートを地図で選ぶときは、先にスタートを置く
                    if needsGoal, startsHere || pin != nil { goal = point } else { (pin, startsHere) = (point, false) }
                case .choosing: break
                case .drawing: add(point)
                }
            }
            .overlay {
                if making != nil {
                    VStack(spacing: 12) {
                        ProgressView("3つの案を考えています")
                        if isSlow { Text("地図の返事を待っています。\n1分ほどかかることがあります").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                        Button("やめる") { stop() }
                    }
                    .task {
                        isSlow = false
                        try? await Task.sleep(for: .seconds(8))
                        isSlow = !Task.isCancelled
                    }
                    .padding(20)
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
                }
            }
        }
    }

    private func dot(_ point: Coordinate, _ color: Color, _ label: String) -> some MapContent {
        Annotation("", coordinate: point.location) {
            Circle().fill(color).stroke(color == .white ? .blue : .white, lineWidth: 3).frame(width: 14, height: 14).accessibilityLabel(label)
        }
    }

    // MARK: 下の操作

    private var panel: some View {
        VStack(spacing: 14) {
            switch stage {
            case .conditions: conditionsPanel
            case .choosing: choosingPanel
            case .drawing: drawingPanel
            }
        }
        .padding()
        .background(.background)
        .disabled(making != nil)
    }

    /// 地図の大きさが変わってタップがずれないよう、文がなくても同じ高さで出す
    private func hint(_ text: String) -> some View {
        Text(problem ?? text).font(.footnote).foregroundStyle(problem == nil ? Color.secondary : .red).lineLimit(2, reservesSpace: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var conditionsPanel: some View {
        Picker("ルートの種類", selection: $isOneWay) {
            Text("周回").tag(false)
            Text("片道").tag(true)
        }
        .pickerStyle(.segmented)
        hint(conditionsHint)
        conditions
        if let reason = CourseAI.problem {
            Text(reason).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TextField("希望（例: 公園を通る）", text: $wish)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.go)
                .focused($isWriting)
                .onSubmit { if canMake { make(another: false) } }
        }
        Button { make(another: false) } label: { Label("3つの案を作る", systemImage: "sparkles").font(.headline).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canMake)
        Button("自分で描く", systemImage: "hand.draw") { startDrawing() }.font(.subheadline)
    }

    private var needsGoal: Bool { isOneWay && picksGoal }
    private var kind: CoursePlanner.Kind { isOneWay ? .oneWay(to: picksGoal ? goal : nil) : .loop }

    private var conditionsHint: String {
        if !startsHere, pin == nil { return "地図をタップして、スタートを置いてください" }
        if needsGoal { return goal == nil ? "地図をタップして、ゴールを置いてください" : "ゴールまでの、道の違うルートを作ります。地図をタップすると、ゴールを変えられます" }
        let from = startsHere ? "現在地" : "置いた地点"
        return (isOneWay ? "\(from)から出る片道のルートを、ゴールを変えて作ります" : "\(from)から出て、戻ってくるルートを作ります")
            + (startsHere ? "。地図をタップすると、そこをスタートにします" : "")
    }

    @ViewBuilder private var choosingPanel: some View {
        HStack {
            Button("条件", systemImage: "chevron.left") { (stage, problem) = (.conditions, nil) }
            Spacer()
            Button("別の案", systemImage: "arrow.triangle.2.circlepath") { make(another: true) }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        if let note = problem ?? source?.request.note {
            Text(note).font(.footnote).foregroundStyle(problem == nil ? Color.secondary : .red).frame(maxWidth: .infinity, alignment: .leading)
        } else if let place = source?.request.placeName {
            Text("どの案も\(place)を通ります").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack(spacing: 10) {
            ForEach(plans) { plan in
                Button { choose(plan) } label: { CoursePlanCard(plan: plan, paceS: length.paceS, isChosen: plan.id == chosenID) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(plan.id == chosenID ? .isSelected : [])
            }
        }
        HStack {
            Button {
                guard let chosen else { return }
                (draft, stage, problem) = (chosen.draft, .drawing, nil)
            } label: { Text("手で直す").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
            Button { asksName = true } label: { Text("このルートにする").bold().frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
        }
        .controlSize(.large)
        .disabled(chosen == nil)
    }

    @ViewBuilder private var drawingPanel: some View {
        HStack {
            Distance(meters: draft.distanceM, size: .largeTitle)
            if draft.isSearching { ProgressView() }
            Spacer()
            Button(plans.isEmpty ? "条件から作る" : "案に戻る", systemImage: "chevron.left") {
                (stage, draft, problem) = (plans.isEmpty ? .conditions : .choosing, CourseDraft(), nil)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        hint(drawingHint)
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
        Button { asksName = true } label: { Text("このルートにする").bold().frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!draft.canSave)
    }

    private var drawingHint: String {
        if draft.hasMissingRoad { return "道が見つからなかったところは、直線で結んでいます" }
        return switch draft.points.count {
        case 0: "地図をタップして、スタートを置いてください"
        case 1: "次に通る場所を、順にタップしてください"
        default: "地図をタップすると、続きを足せます"
        }
    }

    /// スタートと長さ
    private var conditions: some View {
        VStack(spacing: 8) {
            // 片道は項目が多いため、2 段に分ける
            if isOneWay {
                HStack(alignment: .top) {
                    startCondition
                    condition("ゴール") {
                        Picker("ゴール", selection: Binding(get: { picksGoal }, set: { (picksGoal, problem) = ($0, nil) })) {
                            Text("長さに合わせる").tag(false)
                            Text("地図で選ぶ").tag(true)
                        }
                    }
                }
                if !picksGoal { HStack(alignment: .top) { lengthConditions } }
            } else {
                HStack(alignment: .top) {
                    startCondition
                    lengthConditions
                }
            }
        }
        .pickerStyle(.menu)
    }

    private var startCondition: some View {
        condition("スタート") {
            Picker("スタート", selection: Binding(get: { startsHere }, set: { choose(startsHere: $0) })) {
                Text("現在地").tag(true)
                Text("地図で選ぶ").tag(false)
            }
        }
    }

    @ViewBuilder private var lengthConditions: some View {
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

    private func condition(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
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
        self.startsHere = startsHere
        problem = nil
    }

    private var canMake: Bool { (startsHere || pin != nil) && (!needsGoal || goal != nil) }

    // MARK: 自動で作る

    private var chosen: CoursePlan? { plans.first { $0.id == chosenID } }

    private func choose(_ plan: CoursePlan) {
        chosenID = plan.id
        withAnimation { position = .rect(plan.draft.path.mapRect) }
    }

    /// another なら、同じ条件で違う案を作る
    private func make(another: Bool) {
        isWriting = false
        problem = nil
        let here = CLLocationManager().location.map { Coordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
        guard let start = another ? source?.start : startsHere ? here : pin else {
            return problem = "現在地がわかりません。スタートを「地図で選ぶ」にして、地図をタップしてください"
        }
        if !another, needsGoal, let goal, !(50...42_195).contains(start.distance(to: goal)) {
            return problem = "ゴールは、スタートから50m以上、42km以内に置いてください"
        }
        let kind = kind
        let wish = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        // 希望に「5km」や「30分」と書いてあれば、選んだ長さもそれに合わせる
        if !another, let written = CoursePlanner.target(in: wish) { length.target = written }
        // ゴールが決まっていれば、長さはスタートからの距離で決まる
        let distance = if needsGoal, let goal { start.distance(to: goal) } else { min(42_195, max(500, length.distanceM)) }
        making = Task {
            defer { if !Task.isCancelled { making = nil } }
            let request: CourseMaker.Request
            if another, let source { request = source.request } else { request = await CourseMaker.request(for: wish, distanceM: distance, kind: kind, from: start) }
            guard !Task.isCancelled else { return }
            let (made, next) = await CourseMaker.plans(for: request, from: start, variant: another ? nextVariant : 0, avoiding: another ? plans : [])
            guard !Task.isCancelled else { return }
            // 前の案は残し、見つからなかったことだけを伝える
            guard let first = made.first else {
                nextVariant = another ? next : 0
                return problem = another ? "ほかの案が見つかりませんでした。少し待つか、条件を変えてお試しください"
                    : "ルートを作れませんでした。通信を確認するか、条件を変えてお試しください"
            }
            (plans, nextVariant, source, name, stage) = (made, next, (request, start), request.name, .choosing)
            choose(first)
        }
    }

    private func stop() {
        making?.cancel()
        making = nil
    }

    // MARK: 手で描く

    private func startDrawing() {
        (plans, source, problem) = ([], nil, nil)
        draft = CourseDraft()
        if !startsHere, let pin { draft.add(pin, searchesRoad: false) }
        stage = .drawing
    }

    private func add(_ point: Coordinate) {
        problem = nil
        guard let leg = draft.add(point, searchesRoad: followsRoads), followsRoads else { return }
        Task { draft.resolve(leg.id, road: await CourseMaker.walkingRoad(from: leg.from, to: point)) }
    }

    // MARK: 保存

    /// 使おうとしているルート
    private var path: [Coordinate] { stage == .drawing ? draft.path : chosen?.draft.path ?? [] }
    private var defaultName: String { "\(Format.km(Course(name: "", path: path).distanceM)) kmのルート" }

    private func save() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try courses.add(Course(name: name.isEmpty ? defaultName : name, path: path))
            dismiss()
            onSave()
        } catch { saveFailed = true }
    }
}

/// 案 1 つを見せる縦長のカード
private struct CoursePlanCard: View {
    let plan: CoursePlan
    let paceS: Int
    let isChosen: Bool

    private static let directions = ["北", "北東", "東", "南東", "南", "南西", "西", "北西"]

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if let outline = RouteOutline([plan.draft.path.map { ($0.lat, $0.lon) }]) {
                    outline.stroke(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(height: 84)
            .padding(8)
            Text(Self.directions[plan.direction] + (plan.draft.isLoop ? "まわり" : "へ片道")).font(.subheadline.weight(.semibold))
            Distance(meters: plan.draft.distanceM, size: .title3)
            VStack(spacing: 2) {
                Text("約\(Int((plan.draft.distanceM / 1000 * Double(paceS) / 60).rounded()))分")
                Text(plan.overlapM < 100 ? "重なりなし" : "重なり \(Format.km(plan.overlapM)) km")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // 3 枚が並ぶ大きさまで
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .frame(maxWidth: 130) // 案が 3 つに足りなくても縦長にする
        .background(isChosen ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(Color(.secondarySystemBackground)), in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2) }
        .overlay(alignment: .topTrailing) {
            if isChosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .tint).padding(8).accessibilityHidden(true) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
