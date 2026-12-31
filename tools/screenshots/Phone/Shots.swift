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

    func tapLabel(_ part: String, type: Int = 9) {
        let found = app.descendants(matching: .any).matching(NSPredicate(format: "elementType == %d AND label CONTAINS %@", type, part)).firstMatch
        if found.waitForExistence(timeout: 8) { found.tap() } else { print("MISSING \(part)\n\(app.debugDescription)") }
        Thread.sleep(forTimeInterval: 2)
    }
    func back() { app.navigationBars.buttons.firstMatch.tap(); Thread.sleep(forTimeInterval: 1.5) }
    func start() {
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launch()
        Thread.sleep(forTimeInterval: 3)
    }
    func seed() throws {
        let runs = URL(fileURLWithPath: env["RUNS"]!)
        for file in try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: env["SEED"]!), includingPropertiesForKeys: nil) {
            try? FileManager.default.copyItem(at: file, to: runs.appending(path: file.lastPathComponent))
        }
    }
    /// 共有画面の項目を押す
    func activity(_ names: [String]) {
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", names)).firstMatch
        if item.waitForExistence(timeout: 10) { item.tap() } else { print("MISSING \(names)\n\(app.debugDescription)"); XCTFail("\(names)") }
    }
    func share(_ name: String) {
        app.navigationBars.buttons.element(boundBy: app.navigationBars.buttons.count - 1).tap()
        snap(name, wait: 5)
        activity(["画像を保存", "Save Image"])
        let allow = system.buttons.matching(NSPredicate(format: "label IN {'許可', 'Allow', '追加を許可', 'OK'}")).firstMatch
        if allow.waitForExistence(timeout: 5) { snap(name + "-allow", wait: 0); allow.tap() }
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testShare() throws {
        start(); tap("開発用（A）"); allow()
        app.terminate(); try seed(); app.launch(); Thread.sleep(forTimeInterval: 12)
        tab("プロフィール"); tapLabel("点"); snap("s01-detail", wait: 6)
        share("s02-share")
        for _ in 0..<4 { app.swipeUp() }
        tapLabel("計測の診断"); app.swipeUp(); snap("s03-diagnostics")
        tapLabel("記録ファイルを取り出す"); snap("s04-file", wait: 4)
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.08)).tap(); Thread.sleep(forTimeInterval: 2)
        // GPS ログを消した後は、ルートのない画像になる
        app.swipeUp(); tap("GPSログだけを削除"); Thread.sleep(forTimeInterval: 1); tap("GPSログを削除"); Thread.sleep(forTimeInterval: 4)
        snap("s05-deleted"); share("s06-share-no-route"); snap("s07-end")
    }
}
