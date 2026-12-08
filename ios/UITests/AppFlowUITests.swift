import XCTest

/// 走一遍主要流程并截图。截图在 GitHub Actions 里作为构建产物上传。
final class AppFlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) {
        app = XCUIApplication()
        // -uiTesting：用内存库，不碰真实数据。
        app.launchArguments = ["-uiTesting"] + extra + ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func snap(_ name: String) {
        // 等动画结束。
        Thread.sleep(forTimeInterval: 0.8)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: url.appendingPathComponent(name + ".png"))
        }
    }

    /// 首次启动：从欢迎页一路点到底，进入主界面。
    func testOnboardingReachesMainTabs() {
        launch()
        let next = element("onboarding.next")
        XCTAssertTrue(next.waitForExistence(timeout: 30), "没有出现建档页")
        snap("01-welcome")

        let names = [1: "02-goal", 2: "03-consent", 3: "04-body", 4: "05-allergens", 7: "06-taste", 10: "07-kitchen", 11: "08-summary"]
        let tabBar = app.tabBars.firstMatch
        var taps = 0
        while !tabBar.exists, taps < 20 {
            next.tap()
            taps += 1
            if let name = names[taps] { snap(name) }
            if taps >= 12 { _ = tabBar.waitForExistence(timeout: 3) }
        }
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "建档结束后没有进入主界面")
        XCTAssertEqual(taps, 12, "建档应当是 12 步")
        snap("09-today-empty")
    }

    /// 真实的本机存储（SwiftData）：建档和记录在重新启动后仍然在。
    func testDataPersistsAcrossLaunches() {
        let locale = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app = XCUIApplication()
        app.launchArguments = ["-resetData"] + locale
        app.launch()
        let skip = element("onboarding.skip")
        XCTAssertTrue(skip.waitForExistence(timeout: 30), "清空数据后应当回到建档页")
        skip.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        app.tabBars.buttons["记录"].tap()
        let cup = element("water.quick.250")
        XCTAssertTrue(cup.waitForExistence(timeout: 10))
        cup.tap()
        let logged = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "250 / 1500")).firstMatch
        XCTAssertTrue(logged.waitForExistence(timeout: 10), "饮水没有记上")
        app.terminate()

        app.launchArguments = locale
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 30), "重新启动后画像没有保留")
        app.tabBars.buttons["记录"].tap()
        XCTAssertTrue(logged.waitForExistence(timeout: 10), "重新启动后饮水记录没有保留")
        snap("50-after-relaunch")
    }

    /// 主流程：今天吃什么 → 食谱 → 做菜模式 → 记录 → 轨迹 → 我。
    func testDecideCookLogAndTabs() {
        launch(["-demoData"])
        let decide = element("today.decide")
        XCTAssertTrue(decide.waitForExistence(timeout: 30), "没有出现“今天”页")
        snap("10-today")

        decide.tap()
        let generate = element("decide.generate")
        XCTAssertTrue(generate.waitForExistence(timeout: 10))
        generate.tap()
        XCTAssertTrue(element("decide.candidate.0").waitForExistence(timeout: 10), "没有给出方案")
        XCTAssertTrue(element("decide.candidate.2").waitForExistence(timeout: 10), "方案不足三个")
        XCTAssertTrue(element("decide.reroll").waitForExistence(timeout: 10))
        snap("11-decide")

        element("decide.candidate.0").tap()
        let cook = element("recipe.cook")
        XCTAssertTrue(cook.waitForExistence(timeout: 10))
        snap("12-recipe")

        cook.tap()
        let cookNext = element("cook.next")
        XCTAssertTrue(cookNext.waitForExistence(timeout: 10))
        snap("13-cook")
        let done = element("cook.done")
        var steps = 0
        while !done.exists, steps < 12 {
            cookNext.tap()
            steps += 1
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(done.waitForExistence(timeout: 5), "做菜模式没有走到结束页")
        snap("14-cook-finished")
        done.tap()

        // 回到食谱页，再退出“今天吃什么”。
        XCTAssertTrue(cook.waitForExistence(timeout: 10))
        let back = app.navigationBars.buttons["这顿吃什么"]
        if back.waitForExistence(timeout: 5) {
            back.tap()
        } else {
            app.navigationBars.buttons.firstMatch.tap()
        }
        let close = app.buttons["关闭"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()

        // 记录：搜索添加一样食物并保存。
        app.tabBars.buttons["记录"].tap()
        let manual = element("log.manual")
        XCTAssertTrue(manual.waitForExistence(timeout: 10))
        snap("20-log")
        manual.tap()
        let addFood = element("meal.addFood")
        XCTAssertTrue(addFood.waitForExistence(timeout: 10))
        addFood.tap()
        let rice = element("food.rice")
        XCTAssertTrue(rice.waitForExistence(timeout: 10))
        snap("21-food-search")
        rice.tap()
        let save = element("meal.save")
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        snap("22-meal-editor")
        save.tap()

        // 轨迹
        app.tabBars.buttons["轨迹"].tap()
        XCTAssertTrue(app.navigationBars["轨迹"].waitForExistence(timeout: 10))
        snap("30-track-day")
        app.swipeUp()
        snap("31-track-day-timeline")
        app.swipeDown()
        app.segmentedControls.buttons["周"].tap()
        snap("32-track-week")
        app.swipeUp()
        snap("33-track-week-more")

        // 我
        app.tabBars.buttons["我"].tap()
        XCTAssertTrue(app.navigationBars["我"].waitForExistence(timeout: 10))
        snap("40-account")
    }
}
