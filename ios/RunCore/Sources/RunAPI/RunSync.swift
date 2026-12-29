import Foundation
import RunCore

public enum SyncOutcome: Sendable, Equatable {
    case done
    /// 圏外などで残りがある。後で送り直す
    case retryLater
    case loginRequired
}

/// 記録そのものに原因があり、送り直しても変わらないエラー
private let permanentCodes: Set = ["invalid_request", "payload_too_large", "run_id_unavailable"]

/// ログイン中のアカウントの未送信の記録を、古い順にすべて送る。
/// 心拍数の保存に同意していれば、送信済みの記録も、心拍数がまだ届いていないものは版を上げて送り直す。
public func syncPendingRuns(store: RunStore, client: APIClient) async -> SyncOutcome {
    guard let userID = client.userID else { return .loginRequired }
    do { try store.claimRuns(for: userID) } catch { return .retryLater }
    do {
        _ = try await client.me(as: userID)
    } catch APIError.loginRequired {
        return .loginRequired
    } catch {
        return .retryLater // 同意を確かめられないまま送ると、心拍数の有無を決められない
    }
    var remains = false, failuresInRow = 0
    for run in store.all().reversed() where run.isFinished && store.owner(of: run.header.id) == userID && !store.isRejected(run.header.id) {
        let copy = store.serverCopy(of: run.header.id)
        // 送っている途中で撤回されることもあるため、1 件ごとに確かめる
        let consent = (await client.heartRateConsent(of: userID) ?? nil).flatMap { $0.isCurrent ? $0 : nil }
        let needsHeartRate = consent != nil && !run.heartRates.isEmpty
        if let copy, !needsHeartRate || copy.heartRateConsent == consent?.grantedAt { continue }
        do {
            let saved = try await client.upload(run, revision: copy.map { $0.revision + 1 } ?? 1, as: userID)
            try store.markSynced(run.header.id, as: saved)
            // 前に送った同じ版が、心拍数なしで保存されていた。次は版を上げて送る
            if needsHeartRate, saved.heartRateConsent == nil { remains = true }
            failuresInRow = 0
        } catch APIError.loginRequired {
            return .loginRequired
        } catch APIError.rejected(let code) where permanentCodes.contains(code) {
            // 1 件が受け付けられなくても、ほかの記録は送る。記録は端末に残る
            try? store.markRejected(run.header.id)
        } catch {
            // 1 件だけの失敗でほかの記録を止めない。続けて失敗したら圏外とみなす
            remains = true
            failuresInRow += 1
            if failuresInRow == 2 { break }
        }
    }
    return remains ? .retryLater : .done
}
