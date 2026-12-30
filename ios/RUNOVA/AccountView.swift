import RunCore
import SwiftUI

/// 「プロフィール」タブ。上にプロフィール、下に走った記録を並べる
struct AccountView: View {
    let library: RunLibrary
    let sync: ServerSync?
    let social: Social?
    @AppStorage("showsRunsAsList") private var showsList = false
    @State private var showsProfile = false
    @State private var showsConsent = false
    @State private var showsAccountDeletion = false

    /// 途中の記録があるうちは、ログインが切れていてもこの画面を開ける
    private var account: ServerSync? { sync?.isLoggedIn == true ? sync : nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    HStack {
                        if account != nil { Button { showsProfile = true } label: { wide("プロフィールを編集") } }
                        NavigationLink { StatsView(runs: library.runs) } label: { wide("集計") }
                    }
                    .buttonStyle(.bordered)
                    .tint(.primary)
                    if let account, asksForConsent(account) {
                        Button { showsConsent = true } label: { Label("心拍数もサーバーに保存できます", systemImage: "heart").font(.subheadline) }
                    }
                    notices.font(.subheadline)
                }
                .padding([.horizontal, .top])
                runs
            }
            .navigationTitle(account?.displayName ?? "プロフィール")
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
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 20) {
                AvatarView(image: account?.avatar, size: 84).accessibilityHidden(true)
                figure("\(library.runs.count)", "記録")
                if account != nil, let social {
                    NavigationLink { FollowListView(kind: .followers, social: social) } label: {
                        figure(social.follows.map { "\($0.followers.count)" } ?? "–", "フォロワー")
                            .overlay(alignment: .topTrailing) {
                                if social.follows?.requests.isEmpty == false { Circle().fill(.red).frame(width: 8, height: 8).accessibilityLabel("申請が届いています") }
                            }
                    }
                    NavigationLink { FollowListView(kind: .following, social: social) } label: {
                        figure(social.follows.map { "\($0.following.count)" } ?? "–", "フォロー中")
                    }
                } else {
                    figure((library.runs.reduce(0) { $0 + $1.distanceM } / 1000).formatted(.number.precision(.fractionLength(0...1))), "km")
                }
            }
            if let account {
                VStack(alignment: .leading, spacing: 2) {
                    if let name = account.displayName { Text(name).font(.subheadline.bold()) }
                    if let pace = account.defaultTargetPaceS {
                        Text("目標ペース \(Format.pace(Double(pace))) /km").font(.subheadline.monospacedDigit())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.plain)
    }

    private func wide(_ title: String) -> some View { Text(title).font(.subheadline.bold()).lineLimit(1).frame(maxWidth: .infinity) }

    private func figure(_ value: String, _ name: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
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
            HStack(spacing: 0) {
                layoutButton("ルートで並べる", "square.grid.3x3", list: false)
                layoutButton("詳しく並べる", "list.bullet", list: true)
            }
            .padding(.top, 8)
            if showsList {
                LazyVStack(spacing: 0) {
                    ForEach(library.runs, id: \.header.id) { run in
                        NavigationLink(value: run.header.id) {
                            RunRow(run: run, status: sync?.status(of: run)).padding(.horizontal).padding(.vertical, 10).contentShape(.rect)
                        }
                        Divider().padding(.leading)
                    }
                }
                .buttonStyle(.plain)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(library.runs, id: \.header.id) { run in
                        NavigationLink(value: run.header.id) { RunTile(run: run, status: sync?.status(of: run), library: library) }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func layoutButton(_ name: String, _ icon: String, list: Bool) -> some View {
        Button { showsList = list } label: {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.title3)
                Rectangle().frame(height: 1.5).opacity(showsList == list ? 1 : 0)
            }
            .foregroundStyle(showsList == list ? .primary : .secondary)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(showsList == list ? .isSelected : [])
    }
}
