import Foundation
import Observation
import RunAPI
import UIKit

/// タイムラインとフォローの状態。サーバーにあるものなので、端末には残さない。
@MainActor @Observable
final class Social {
    private(set) var posts: [Post] = []
    /// 一度でも読み終えたか
    private(set) var isLoaded = false
    private(set) var timelineFailed = false
    /// まだ読み込めていなければ nil
    private(set) var follows: Follows?
    /// フォローや承認の通信に失敗した
    var actionFailed = false
    /// フォローや承認をするたびに増える。申請しただけでは follows が変わらないため、検索結果はこれを見て読み直す
    private(set) var changes = 0
    @ObservationIgnored let sync: ServerSync
    @ObservationIgnored private var nextCursor: String?
    @ObservationIgnored private var isLoadingMore = false
    /// 新しく読み込むたびに増やし、後から届いた古い結果を捨てる
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var followLoads = 0
    @ObservationIgnored private let avatars = NSCache<NSString, UIImage>()

    init(sync: ServerSync) { self.sync = sync }

    /// アカウントが変わったとき。前の人に見えていたものを残さない
    func reset() {
        loads += 1
        followLoads += 1
        posts = []
        nextCursor = nil
        follows = nil
        isLoaded = false
        timelineFailed = false
        avatars.removeAllObjects()
    }

    func refresh() async {
        async let timeline: Void = refreshTimeline()
        async let follows: Void = refreshFollows()
        _ = await (timeline, follows)
    }

    func refreshTimeline() async {
        guard sync.isLoggedIn else { return }
        loads += 1
        let current = loads
        let page = try? await sync.perform { try await $0.timeline(as: $1) }
        guard current == loads, !Task.isCancelled else { return }
        timelineFailed = page == nil
        guard let page else { return }
        posts = page.items
        nextCursor = page.nextCursor
        isLoaded = true
    }

    /// 最後の投稿が見えたら、続きを読む
    func loadMore(after post: Post) async {
        guard post.id == posts.last?.id, let cursor = nextCursor, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let current = loads
        guard let page = try? await sync.perform({ try await $0.timeline(after: cursor, as: $1) }), current == loads else { return }
        let known = Set(posts.map(\.id))
        posts += page.items.filter { !known.contains($0.id) }
        nextCursor = page.nextCursor
    }

    func refreshFollows() async {
        guard sync.isLoggedIn else { return }
        followLoads += 1
        let current = followLoads
        guard let follows = try? await sync.perform({ try await $0.follows(as: $1) }), current == followLoads else { return }
        self.follows = follows
    }

    /// 通信できなければ nil
    func search(_ text: String) async -> [Person]? { try? await sync.perform { try await $0.searchUsers(text, as: $1) } }

    func follow(_ person: Person) async { await act { try await $0.follow(person.id, as: $1) } }
    func unfollow(_ person: Person) async { await act { try await $0.unfollow(person.id, as: $1) } }
    func approve(_ person: Person) async { await act { try await $0.approveFollower(person.id, as: $1) } }
    func removeFollower(_ person: Person) async { await act { try await $0.removeFollower(person.id, as: $1) } }

    private func act(_ action: (APIClient, UUID) async throws -> Void) async {
        do { try await sync.perform(action) } catch { actionFailed = true }
        changes += 1
        await refresh()
    }

    func avatar(of id: UUID, version: String?) async -> UIImage? {
        guard let version else { return nil }
        if let known = avatars.object(forKey: version as NSString) { return known }
        guard let data = try? await sync.perform({ try await $0.avatar(of: id, as: $1) }), let image = UIImage(data: data) else { return nil }
        avatars.setObject(image, forKey: version as NSString)
        return image
    }
}
