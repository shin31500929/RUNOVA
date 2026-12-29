import RunCore
import SwiftUI

struct RunListView: View {
    let library: RunLibrary
    let recorder: RunRecorder
    @State private var showsRecorder = false

    var body: some View {
        NavigationStack {
            List {
                if let run = recorder.unfinished, recorder.phase == .idle {
                    Section("途中の記録があります") {
                        LabeledContent("\(Format.km(run.distanceM)) km", value: Format.duration(ms: run.movingMs))
                        Button("続ける") {
                            showsRecorder = true
                            Task { await recorder.continueUnfinished() }
                        }
                        Button("ここまでで保存") { Task { await recorder.saveUnfinished() } }
                    }
                }
                if library.importFailed {
                    Label("Watchから届いた記録を読み込めませんでした", systemImage: "exclamationmark.triangle")
                }
                ForEach(library.runs, id: \.header.id) { run in
                    NavigationLink(value: run.header.id) { RunRow(run: run) }
                }
            }
            .overlay {
                if library.runs.isEmpty, recorder.unfinished == nil {
                    ContentUnavailableView("まだ記録がありません", systemImage: "figure.run",
                                           description: Text("Watchで走った記録も、ここに届きます"))
                }
            }
            .navigationTitle("履歴")
            .navigationDestination(for: UUID.self) { id in
                if let run = library.runs.first(where: { $0.header.id == id }) { RunDetailView(run: run, file: library.file(for: run)) }
            }
            .safeAreaInset(edge: .bottom) {
                Button { showsRecorder = true } label: {
                    Label("走る", systemImage: "figure.run").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(recorder.unfinished != nil)
                .padding()
            }
        }
        .fullScreenCover(isPresented: $showsRecorder) { RecordView(recorder: recorder) }
    }
}

private struct RunRow: View {
    let run: RunState

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(Format.km(run.distanceM)) km").font(.title3.bold().monospacedDigit())
                Text("\(Format.duration(ms: run.movingMs)) · \(Format.pace(run.averagePaceS)) /km").font(.subheadline.monospacedDigit())
                Label(run.header.startedAt.formatted(date: .abbreviated, time: .shortened),
                      systemImage: run.header.device == .watch ? "applewatch" : "iphone")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let score = run.score { Text("\(score.total)点").font(.title2.bold()).foregroundStyle(.tint) }
        }
    }
}
