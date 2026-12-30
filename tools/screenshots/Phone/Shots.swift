import XCTest

/// 画面を順に開いて撮る。1 か所で失敗しても、残りを撮り続ける
final class Shots: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.shin31500929.runova")
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let env = ProcessInfo.processInfo.environment
    /// ヘルスケアの許可の画面を出しているアプリのうち、いま動いているもの
    var health: [XCUIApplication] { (env["HEALTH"] ?? "").split(separator: ",").map { XCUIApplication(bundleIdentifier: String($0)) }.filter { $0.state == .runningForeground || $0.state == .runningBackground } }
    override func setUp() { continueAfterFailure = true }

    func snap(_ name: String, wait: Double = 1.2) {
        Thread.sleep(forTimeInterval: wait)
        try! XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: env["SHOTS"]! + "/\(name).png"))
    }
    @discardableResult func tap(_ label: String, timeout: Double = 8, last: Bool = false) -> Bool {
        let all = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == 9 OR elementType == 40 OR elementType == 75 OR elementType == 54)", label))
        guard all.firstMatch.waitForExistence(timeout: timeout) else {
            print("MISSING \(label)\n\(app.debugDescription)")
            snap("zz-missing-\(label)", wait: 0)
            return false
        }
        (last ? all.element(boundBy: all.count - 1) : all.firstMatch).tap()
        return true
    }
    func seen(_ label: String, _ timeout: Double = 10) -> Bool { app.staticTexts[label].waitForExistence(timeout: timeout) }
    func closeDialog() {
        if app.buttons["キャンセル"].exists { app.buttons["キャンセル"].tap() } else { app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.12)).tap() }
        Thread.sleep(forTimeInterval: 1)
    }
    func menu(_ item: String?) { tap("アカウント"); Thread.sleep(forTimeInterval: 1); if let item { tap(item) } }

    /// ヘルスケアの許可。位置情報は先に許可してある
    func allow() {
        let sheet = XCUIApplication(bundleIdentifier: "com.apple.HealthPrivacyService")
        let all = sheet.staticTexts.matching(NSPredicate(format: "label IN {'すべてオンにする', 'Turn On All'}")).firstMatch
        if all.waitForExistence(timeout: 15) {
            all.tap()
            Thread.sleep(forTimeInterval: 2)
            sheet.buttons["UIA.Health.Allow.Button"].tap()
        }
        Thread.sleep(forTimeInterval: 4)
    }

    func tab(_ name: String) { app.tabBars.buttons[name].tap(); Thread.sleep(forTimeInterval: 1.5) }

    /// 開発用サーバーを、別の利用者として使う
    func api(_ method: String, _ path: String, as name: String) {
        func send(_ method: String, _ path: String, _ body: String?, _ token: String?) -> [String: Any] {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:8080/v1" + path)!)
            request.httpMethod = method
            request.httpBody = body.map { Data($0.utf8) }
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            let done = expectation(description: path); var out: [String: Any] = [:]
            URLSession.shared.dataTask(with: request) { data, response, _ in
                print("API", method, path, (response as? HTTPURLResponse)?.statusCode ?? 0)
                out = (try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any] ?? [:]
                done.fulfill()
            }.resume()
            wait(for: [done], timeout: 20)
            return out
        }
        func login(_ name: String) -> (id: String, token: String) {
            let got = send("POST", "/auth/sessions", #"{"provider":"google","id_token":"dev:\#(name)","nonce":"0123456789abcdef"}"#, nil)
            return ((got["me"] as! [String: Any])["id"] as! String, (got["tokens"] as! [String: Any])["access_token"] as! String)
        }
        _ = send(method, path.replacingOccurrences(of: "{A}", with: login("A").id), nil, login(name).token)
    }

    /// 地図の上の、割合で指定した場所をタップする
    func tapMap(_ x: Double, _ y: Double) {
        app.coordinate(withNormalizedOffset: .init(dx: x, dy: y)).tap()
        Thread.sleep(forTimeInterval: 4)
    }

    func test() throws {
        // シミュレーターの言語の設定が効かないことがある
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launch()
        Thread.sleep(forTimeInterval: 2)
        tap("開発用（A）")
        allow()
        snap("c01-run")
        tap("ルートを作る")
        let opened = app.buttons["作る"].waitForExistence(timeout: 10)
        print("CHECK 最初のタップで開いた: \(opened)")
        if !opened { snap("zz-not-opened"); tap("ルートを作る") }
        snap("c02-editor-empty", wait: 25)
        let field0 = app.textFields.firstMatch
        print("CHECK AIを使える: \(field0.exists)")
        func waitForCourse() { _ = app.staticTexts["ルートを考えています"].waitForExistence(timeout: 3); for _ in 0..<90 where app.staticTexts["ルートを考えています"].exists { Thread.sleep(forTimeInterval: 1) } }
        func pick(_ now: String, _ item: String) {
            print("CHECK ボタン: \(app.buttons.allElementsBoundByIndex.map { $0.label })")
            let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", now)).firstMatch
            if found.exists { found.tap() } else { print("MISSING \(now)") }; Thread.sleep(forTimeInterval: 1)
            tap(item, last: true); Thread.sleep(forTimeInterval: 1)
        }
        // 現在地から距離で
        tap("作る"); snap("c03-making", wait: 0.3); waitForCourse(); snap("c04-here-5km", wait: 3)
        // 地図で選んだ地点から時間で
        pick("現在地", "地図で選ぶ"); snap("c04a-choose-start")
        tapMap(0.3, 0.3)
        pick("決め方", "時間"); snap("c04b-time")
        tap("作る"); waitForCourse(); snap("c04c-pin-30min", wait: 3)
        if field0.exists {
            for (n, wish) in ["日比谷公園を通る", "川沿いを40分"].enumerated() {
                field0.tap(); field0.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + wish)
                if n == 0 { snap("c04d-typing") }
                tap("作る"); waitForCourse(); snap("c04e-ai-\(n)", wait: 3)
            }
        }
        tap("別の案"); waitForCourse(); snap("c05-another", wait: 3)
        tap("1つ戻す"); snap("c06-undo")
        tap("道に沿う"); tapMap(0.3, 0.2); snap("c07-straight")
        tap("道に沿う"); tap("スタートへ戻る"); snap("c08-loop", wait: 12)
        tap("キャンセル"); snap("c09-discard"); app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.96)).tap(); Thread.sleep(forTimeInterval: 1)
        app.navigationBars.buttons["保存"].tap(); snap("c10-name")
        let field = app.alerts.textFields.firstMatch
        if field.waitForExistence(timeout: 5) { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30) + "朝のコース") }
        app.alerts.buttons["保存"].tap()
        snap("c11-selected", wait: 5)
        app.descendants(matching: .any).matching(NSPredicate(format: "elementType == 9 AND label CONTAINS '朝のコース'")).firstMatch.tap()
        snap("c12-list", wait: 2)
        tap("新しいルートを作る"); Thread.sleep(forTimeInterval: 5)
        tapMap(0.5, 0.45); tapMap(0.6, 0.3); Thread.sleep(forTimeInterval: 12)
        app.navigationBars.buttons["保存"].tap(); Thread.sleep(forTimeInterval: 1); app.alerts.buttons["保存"].tap()
        snap("c13-second-selected", wait: 4)
        app.descendants(matching: .any).matching(NSPredicate(format: "elementType == 9 AND label CONTAINS 'kmのルート'")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 2)
        app.descendants(matching: .any).matching(NSPredicate(format: "elementType == 9 AND label CONTAINS '朝のコース'")).firstMatch.tap()
        snap("c14-first-selected", wait: 3)

        tap("スタート")
        _ = app.buttons["一時停止"].waitForExistence(timeout: 15)
        snap("c15-recording", wait: 25)
        tap("ルート全体を見る"); snap("c16-recording-all", wait: 4)
        app.terminate(); app.launch()
        snap("c17-recovery", wait: 5)
        tap("続ける")
        _ = app.buttons["一時停止"].waitForExistence(timeout: 10)
        snap("c18-recovered", wait: 6)
        tap("終了"); Thread.sleep(forTimeInterval: 1); tap("終了して保存"); Thread.sleep(forTimeInterval: 5)
        tab("走る"); snap("c19-after-finish", wait: 2)

        // 削除と、ルートなしの計測
        app.descendants(matching: .any).matching(NSPredicate(format: "elementType == 9 AND label CONTAINS '朝のコース'")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 2)
        app.descendants(matching: .any).matching(NSPredicate(format: "elementType == 9 AND label CONTAINS '朝のコース'")).firstMatch.swipeLeft()
        snap("c20-delete"); tap("削除"); snap("c21-deleted")
        app.navigationBars.buttons.firstMatch.tap(); snap("c22-none")
        tap("スタート")
        _ = app.buttons["一時停止"].waitForExistence(timeout: 15)
        snap("c23-recording-none", wait: 5)
        tap("終了"); Thread.sleep(forTimeInterval: 1); tap("終了して保存"); Thread.sleep(forTimeInterval: 5)

        // 別の人には、作ったルートが見えない
        tab("プロフィール"); tap("メニュー"); tap("ログアウト"); Thread.sleep(forTimeInterval: 3)
        tap("開発用（B）"); snap("c24-other-account", wait: 5)
        app.terminate()
        app.launchArguments += ["-noAI", "YES"]
        app.launch(); Thread.sleep(forTimeInterval: 4)
        tab("走る"); tap("ルートを作る"); snap("d01-no-ai", wait: 8)
        print("CHECK AIなしで希望の欄: \(app.textFields.firstMatch.exists)")
        tap("作る"); waitForCourse(); snap("d02-no-ai-made", wait: 3)
        tap("別の案"); waitForCourse(); snap("d03-no-ai-another", wait: 3)
        app.navigationBars.buttons["保存"].tap(); Thread.sleep(forTimeInterval: 1); app.alerts.buttons["保存"].tap()
        snap("d04-no-ai-saved", wait: 4)
    }
}
