import MapKit
import RunCore
import SwiftUI

/// 希望を書くと AI がルートを作る。できたルートは、地図をタップして手でも直せる
struct CourseEditor: View {
    let courses: CourseLibrary
    let goal: Goal
    var onSave: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var draft = CourseDraft()
    @State private var position = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var followsRoads = true
    @State private var wish = ""
    /// AI を使えないときに選ぶ距離
    @State private var distanceM = 5000.0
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
        .onAppear { if case .distance(let meters) = goal.target { distanceM = meters } }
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
            if let reason = CourseAI.problem {
                Text(reason).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Stepper("\(Format.km(distanceM)) km", value: $distanceM, in: 500...42_000, step: 500).monospacedDigit()
                    Button("距離で作る") { make(another: false) }.buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    TextField("例: 公園を通って5 km", text: $wish)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.go)
                        .focused($isWriting)
                        .onSubmit { if canMake { make(another: false) } }
                    Button("作る", systemImage: "sparkles") { make(another: false) }.buttonStyle(.borderedProminent).disabled(!canMake)
                }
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

    private var canMake: Bool { !wish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var hint: String {
        if let problem { return problem }
        if draft.hasMissingRoad { return "道が見つからなかったところは、直線で結んでいます" }
        if let request, draft.isLoop {
            if let note = request.note { return note }
            if let place = request.placeName { return "\(place)を通ります。地図をタップすると、続きを足せます" }
        }
        switch draft.points.count {
        case 0: return "今いる場所から出て、戻ってくるルートを作ります。地図をタップして、自分で作ることもできます"
        case 1: return "ここをスタートにします。続けてタップすると、自分でつなげます"
        default: return "できあがったら、右上の「保存」を押してください"
        }
    }

    private var defaultName: String { "\(Format.km(draft.distanceM)) kmのルート" }

    // MARK: 自動で作る

    /// スタートは、地図に置いてあればそこ、なければ今いる場所
    private func make(another: Bool) {
        isWriting = false
        problem = nil
        let here = CLLocationManager().location.map { Coordinate(lat: $0.coordinate.latitude, lon: $0.coordinate.longitude) }
        guard let start = draft.points.first ?? here else { return problem = "今いる場所がわかりません。地図をタップして、スタートを置いてください" }
        making = Task {
            defer { if !Task.isCancelled { making = nil } }
            do {
                if another { variant += 1 } else {
                    variant = 0
                    let new = CourseAI.problem == nil ? try await CourseMaker.request(for: wish, from: start, goal: goal) : CourseMaker.Request(distanceM: distanceM)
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
