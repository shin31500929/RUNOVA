import RunCore
import SwiftUI

/// 「プロフィール」タブ。上にプロフィール、下に走った記録を並べる
struct AccountView: View {
    let library: RunLibrary
    let sync: ServerSync?
    let social: Social?
    @State private var showsProfile = false
    @State private var showsConsent = false
    @State private var showsAccountDeletion = false

    /// 途中の記録があるうちは、ログインが切れていてもこの画面を開ける
    private var account: ServerSync? { sync?.isLoggedIn == true ? sync : nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    header
                    HStack(spacing: 10) {
                        if account != nil { Button("プロフィールを編集") { showsProfile = true } }
                        NavigationLink("集計") { StatsView(runs: library.runs) }
                    }
                    .buttonStyle(QuietButtonStyle())
                    if let account, asksForConsent(account) {
                        Button { showsConsent = true } label: { Label("心拍数もサーバーに保存できます", systemImage: "heart").font(.subheadline) }
                    }
                    notices.font(.subheadline)
                }
                .padding([.horizontal, .top])
                runs.padding(.bottom)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("プロフィール")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if let account { menu(account) } }
            .navigationDestination(for: UUID.self) { id in
                if let run = library.runs.first(where: { $0.header.id == id }) {
                    RunDetailView(summary: run, library: library, status: sync?.status(of: run))
                }
            }
        }
        .task { await social?.refreshFollows() }
        .sheet(isPresented: $showsProfile) { if let sync { ProfileView(sync: sync) } }
        .sheet(isPresented: $showsConsent) { if let sync { HeartRateConsentView(sync: sync) } }
        .sheet(isPresented: $showsAccountDeletion) { if let sync { AccountDeletionView(sync: sync) } }
        // ログイン前の失敗は LoginView に出す
        .alert("ログアウト", isPresented: Binding { account?.loginError != nil } set: { if !$0 { sync?.loginError = nil } }) {
        } message: {
            Text(sync?.loginError ?? "")
        }
    }

    // MARK: プロフィール

    private var header: some View {
        VStack(spacing: 16) {
            if let account {
                VStack(spacing: 8) {
                    AvatarView(image: account.avatar, size: 84).accessibilityHidden(true)
                    VStack(spacing: 2) {
                        if let name = account.displayName { Text(name).font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center) }
                        if let pace = account.defaultTargetPaceS {
                            Text("目標ペース \(Format.pace(Double(pace))) /km").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            FigureColumns {
                figure("\(library.runs.count)", "記録")
                if account != nil, let social {
                    NavigationLink { FollowListView(kind: .followers, social: social) } label: {
                        figure(social.follows.map { "\($0.followers.count)" } ?? "–", "フォロワー", isMarked: social.follows?.requests.isEmpty == false)
                    }
                    NavigationLink { FollowListView(kind: .following, social: social) } label: {
                        figure(social.follows.map { "\($0.following.count)" } ?? "–", "フォロー中")
                    }
                } else {
                    figure((library.runs.reduce(0) { $0 + $1.distanceM } / 1000).formatted(.number.precision(.fractionLength(0...1))), "km")
                }
            }
            .padding(.vertical, 16)
            .card()
            .buttonStyle(.plain)
        }
    }

    /// isMarked なら、申請が届いている印を付ける
    private func figure(_ value: String, _ name: String, isMarked: Bool = false) -> some View {
        Figure(name: name, value: value)
            .overlay(alignment: .top) {
                if isMarked { Circle().fill(.red).frame(width: 8, height: 8).offset(x: 18).accessibilityLabel("申請が届いています") }
            }
            .contentShape(.rect)
    }

    private func menu(_ sync: ServerSync) -> some View {
        Menu("メニュー", systemImage: "line.3.horizontal") {
            Button("今すぐ同期", systemImage: "arrow.triangle.2.circlepath") { sync.sync() }
            Button("心拍数の保存", systemImage: "heart") { showsConsent = true }
            Button("ログアウト", systemImage: "rectangle.portrait.and.arrow.right") { Task { await sync.logout() } }
            Divider()
            Button("アカウントを削除", systemImage: "trash", role: .destructive) { showsAccountDeletion = true }
        }
    }

    @ViewBuilder private var notices: some View {
        if library.importFailed {
            Label("Watchから届いた記録を読み込めませんでした", systemImage: "exclamationmark.triangle")
        }
        if let count = sync?.restoredCount {
            HStack(spacing: 12) {
                ProgressView()
                Text(count == 0 ? "サーバーから記録を復元しています" : "サーバーから記録を復元しています（\(count)件）").monospacedDigit()
            }
        }
    }

    /// 心拍数のある記録が端末にあり、まだ選んでいない（または説明が変わった）ときだけ知らせる
    private func asksForConsent(_ sync: ServerSync) -> Bool {
        guard !sync.declinedHeartRateConsent, let consent = sync.heartRateConsent, consent?.isCurrent != true else { return false }
        return library.runs.contains(where: \.hasHeartRate)
    }

    // MARK: 記録

    @ViewBuilder private var runs: some View {
        if !library.isLoaded {
            ProgressView().padding(.top, 60)
        } else if library.runs.isEmpty {
            if sync?.restoredCount == nil {
                ContentUnavailableView("まだ記録がありません", systemImage: "figure.run",
                                       description: Text("「走る」から計測を始められます。Watchで走った記録も、ここに届きます"))
                    .padding(.top, 40)
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(RunMonth.groups(of: library.runs)) { month in
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "\(month.year)年\(month.month)月").font(.headline)
                        Spacer()
                        Text("\(month.runs.count)回 · \(Format.km(month.distanceM)) km").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 8)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(month.runs, id: \.header.id) { run in
                            NavigationLink(value: run.header.id) {
                                RunRow(run: run, status: sync?.status(of: run)).padding(12).contentShape(.rect)
                            }
                            if run.header.id != month.runs.last?.header.id { Divider().padding(.leading, 92) }
                        }
                    }
                    .card()
                    .padding(.horizontal)
                }
            }
            .buttonStyle(.plain)
        }
    }
}

/// 目立たせない横長のボタン
private struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(.tertiarySystemFill), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
