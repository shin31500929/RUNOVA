import Foundation

/// 利用者が編集できる項目
public struct Profile: Sendable, Equatable {
    public var displayName: String
    /// 秒/km。未設定なら nil
    public var defaultTargetPaceS: Int?

    public init(displayName: String, defaultTargetPaceS: Int?) {
        self.displayName = displayName
        self.defaultTargetPaceS = defaultTargetPaceS
    }

    public static func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// サーバーと同じ数え方（Unicode スカラー）で確かめる
    public static func isValid(displayName: String) -> Bool { (1...50).contains(trimmed(displayName).unicodeScalars.count) }
}

/// 変えた項目だけを送る。ほかの端末で変えた別の項目を、古い値で戻さないため。
struct ProfileChange: Encodable {
    let old, new: Profile

    enum CodingKeys: CodingKey { case displayName, defaultTargetPaceS }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if new.displayName != old.displayName { try container.encode(new.displayName, forKey: .displayName) }
        // 未設定に戻すときは、省略せず null を送る
        if new.defaultTargetPaceS != old.defaultTargetPaceS { try container.encode(new.defaultTargetPaceS, forKey: .defaultTargetPaceS) }
    }
}
