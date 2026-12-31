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
        let opened = app.buttons["3つの案を作る"].waitForExistence(timeout: 10)
        print("CHECK 最初のタップで開いた: \(opened)")
        snap("c02-conditions", wait: 25)
        let field = app.textFields.firstMatch
        print("CHECK AIを使える: \(field.exists)")
        let thinking = app.descendants(matching: .any).matching(NSPredicate(format: "label == '3つの案を考えています'")).firstMatch
        func cards() -> XCUIElementQuery { app.buttons.matching(NSPredicate(format: "label CONTAINS 'まわり' OR label CONTAINS '片道、'")) }
        func waitForPlans(_ name: String) {
            let began = Date()
            _ = thinking.waitForExistence(timeout: 3)
            for _ in 0..<300 where thinking.exists { Thread.sleep(forTimeInterval: 0.5) }
            print("CHECK \(name): \(Int(Date().timeIntervalSince(began)))秒 \(cards().allElementsBoundByIndex.map { $0.label })")
            snap(name, wait: 3)
        }
        func pick(_ now: String, _ item: String) {
            let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", now)).firstMatch
            if found.exists { found.tap() } else { print("MISSING \(now)") }; Thread.sleep(forTimeInterval: 1)
            tap(item, last: true); Thread.sleep(forTimeInterval: 1)
        }
        func tapLabel(_ part: String) {
            let found = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
            if found.waitForExistence(timeout: 5) { found.tap() } else { print("MISSING \(part)\n\(app.debugDescription)") }
            Thread.sleep(forTimeInterval: 2)
        }
        // 片道。現在地から距離で
        app.segmentedControls.buttons["片道"].tap(); snap("e01-oneway")
        tap("3つの案を作る"); waitForPlans("e02-oneway-5km")
        if cards().count > 2 { cards().element(boundBy: 2).tap(); snap("e03-third-card", wait: 3) }
        tap("別の案"); waitForPlans("e04-another")
        tap("手で直す"); snap("e05-edit"); tap("案に戻る"); Thread.sleep(forTimeInterval: 1)
        tap("このルートにする"); Thread.sleep(forTimeInterval: 1); app.alerts.buttons["保存"].tap(); snap("e06-selected", wait: 5)
        tap("スタート"); _ = app.buttons["一時停止"].waitForExistence(timeout: 15); snap("e07-recording", wait: 10)
        tap("終了"); Thread.sleep(forTimeInterval: 1); tap("終了して保存"); Thread.sleep(forTimeInterval: 5)
        // 片道と周回を行き来する。地図の地点から時間で
        tab("走る"); tap("新しいルートを作る"); Thread.sleep(forTimeInterval: 4)
        app.segmentedControls.buttons["片道"].tap()
        pick("現在地", "地図で選ぶ"); tapMap(0.4, 0.3); pick("決め方", "時間"); snap("e08-pin-time")
        tap("3つの案を作る"); waitForPlans("e09-pin-30min")
        tap("条件"); app.segmentedControls.buttons["周回"].tap(); snap("e10-loop")
        tap("3つの案を作る"); waitForPlans("e11-loop-30min")
        app.terminate(); app.launchArguments += ["-noAI", "YES"]; app.launch(); Thread.sleep(forTimeInterval: 4)
        tab("走る"); tap("新しいルートを作る"); app.segmentedControls.buttons["片道"].tap(); snap("e12-no-ai", wait: 6)
    }
}
