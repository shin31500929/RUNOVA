import XCTest

final class Shots: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.shin31500929.runova.watchkitapp")
    let system = XCUIApplication(bundleIdentifier: "com.apple.Carousel")
    let env = ProcessInfo.processInfo.environment
    /// ヘルスケアの許可の画面を出しているアプリのうち、いま動いているもの
    var health: [XCUIApplication] { (env["HEALTH"] ?? "").split(separator: ",").map { XCUIApplication(bundleIdentifier: String($0)) }.filter { $0.state == .runningForeground || $0.state == .runningBackground } }
    override func setUp() { continueAfterFailure = true }

    func snap(_ name: String, wait: Double = 1.2) {
        Thread.sleep(forTimeInterval: wait)
        try! XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: env["SHOTS"]! + "/\(name).png"))
    }
    @discardableResult func tap(_ label: String, timeout: Double = 8) -> Bool {
        let button = app.buttons[label].firstMatch
        guard button.waitForExistence(timeout: timeout) else {
            print("MISSING \(label)\n\(app.debugDescription)")
            snap("zz-missing-\(label)", wait: 0)
            return false
        }
        button.tap()
        return true
    }
    func allow() {
        Thread.sleep(forTimeInterval: 6)
        for round in 0..<25 {
            snap("zz-permission-\(round)", wait: 1.5)
            let sheet = system.descendants(matching: .any)
            guard system.alerts.firstMatch.exists || sheet.matching(NSPredicate(format: "identifier BEGINSWITH 'UIA.Health'")).firstMatch.exists else { print("ALLOW done"); return }
            print("SHEET\n\(system.debugDescription)")
            let all = system.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'UIA.Health'")).firstMatch
            if all.exists, let value = all.value, "\(value)" == "0" { print("ALLOW switch"); all.tap(); continue }
            let button = system.descendants(matching: .any).matching(NSPredicate(format: "(elementType == 9 OR elementType == 75) AND label IN %@", ["確認", "次へ", "許可", "完了", "アプリの使用中は許可"])).firstMatch
            if button.exists, button.isEnabled { print("ALLOW tap \(button.label)"); button.tap() } else { system.swipeUp() }
        }
        print("ALLOW gave up")
    }
    func test() {
        app.launch()
        allow()
        snap("w01-setup")
        app.swipeUp(velocity: .slow); snap("w02-setup-goal"); app.swipeDown(); app.swipeDown()
        tap("スタート")
        snap("w03-countdown", wait: 0.5)
        snap("zz-after-start", wait: 7); print("STARTED\n\(app.debugDescription)")
        snap("w04-recording", wait: 100)
        app.swipeUp()
        snap("w05-controls")
        tap("終了"); snap("w06-finish-confirm")
        if app.buttons["終了して保存"].exists {
            // 保存せずに落とし、復旧の画面を出す
            app.terminate()
            app.launch()
            snap("w07-relaunch", wait: 4)
        }
    }
}
