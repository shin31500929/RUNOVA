import AuthenticationServices
import Foundation
import Network
import Observation
import RunAPI
import RunCore
import UIKit

/// 端末に残っている記録をサーバーへ送り、端末にない記録をサーバーから戻す。圏外なら、つながったときに送り直す。
@MainActor @Observable
final class ServerSync {
    enum Status { case synced, sending, pending, rejected }

    private(set) var isLoggedIn = false
    private(set) var isSyncing = false
    /// サーバーから戻している途中なら、戻した件数
    private(set) var restoredCount: Int?
    var loginError: String?
    /// まだ確かめていなければ外側が nil、同意がなければ内側が nil
    private(set) var heartRateConsent: HeartRateConsent??
    private(set) var declinedHeartRateConsent = false
    /// 走るときの目標ペースの初期値。圏外でも使えるよう、端末にも控える
    private(set) var defaultTargetPaceS: Int? { didSet { if defaultTargetPaceS != oldValue { onDefaultPaceChange(defaultTargetPaceS) } } }
    /// 表示名。圏外でも出せるよう、端末にも控える。まだ取得できていなければ nil
    private(set) var displayName: String?
    /// プロフィール画像。設定していないか、まだ取得できていなければ nil
    private(set) var avatar: UIImage?
    @ObservationIgnored var onDefaultPaceChange: (Int?) -> Void = { _ in }
    /// 履歴に出す記録が変わったときに呼ぶ
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let store: RunStore
    @ObservationIgnored private let client: APIClient
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var needsAnotherPass = false
    /// アカウントの削除で消した記録を伝える
    @ObservationIgnored var onForget: ([UUID]) -> Void = { _ in }
    /// アカウントを削除した後、端末のルートも整理する。引数は、アカウントと、端末のものも消すか
    @ObservationIgnored var onAccountDeletion: (UUID, Bool) throws -> Void = { _, _ in }
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var isDeletingAccount = false
    @ObservationIgnored private var retryDelay = ServerSync.firstRetry
    @ObservationIgnored private var consentUser: UUID?
    private static let firstRetry = 30.0

    /// 送信先が決まっていないビルドでは nil になり、記録は端末にだけ残る。
    static func make(store: RunStore) -> ServerSync? {
        #if DEBUG && targetEnvironment(simulator)
        // シミュレーターは、この Mac の中のサーバーにつなぐ
        return ServerSync(store: store, baseURL: URL(string: "http://127.0.0.1:8080/v1")!)
        #else
        // Local.xcconfig の API_HOST。暗号化しない HTTP は、同じネットワークの中（.local）にだけ使う
        // ログインの方法がなければ、ログイン画面から進めなくなるため、送信先もないものとして扱う
        guard isGoogleAvailable, let host = Bundle.main.object(forInfoDictionaryKey: "APIHost") as? String, !host.isEmpty,
              let name = URL(string: "https://\(host)")?.host(),
              let url = URL(string: "\(name.hasSuffix(".local") ? "http" : "https")://\(host)/v1") else { return nil }
        return ServerSync(store: store, baseURL: url)
        #endif
    }

    private init(store: RunStore, baseURL: URL) {
        self.store = store
        client = APIClient(baseURL: baseURL, logins: KeychainLogins())
        updateLogin()
        network.pathUpdateHandler = { @Sendable [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.sync() }
        }
        network.start(queue: .main)
    }

    /// 送信が終わるたびに画面へ反映されるよう、必ず isSyncing を読む。
    func status(of run: RunSummary) -> Status {
        let sending = isSyncing
        if store.isRouteDeletionPending(run.header.id) { return sending ? .sending : .pending }
        if store.isSynced(run.header.id) { return .synced }
        if store.isRejected(run.header.id) { return .rejected }
        return sending ? .sending : .pending
    }

    func sync() {
        guard !isDeletingAccount else { return }
        guard !isSyncing else { return needsAnotherPass = true } // 送信中に増えた記録も送る
        updateLogin()
        guard isLoggedIn else { return }
        retry?.cancel()
        isSyncing = true
        syncTask = Task {
            // 走り終えてすぐ画面を閉じても、送り終えるまでの時間をもらう
            // 記録を戻すのは長くかかることがある。もらった時間が尽きたら中断し、次に開いたときに続ける
            let background = UIApplication.shared.beginBackgroundTask { [weak self] in
                MainActor.assumeIsolated { self?.syncTask?.cancel() }
            }
            var outcome: SyncOutcome
            repeat {
                needsAnotherPass = false
                outcome = await syncPendingRuns(store: store, client: client)
                if outcome != .loginRequired, !Task.isCancelled {
                    let restoration = await restoreRuns(store: store, client: client) { [weak self] in await self?.didRestore($0) }
                    if restoration != .done { outcome = restoration }
                }
            } while needsAnotherPass && outcome != .retryLater && !isDeletingAccount // 途中でアカウントが切り替わったら、新しい方で続ける
            isSyncing = false
            restoredCount = nil
            updateLogin()
            await updateConsent()
            await updateKnownProfile()
            Task { await updateAvatar() } // 画像の取得を待たずに、送信の結果を出す
            onChange()
            if outcome == .retryLater { scheduleRetry() } else { retryDelay = Self.firstRetry }
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    /// 多くても待たせないよう、戻した分から履歴に出す
    private func didRestore(_ count: Int) {
        restoredCount = count
        if count == 1 || count % 20 == 0 { onChange() }
    }

    private func scheduleRetry() {
        let delay = retryDelay
        retryDelay = min(delay * 2, 600)
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { self?.sync() }
        }
    }

    func logout() async {
        retry?.cancel()
        do { try await client.logout() } catch { loginError = "ログアウトできませんでした。もう一度お試しください" }
        updateLogin()
    }

    // MARK: アカウントの削除

    enum AccountDeletion { case done, localDataRemains, failed, loginRequired }

    func deleteAccount(deletingLocalRuns: Bool) async -> AccountDeletion {
        guard let userID = client.userID, !isDeletingAccount else { return .loginRequired }
        let declinedKey = declinedKey
        isDeletingAccount = true
        defer {
            isDeletingAccount = false
            updateLogin()
            onChange()
            sync() // 失敗したときは、止めた送信を続ける
        }
        // 送信中の記録に、削除した後で「送信済み」の印が付かないよう、先に止める
        retry?.cancel()
        syncTask?.cancel()
        await syncTask?.value

        var result = AccountDeletion.failed
        for delay in [0, 1, 3] where result == .failed {
            try? await Task.sleep(for: .seconds(delay))
            do {
                try await client.deleteAccount(userID)
                result = .done
            } catch APIError.loginRequired {
                return .loginRequired
            } catch {}
        }
        guard result == .done else { return result }
        if let declinedKey { UserDefaults.standard.removeObject(forKey: declinedKey) }
        UserDefaults.standard.removeObject(forKey: Self.paceKey(userID))
        UserDefaults.standard.removeObject(forKey: Self.nameKey(userID))
        AvatarCache(userID: userID).remove()
        var deleted: [UUID] = []
        do { try store.forget(userID, deletingRuns: deletingLocalRuns) { deleted.append($0) } } catch { result = .localDataRemains }
        do { try onAccountDeletion(userID, deletingLocalRuns) } catch { result = .localDataRemains }
        onForget(deleted)
        return result
    }

    private func updateLogin() {
        isLoggedIn = client.userID != nil
        if client.userID != consentUser {
            consentUser = client.userID
            heartRateConsent = nil
            avatar = client.userID.flatMap { AvatarCache(userID: $0).image }
        }
        defaultTargetPaceS = client.userID.flatMap { UserDefaults.standard.object(forKey: Self.paceKey($0)) as? Int }
        displayName = client.userID.flatMap { UserDefaults.standard.string(forKey: Self.nameKey($0)) }
        declinedHeartRateConsent = declinedKey.map(UserDefaults.standard.bool) ?? false
    }

    // MARK: プロフィール

    func loadProfile() async throws -> Profile {
        try await changeAccount { try await $0.me(as: $1).profile }
    }

    func updateProfile(from old: Profile, to new: Profile) async throws {
        try await changeAccount { try await $0.updateProfile(from: old, to: new, as: $1) }
    }

    private static func paceKey(_ userID: UUID) -> String { "default-target-pace-\(userID)" }
    private static func nameKey(_ userID: UUID) -> String { "display-name-\(userID)" }

    private func updateKnownProfile() async {
        guard let userID = client.userID, let profile = await client.profile(of: userID), userID == client.userID else { return }
        UserDefaults.standard.set(profile.defaultTargetPaceS, forKey: Self.paceKey(userID))
        UserDefaults.standard.set(profile.displayName, forKey: Self.nameKey(userID))
        updateLogin()
    }

    // MARK: プロフィール画像

    /// jpeg が nil なら画像を消す
    func setAvatar(_ jpeg: Data?) async throws {
        try await changeAccount { client, userID in
            try await client.setAvatar(jpeg, as: userID)
            guard userID == client.userID, let version = await client.avatarVersion(of: userID) else { return }
            // 送った画像をそのまま使い、取り直さない
            if let jpeg, let version { try? AvatarCache(userID: userID).save(jpeg, version: version) }
            avatar = jpeg.flatMap { UIImage(data: $0) }
        }
    }

    /// サーバーの画像が、控えと違うときだけ取り直す。失敗しても、次に送信するときにまた試す
    private func updateAvatar() async {
        guard let userID = client.userID, let known = await client.avatarVersion(of: userID), userID == client.userID else { return }
        let cache = AvatarCache(userID: userID)
        guard let version = known else {
            cache.remove()
            avatar = nil
            return
        }
        guard cache.version != version, let data = try? await client.avatar(as: userID), let image = UIImage(data: data) else { return }
        // 取得している間に、画像かアカウントが変わっていたら使わない
        guard await client.avatarVersion(of: userID) == .some(version), userID == client.userID else { return }
        try? cache.save(data, version: version)
        avatar = image
    }

    // MARK: タイムラインとフォロー

    var userID: UUID? { client.userID }

    /// ログイン中のアカウントで通信する。ログインが切れていたら、画面にも反映する
    func perform<T: Sendable>(_ action: (APIClient, UUID) async throws -> T) async throws -> T {
        guard let userID = client.userID else { throw APIError.loginRequired }
        do { return try await action(client, userID) } catch {
            updateLogin()
            throw error
        }
    }

    // MARK: 心拍数の同意

    /// 「同意しない」を選んだことを覚え、履歴で繰り返し勧めない。説明が変われば、もう一度だけ知らせる
    private var declinedKey: String? { client.userID.map { "heart-rate-declined-\(HeartRateConsent.currentPolicy)-\($0)" } }

    func declineHeartRateConsent() {
        guard let declinedKey else { return }
        UserDefaults.standard.set(true, forKey: declinedKey)
        declinedHeartRateConsent = true
    }

    func loadHeartRateConsent() async throws { try await changeAccount { _ = try await $0.me(as: $1) } }

    func grantHeartRateConsent() async throws {
        try await changeAccount { try await $0.grantHeartRateConsent(as: $1) }
        sync() // 端末に残っている心拍数を送る
    }

    func revokeHeartRateConsent() async throws {
        try await changeAccount { try await $0.revokeHeartRateConsent(as: $1) }
        declineHeartRateConsent() // 撤回した人に、履歴で勧め直さない
    }

    /// ログイン中のアカウントを確かめるか変え、結果を画面に反映する
    private func changeAccount<T: Sendable>(_ action: (APIClient, UUID) async throws -> T) async throws -> T {
        guard let userID = client.userID else { throw APIError.loginRequired }
        let result: T
        do {
            result = try await action(client, userID)
        } catch {
            updateLogin()
            throw error
        }
        await updateConsent()
        await updateKnownProfile()
        Task { await updateAvatar() }
        return result
    }

    /// 撤回に失敗したときなど、状態がわからない間は前の表示のままにする
    private func updateConsent() async {
        guard let userID = client.userID, let known = await client.heartRateConsent(of: userID), userID == client.userID else { return }
        updateLogin()
        heartRateConsent = .some(known)
    }

    /// Google の画面を出してログインする。authenticate はその画面を開き、戻ってきた URL を返す。
    func loginWithGoogle(authenticate: (URL, _ callbackScheme: String) async throws -> URL) async {
        guard let google = Self.googleLogin() else { return }
        do {
            let callback = try await authenticate(google.authorizationURL, google.callbackScheme)
            let credential = try await google.credential(from: callback)
            await login(provider: "google", idToken: credential.idToken, nonce: credential.nonce)
        } catch ASWebAuthenticationSessionError.canceledLogin, GoogleLogin.Failure.denied {
            // 利用者がやめた
        } catch GoogleLogin.Failure.temporary {
            loginError = "通信できませんでした。電波の良い場所でもう一度お試しください"
        } catch {
            loginError = "Googleでログインできませんでした。もう一度お試しください"
        }
    }

    static var isGoogleAvailable: Bool { googleLogin() != nil }

    private static func googleLogin() -> GoogleLogin? {
        GoogleLogin(clientID: Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String ?? "")
    }

    private func login(provider: String, idToken: String, nonce: String) async {
        do {
            _ = try await client.login(provider: provider, idToken: idToken, nonce: nonce)
            sync()
        } catch APIError.temporary {
            loginError = "サーバーに接続できませんでした。しばらくしてからもう一度お試しください"
        } catch {
            loginError = "ログインできませんでした。もう一度お試しください"
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func developmentLogin(name: String) async {
        await login(provider: "google", idToken: "dev:\(name)", nonce: UUID().uuidString)
    }
    #endif
}
