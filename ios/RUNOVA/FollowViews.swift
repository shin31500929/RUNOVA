import RunAPI
import SwiftUI

/// 表示名で利用者を探し、フォローを申請する
struct UserSearchView: View {
    let social: Social
    @State private var text = ""
    @State private var people: [Person] = []
    /// 最後に探し終えた言葉
    @State private var searched = ""
    @State private var failed = false

    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List(people) { person in
            PersonRow(person: person, social: social) { FollowButton(person: person, social: social) }
        }
        .listStyle(.plain)
        .overlay {
            if failed {
                ContentUnavailableView("探せませんでした", systemImage: "wifi.exclamationmark", description: Text("通信を確認してください"))
            } else if query.isEmpty {
                ContentUnavailableView("ユーザーを探す", systemImage: "magnifyingglass", description: Text("表示名を入力してください"))
            } else if people.isEmpty, searched == query {
                ContentUnavailableView("見つかりませんでした", systemImage: "magnifyingglass", description: Text("別の表示名でお試しください"))
            }
        }
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "表示名")
        .autocorrectionDisabled()
        .navigationTitle("ユーザーを探す")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: query) {
            try? await Task.sleep(for: .seconds(0.3)) // 入力が止まるのを待つ
            if !Task.isCancelled { await search() }
        }
        // フォローや取り消しの結果を、ボタンに反映する
        .onChange(of: social.changes) { Task { await search() } }
        .followFailureAlert(social)
    }

    private func search() async {
        let query = String(query.prefix(50))
        guard !query.isEmpty else {
            people = []
            failed = false
            return
        }
        let found = await social.search(query)
        guard !Task.isCancelled, query == String(self.query.prefix(50)) else { return }
        failed = found == nil
        people = found ?? []
        searched = self.query
    }
}

/// フォロワーかフォロー中の一覧。フォロワーには、届いた申請も出す
struct FollowListView: View {
    enum Kind { case followers, following }
    let kind: Kind
    let social: Social

    var body: some View {
        List {
            if let follows = social.follows {
                switch kind {
                case .followers:
                    if !follows.requests.isEmpty {
                        Section("フォローの申請") {
                            ForEach(follows.requests) { person in
                                PersonRow(person: person, social: social) {
                                    AsyncButton("承認") { await social.approve(person) }.buttonStyle(.borderedProminent)
                                    AsyncButton("削除") { await social.removeFollower(person) }.buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                    Section(follows.requests.isEmpty ? "" : "フォロワー") {
                        ForEach(follows.followers) { person in
                            PersonRow(person: person, social: social) {
                                if person.followStatus == .none { FollowButton(person: person, social: social) }
                                RemoveFollowerButton(person: person, social: social)
                            }
                        }
                    }
                case .following:
                    ForEach(follows.following) { person in
                        PersonRow(person: person, social: social) { FollowButton(person: person, social: social) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if let follows = social.follows {
                if kind == .followers, follows.requests.isEmpty, follows.followers.isEmpty {
                    ContentUnavailableView("フォロワーはいません", systemImage: "person.2", description: Text("申請が届くと、ここで承認できます"))
                } else if kind == .following, follows.following.isEmpty {
                    ContentUnavailableView {
                        Label("フォロー中の人はいません", systemImage: "person.2")
                    } actions: {
                        NavigationLink("ユーザーを探す") { UserSearchView(social: social) }
                    }
                }
            } else {
                ContentUnavailableView("読み込めませんでした", systemImage: "wifi.exclamationmark", description: Text("下に引くと、もう一度読み込みます"))
            }
        }
        .navigationTitle(kind == .followers ? "フォロワー" : "フォロー中")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await social.refreshFollows() }
        .task { await social.refreshFollows() }
        .followFailureAlert(social)
    }
}

private struct PersonRow<Actions: View>: View {
    let person: Person
    let social: Social
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            RemoteAvatar(id: person.id, version: person.avatarUrl, size: 44, social: social)
            Text(person.displayName).font(.subheadline.bold()).lineLimit(2)
            Spacer()
            actions.controlSize(.small)
        }
    }
}

private struct FollowButton: View {
    let person: Person
    let social: Social
    @State private var confirms = false

    var body: some View {
        switch person.followStatus {
        case .none: AsyncButton("フォロー") { await social.follow(person) }.buttonStyle(.borderedProminent)
        case .requested: AsyncButton("申請済み") { await social.unfollow(person) }.buttonStyle(.bordered).accessibilityHint("申請を取り消します")
        case .following:
            Button("フォロー中") { confirms = true }
                .buttonStyle(.bordered)
                .confirmationDialog("\(person.displayName)さんのフォローをやめますか？", isPresented: $confirms, titleVisibility: .visible) {
                    Button("フォローをやめる", role: .destructive) { Task { await social.unfollow(person) } }
                } message: {
                    Text("もう一度見るには、申請し直して承認してもらう必要があります。")
                }
        }
    }
}

private struct RemoveFollowerButton: View {
    let person: Person
    let social: Social
    @State private var confirms = false

    var body: some View {
        Button("削除") { confirms = true }
            .buttonStyle(.bordered)
            .confirmationDialog("\(person.displayName)さんをフォロワーから外しますか？", isPresented: $confirms, titleVisibility: .visible) {
                Button("フォロワーから外す", role: .destructive) { Task { await social.removeFollower(person) } }
            } message: {
                Text("あなたの記録は見えなくなります。相手には知らせません。")
            }
    }
}

/// 通信が終わるまで、もう一度押せないボタン
private struct AsyncButton: View {
    let title: String
    let action: () async -> Void
    @State private var isWorking = false

    init(_ title: String, action: @escaping () async -> Void) { (self.title, self.action) = (title, action) }

    var body: some View {
        Button(title) {
            isWorking = true
            Task {
                await action()
                isWorking = false
            }
        }
        .disabled(isWorking)
    }
}

private extension View {
    func followFailureAlert(_ social: Social) -> some View {
        alert("変更できませんでした", isPresented: Binding { social.actionFailed } set: { social.actionFailed = $0 }) {} message: {
            Text("通信を確認して、もう一度お試しください")
        }
    }
}
