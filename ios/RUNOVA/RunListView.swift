import AuthenticationServices
import RunCore
import SwiftUI

struct RunListView: View {
    let library: RunLibrary
    let recorder: RunRecorder
    let sync: ServerSync?
    @State private var showsRecorder = false
    @State private var showsConsent = false
    @State private var showsAccountDeletion = false
    @State private var showsProfile = false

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
                if asksForConsent {
                    Section {
                        Button { showsConsent = true } label: {
                            Label("心拍数もサーバーに保存できます", systemImage: "heart")
                        }
                    }
                }
                if let week = Stats.buckets(of: library.runs, by: .week).last, !library.runs.isEmpty {
                    Section {
                        NavigationLink { StatsView(runs: library.runs) } label: {
                            LabeledContent {
                                Text("今週 \(Format.km(week.distanceM)) km").monospacedDigit()
                            } label: {
                                Label("集計", systemImage: "chart.bar")
                            }
                        }
                    }
                }
                Section {
                    ForEach(library.runs, id: \.header.id) { run in
                        NavigationLink(value: run.header.id) { RunRow(run: run, status: sync?.status(of: run)) }
                    }
                }
            }
            .overlay {
                if !library.isLoaded {
                    ProgressView()
                } else if library.runs.isEmpty, recorder.unfinished == nil {
                    ContentUnavailableView("まだ記録がありません", systemImage: "figure.run",
                                           description: Text("Watchで走った記録も、ここに届きます"))
                }
            }
            .navigationTitle("履歴")
            .toolbar { if let sync { AccountMenu(sync: sync, showsProfile: $showsProfile, showsConsent: $showsConsent, showsAccountDeletion: $showsAccountDeletion) } }
            .navigationDestination(for: UUID.self) { id in
                if let run = library.runs.first(where: { $0.header.id == id }) {
                    RunDetailView(summary: run, library: library, status: sync?.status(of: run))
                }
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
        .fullScreenCover(isPresented: $showsRecorder) { RecordView(recorder: recorder, defaultPaceS: sync?.defaultTargetPaceS) }
        .sheet(isPresented: $showsConsent) { if let sync { HeartRateConsentView(sync: sync) } }
        .sheet(isPresented: $showsProfile) { if let sync { ProfileView(sync: sync) } }
        .sheet(isPresented: $showsAccountDeletion) { if let sync { AccountDeletionView(sync: sync) } }
    }

    /// 心拍数のある記録が端末にあり、まだ選んでいない（または説明が変わった）ときだけ知らせる
    private var asksForConsent: Bool {
        guard let sync, sync.isLoggedIn, !sync.declinedHeartRateConsent, let consent = sync.heartRateConsent, consent?.isCurrent != true else { return false }
        return library.runs.contains(where: \.hasHeartRate)
    }
}

private struct AccountMenu: View {
    @Bindable var sync: ServerSync
    @Binding var showsProfile: Bool
    @Binding var showsConsent: Bool
    @Binding var showsAccountDeletion: Bool
    @Environment(\.webAuthenticationSession) private var webAuthentication

    var body: some View {
        Menu("アカウント", systemImage: sync.isLoggedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle") {
            if sync.isLoggedIn {
                Button("今すぐ送信", systemImage: "arrow.up") { sync.sync() }
                Button("プロフィール", systemImage: "person") { showsProfile = true }
                Button("心拍数の保存", systemImage: "heart") { showsConsent = true }
                Button("ログアウト", systemImage: "rectangle.portrait.and.arrow.right") { Task { await sync.logout() } }
                Divider()
                Button("アカウントを削除", systemImage: "trash", role: .destructive) { showsAccountDeletion = true }
            } else {
                if ServerSync.isGoogleAvailable { Button("Googleでログイン") { Task { await loginWithGoogle() } } }
                #if DEBUG
                ForEach(["A", "B"], id: \.self) { name in
                    Button("開発用ログイン（\(name)）", systemImage: "hammer") { Task { await sync.developmentLogin(name: name) } }
                }
                #endif
            }
        }
        .alert("ログイン", isPresented: Binding { sync.loginError != nil } set: { if !$0 { sync.loginError = nil } }) {
        } message: {
            Text(sync.loginError ?? "")
        }
    }

    private func loginWithGoogle() async {
        await sync.loginWithGoogle { url, scheme in
            try await webAuthentication.authenticate(using: url, callback: .customScheme(scheme), additionalHeaderFields: [:])
        }
    }
}

extension ServerSync.Status {
    var label: (text: String, icon: String) {
        switch self {
        case .synced: ("保存済み", "checkmark.icloud")
        case .sending: ("送信中", "arrow.clockwise.icloud")
        case .pending: ("未送信", "icloud.slash")
        case .rejected: ("送信できません", "exclamationmark.icloud")
        }
    }
}

private struct RunRow: View {
    let run: RunSummary
    let status: ServerSync.Status?

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(Format.km(run.distanceM)) km").font(.title3.bold().monospacedDigit())
                Text("\(Format.duration(ms: run.movingMs)) · \(Format.pace(run.averagePaceS)) /km").font(.subheadline.monospacedDigit())
                HStack {
                    Label(run.header.startedAt.formatted(date: .abbreviated, time: .shortened),
                          systemImage: run.header.device == .watch ? "applewatch" : "iphone")
                    if let status { Label(status.label.text, systemImage: status.label.icon).labelStyle(.iconOnly) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let score = run.score { Text("\(score)点").font(.title2.bold()).foregroundStyle(.tint) }
        }
    }
}
