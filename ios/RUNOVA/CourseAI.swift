import FoundationModels
import Foundation
import os

/// iPhone の中の AI（Apple Intelligence）に、希望の文章から通る場所とルートの名前を決めさせる。
/// 道と距離は AI に任せず、地図で調べる
enum CourseAI {
    struct Idea: Sendable {
        let name: String
        /// 地図で探す言葉。希望になければ nil
        let place: String?
    }

    /// 使えない理由。使えるなら nil
    static var problem: String? {
        #if DEBUG && targetEnvironment(simulator)
        // AI に対応していない iPhone の画面を確かめる
        if UserDefaults.standard.bool(forKey: "noAI") { return unsupported }
        #endif
        guard #available(iOS 26.0, *) else { return "AIに希望を伝えるには、iOS 26以降が必要です" }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "AIに希望を伝えるには、設定アプリでApple Intelligenceをオンにしてください"
        case .unavailable(.modelNotReady): return "AIを準備しています。しばらくしてからお試しください"
        case .unavailable: return unsupported
        }
    }

    private static let unsupported = "このiPhoneは、AIに希望を伝える機能に対応していません。スタートと長さからルートを作れます"
    static let log = Logger(subsystem: "com.shin31500929.runova", category: "course-ai")

    @available(iOS 26.0, *)
    static func idea(for wish: String) async throws -> Idea {
        let session = LanguageModelSession(instructions: """
            あなたはランニングコースの案内役です。走る人の希望を読み、近くの地図で探す場所と、コースの名前を日本語で答えます。
            場所は、希望に書かれているものだけを答えます。希望にない場所を考えて足してはいけません。
            """)
        let answering = Task {
            try await session.respond(to: "希望: \(wish)", generating: CourseReply.self, options: GenerationOptions(temperature: 0)).content
        }
        // 準備中などで返事が来ないことがある。待ち続けず、長さだけで作れるようにする
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            answering.cancel()
        }
        defer { limit.cancel() }
        let reply = try await withTaskCancellationHandler { try await answering.value } onCancel: { answering.cancel() }
        let place = reply.place.trimmingCharacters(in: .whitespacesAndNewlines), name = reply.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Idea(name: String(name.prefix(30)), place: ["", "なし", "空", "null"].contains(place) ? nil : place)
    }
}

@available(iOS 26.0, *)
@Generable
struct CourseReply {
    @Guide(description: "地図で探す場所の名前か種類。例: 代々木公園、川、神社。希望に場所がなければ空の文字列")
    let place: String
    @Guide(description: "コースの短い名前。15文字以内")
    let name: String
}
