import Foundation

/// iPhone から Watch へ送る設定。applicationContext で送るため、届くのは常に最新の 1 つだけ。
public struct WatchContext: Equatable, Sendable {
    /// 秒/km。未設定なら nil
    public var defaultPaceS: Int?

    public init(defaultPaceS: Int?) { self.defaultPaceS = defaultPaceS }

    /// まだ何も届いていなければ nil。届いた「未設定」と区別し、控えを誤って消さないようにする
    public init?(_ dictionary: [String: Any]) {
        guard let pace = dictionary[Self.key] as? Int else { return nil }
        defaultPaceS = pace > 0 ? pace : nil
    }

    /// 未設定は 0 で表す（applicationContext には null を入れられない）
    public var dictionary: [String: Any] { [Self.key: defaultPaceS ?? 0] }

    private static let key = "defaultPaceS"
}
