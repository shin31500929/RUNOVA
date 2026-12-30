import RunAPI
import SwiftUI

/// 丸く切り抜いたプロフィール画像。なければ人の形を出す
struct AvatarView: View {
    let image: UIImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }
}

/// 圏外でも表示できるよう、アカウントごとに端末へ控えた画像。消えてもサーバーから取り直せる
struct AvatarCache {
    let userID: UUID

    private var file: URL { .cachesDirectory.appending(path: "avatar-\(userID).jpg") }
    private var key: String { "avatar-version-\(userID)" }

    /// 控えた画像の版。画像の本体が消えていれば nil
    var version: String? { FileManager.default.fileExists(atPath: file.path) ? UserDefaults.standard.string(forKey: key) : nil }
    var image: UIImage? { version == nil ? nil : UIImage(contentsOfFile: file.path) }

    func save(_ data: Data, version: String) throws {
        UserDefaults.standard.removeObject(forKey: key) // 途中で失敗しても、古い版の印と新しい画像が組にならないようにする
        try data.write(to: file, options: .atomic)
        UserDefaults.standard.set(version, forKey: key)
    }

    func remove() {
        UserDefaults.standard.removeObject(forKey: key)
        try? FileManager.default.removeItem(at: file)
    }
}
