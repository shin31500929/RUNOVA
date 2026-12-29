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
public func syncPendingRuns(store: RunStore, client: APIClient) async -> SyncOutcome {
    guard let userID = client.userID else { return .loginRequired }
    do { try store.claimRuns(for: userID) } catch { return .retryLater }
    var remains = false, failuresInRow = 0
    for run in store.all().reversed() where run.isFinished && store.owner(of: run.header.id) == userID && !store.isSynced(run.header.id) && !store.isRejected(run.header.id) {
        do {
            try await client.upload(run, as: userID)
            try store.markSynced(run.header.id)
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
