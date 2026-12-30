import RunAPI
import RunCore
import SwiftUI

/// 「タイムライン」タブ。自分とフォロー中の人の走行が、保存されると自動で並ぶ
struct TimelineTab: View {
    let social: Social?

    var body: some View {
        NavigationStack {
            Group {
                if let social, social.sync.isLoggedIn {
                    TimelineList(social: social)
                } else {
                    ContentUnavailableView("タイムラインを使えません", systemImage: "house", description: Text("ログインすると、自分とフォロー中の人の記録が並びます"))
                }
            }
            .navigationTitle("タイムライン")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct TimelineList: View {
    let social: Social

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 28) {
                if social.timelineFailed, !social.posts.isEmpty {
                    Label("新しい投稿を読み込めませんでした", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(social.posts) { post in
                    PostCard(post: post, social: social).task { await social.loadMore(after: post) }
                }
            }
            .padding(.vertical, 8)
        }
        .overlay {
            if social.posts.isEmpty {
                if social.timelineFailed {
                    ContentUnavailableView {
                        Label("読み込めませんでした", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("サーバーに接続できません。通信を確認してください")
                    } actions: {
                        Button("もう一度読み込む") { Task { await social.refresh() } }
                    }
                } else if social.isLoaded {
                    ContentUnavailableView {
                        Label("まだ投稿がありません", systemImage: "figure.run")
                    } description: {
                        Text("走った記録は、ここに自動で投稿されます。フォローした人の記録も届きます")
                    } actions: {
                        NavigationLink("ユーザーを探す") { UserSearchView(social: social) }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .refreshable { await social.refresh() }
        .task { await social.refresh() }
        // 走った記録を送り終えたら、すぐに載せる
        .onChange(of: social.sync.isSyncing) { _, isSyncing in if !isSyncing { Task { await social.refreshTimeline() } } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { UserSearchView(social: social) } label: { Label("ユーザーを探す", systemImage: "magnifyingglass") }
            }
        }
    }
}

private struct PostCard: View {
    let post: Post
    let social: Social

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RemoteAvatar(id: post.user.id, version: post.user.avatarUrl, size: 36, social: social)
                VStack(alignment: .leading, spacing: 0) {
                    Text(post.user.displayName).font(.subheadline.bold()).lineLimit(1)
                    Text(date).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)
            Color(.splashBackground)
                .aspectRatio(outline == nil ? 2 : 1, contentMode: .fit)
                .overlay {
                    if let outline {
                        outline.stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                            .padding(.horizontal, 56).padding(.top, 32).padding(.bottom, 88)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(Format.km(post.distanceM)).font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                        Text("km").font(.headline)
                    }
                    .foregroundStyle(.white)
                    .padding()
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            HStack(spacing: 28) {
                figure("時間", Format.duration(ms: post.movingMs))
                figure("平均ペース", "\(Format.pace(post.avgPaceS)) /km")
                if let score = post.scoreTotal { figure("スコア", "\(score)点") }
            }
            .padding(.horizontal)
        }
        .accessibilityElement(children: .combine)
    }

    /// 走った土地の時刻
    private var date: String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = TimeZone(identifier: post.timeZone) ?? .current
        return post.startedAt.formatted(style)
    }

    private var outline: RouteOutline? {
        post.route.flatMap { RouteOutline($0.map { $0.filter { $0.count == 2 }.map { ($0[0], $0[1]) } }) }
    }

    private func figure(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.headline.monospacedDigit())
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// ほかの利用者の画像
struct RemoteAvatar: View {
    let id: UUID
    let version: String?
    let size: CGFloat
    let social: Social
    @State private var image: UIImage?

    var body: some View {
        AvatarView(image: image, size: size)
            .accessibilityHidden(true)
            .task(id: version) { image = await social.avatar(of: id, version: version) }
    }
}
