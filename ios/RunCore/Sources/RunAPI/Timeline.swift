import Foundation

/// 自分やフォロー中の人の走行。心拍数は含まない
public struct Post: Decodable, Sendable, Identifiable, Equatable {
    public struct Author: Decodable, Sendable, Equatable {
        public let id: UUID
        public let displayName: String
        /// 画像を変えるたびに変わる。画像がなければ nil
        public let avatarUrl: String?
    }

    public let runId: UUID
    public let user: Author
    public let startedAt: Date
    public let timeZone: String
    public let distanceM: Double
    public let movingMs: Int
    public let avgPaceS: Double?
    public let scoreTotal: Int?
    /// 途切れるごとに分けた線。点は [緯度, 経度]。ほかの人の走行では、出発地と到着地のまわりをサーバーが除いてある
    public let route: [[[Double]]]?

    public var id: UUID { runId }
}

public struct TimelinePage: Decodable, Sendable {
    public let items: [Post]
    /// nil なら続きはない
    public let nextCursor: String?
}

public struct Person: Decodable, Sendable, Identifiable, Equatable {
    /// 自分からその人へのフォローの状態
    public enum FollowStatus: String, Decodable, Sendable { case none, requested, following }

    public let id: UUID
    public let displayName: String
    public let avatarUrl: String?
    public let followStatus: FollowStatus
}

public struct Follows: Decodable, Sendable, Equatable {
    /// 自分への、まだ承認していない申請
    public let requests: [Person]
    public let followers: [Person]
    public let following: [Person]
}
