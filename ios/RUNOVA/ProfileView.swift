import PhotosUI
import RunAPI
import RunCore
import SwiftUI

/// 画像、表示名、デフォルトの目標ペースの編集
struct ProfileView: View {
    let sync: ServerSync
    @Environment(\.dismiss) private var dismiss
    /// 編集を始めたときの値。まだ読み込めていなければ nil
    @State private var original: Profile?
    @State private var name = ""
    @State private var usesPace = false
    @State private var paceS = 360
    @State private var picked: PhotosPickerItem?
    @State private var newAvatar = NewAvatar.unchanged
    @State private var isPreparingAvatar = false
    @State private var isWorking = false
    @State private var error: String?

    /// 「保存」を押すまでは送らない
    private enum NewAvatar {
        case unchanged, removed
        case chosen(jpeg: Data, image: UIImage)
    }

    var body: some View {
        NavigationStack {
            Form {
                if original != nil { fields } else if isWorking { ProgressView().frame(maxWidth: .infinity) }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        if original == nil { Button("もう一度読み込む") { Task { await load() } } }
                    }
                }
            }
            .disabled(isWorking)
            .navigationTitle("プロフィール")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() }.disabled(isWorking) }
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking, original != nil { ProgressView() } else { Button("保存") { Task { await save() } }.disabled(!canSave) }
                }
            }
        }
        .interactiveDismissDisabled(isWorking || isPreparingAvatar || edited != original || changesAvatar)
        .task { await load() }
        .task(id: picked) { await prepareAvatar() }
        .onChange(of: sync.isLoggedIn) { if !sync.isLoggedIn { dismiss() } }
    }

    @ViewBuilder private var fields: some View {
        Section {
            AvatarView(image: shownAvatar, size: 96)
                .overlay { if isPreparingAvatar { ProgressView() } }
                .frame(maxWidth: .infinity)
                .accessibilityLabel(shownAvatar == nil ? "プロフィール画像は未設定" : "プロフィール画像")
            PhotosPicker(selection: $picked, matching: .images) { Label("写真を選ぶ", systemImage: "photo") }
            if shownAvatar != nil {
                Button("画像を削除", systemImage: "trash", role: .destructive) {
                    picked = nil
                    newAvatar = sync.avatar == nil ? .unchanged : .removed
                }
            }
        } header: {
            Text("プロフィール画像")
        } footer: {
            Text("写真の中央を丸く切り抜いて使います。")
        }
        .disabled(isPreparingAvatar)
        Section {
            TextField("表示名", text: $name).textContentType(.nickname).submitLabel(.done)
        } header: {
            Text("表示名")
        } footer: {
            if !Profile.isValid(displayName: name) { Text("1〜50文字で入力してください").foregroundStyle(.red) }
        }
        Section {
            Toggle("デフォルトの目標ペース", isOn: $usesPace)
            if usesPace { PacePicker(title: "ペース", paceS: $paceS) }
        } footer: {
            Text(usesPace ? "走るとき、目標ペースはこの値から始まります。Watchにも反映されます。" : "走るとき、目標ペースは前回の値から始まります。")
        }
    }

    private var edited: Profile? {
        original.map { _ in Profile(displayName: Profile.trimmed(name), defaultTargetPaceS: usesPace ? paceS : nil) }
    }

    private var shownAvatar: UIImage? {
        switch newAvatar {
        case .unchanged: sync.avatar
        case .removed: nil
        case .chosen(_, let image): image
        }
    }

    private var changesAvatar: Bool { if case .unchanged = newAvatar { false } else { true } }

    private var canSave: Bool {
        edited != nil && (edited != original || changesAvatar) && !isPreparingAvatar && Profile.isValid(displayName: name)
    }

    /// 選んだ写真を、送れる大きさにする
    private func prepareAvatar() async {
        guard let picked else { return }
        isPreparingAvatar = true
        error = nil
        let data = try? await picked.loadTransferable(type: Data.self)
        let jpeg = await Task.detached { data.flatMap(AvatarImage.jpeg) }.value
        isPreparingAvatar = false
        guard !Task.isCancelled else { return }
        if let jpeg, let image = UIImage(data: jpeg) {
            newAvatar = .chosen(jpeg: jpeg, image: image)
        } else {
            error = "写真を読み込めませんでした。別の写真でお試しください"
        }
        self.picked = nil // 同じ写真をもう一度選べるようにする
    }

    private func load() async {
        await perform("プロフィールを読み込めませんでした。通信を確認してください") {
            let profile = try await sync.loadProfile()
            original = profile
            name = profile.displayName
            usesPace = profile.defaultTargetPaceS != nil
            paceS = profile.defaultTargetPaceS ?? GoalPicker.lastGoal().paceS
        }
    }

    private func save() async {
        guard let original, let edited else { return }
        await perform("保存できませんでした。通信を確認して、もう一度お試しください") {
            try await sync.updateProfile(from: original, to: edited)
            self.original = edited // 画像だけ失敗したとき、残りだけを送り直す
            switch newAvatar {
            case .unchanged: break
            case .removed: try await sync.setAvatar(nil)
            case .chosen(let jpeg, _): try await sync.setAvatar(jpeg)
            }
            dismiss()
        }
    }

    private func perform(_ failure: String, _ action: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        error = nil
        do { try await action() } catch is CancellationError {} catch { self.error = failure }
        isWorking = false
    }
}
