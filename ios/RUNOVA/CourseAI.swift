import FoundationModels
import Foundation

/// iPhone の中の AI（Apple Intelligence）に、希望の文章から通る場所とルートの名前を決めさせる。
/// 道と距離は AI に任せず、地図で調べる
enum CourseAI {
    struct Idea: Sendable {
        let name: String
        /// 地図で探す言葉。希望になければ nil
        let place: String?
        /// 文章に数字がないときに使う
        let distanceKm: Double
    }

    /// 使えない理由。使えるなら nil
    static var problem: String? {
        guard #available(iOS 26.0, *) else { return "AIを使うには、iOS 26以降が必要です" }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "AIを使うには、設定アプリでApple Intelligenceをオンにしてください"
        case .unavailable(.modelNotReady): return "AIを準備しています。しばらくしてからお試しください"
        case .unavailable: return "このiPhoneはApple Intelligenceに対応していないため、AIを使えません"
        }
    }

    @available(iOS 26.0, *)
    static func idea(for wish: String, usualKm: Double) async throws -> Idea {
        let session = LanguageModelSession(instructions: """
            あなたはランニングコースの案内役です。走る人の希望を読み、近くの地図で探す場所と、走る距離、コースの名前を日本語で答えます。
            場所は、希望に書かれているものだけを答えます。希望にない場所を考えて足してはいけません。
            """)
        let reply = try await session.respond(to: "いつもの距離: \(usualKm) km\n希望: \(wish)", generating: CourseReply.self,
                                              options: GenerationOptions(temperature: 0)).content
        let place = reply.place.trimmingCharacters(in: .whitespacesAndNewlines), name = reply.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Idea(name: String(name.prefix(30)), place: ["", "なし", "空", "null"].contains(place) ? nil : place, distanceKm: reply.distanceKm)
    }
}

@available(iOS 26.0, *)
@Generable
struct CourseReply {
    @Guide(description: "地図で探す場所の名前か種類。例: 代々木公園、川、神社。希望に場所がなければ空の文字列")
    let place: String
    @Guide(description: "走る距離（km）。軽めや長めなどの希望があれば、いつもの距離から増減する", .range(0.5...42))
    let distanceKm: Double
    @Guide(description: "コースの短い名前。15文字以内")
    let name: String
}
