import RunCore
import SwiftUI

@main
struct RUNOVAApp: App {
    // Watch からの記録はアプリがバックグラウンドで起動したときにも届くため、画面より先に受信を始める
    @State private var library: RunLibrary
    @State private var recorder: RunRecorder

    init() {
        let store: RunStore
        do { store = try RunStore(directory: .runs) } catch { fatalError("保存先を作れません: \(error)") }
        let library = RunLibrary(store: store), recorder = RunRecorder(store: store)
        recorder.onFinish = { [weak library] _ in library?.reload() }
        _library = State(initialValue: library)
        _recorder = State(initialValue: recorder)
    }

    var body: some Scene {
        WindowGroup { RunListView(library: library, recorder: recorder) }
    }
}
