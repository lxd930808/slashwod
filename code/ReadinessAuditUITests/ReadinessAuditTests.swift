import XCTest
import UIKit

/// 只启动 Debug 模拟器虚构场景；不访问真实健康库或 AI。
@MainActor final class ReadinessAuditTests: XCTestCase {
    private let scenarios = ["readiness-main", "readiness-short-sleep", "today-readiness-high", "today-readiness-low",
        "readiness-partial", "readiness-load-only", "readiness-baseline",
        "readiness-adverse", "readiness-extreme", "readiness-trend", "readiness-consent"]

    private func launch(_ scenario: String, dark: Bool = false, large: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.appearance = dark ? .dark : .light
        let app = XCUIApplication()
        app.launchEnvironment["SLASHWOD_VISUAL_AUDIT"] = scenario
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "-UIPreferredContentSizeCategoryName", large
                ? UIContentSizeCategory.accessibilityExtraLarge.rawValue : UIContentSizeCategory.large.rawValue]
        app.launch()
        XCTAssertTrue(app.scrollViews.firstMatch.waitForExistence(timeout: 15))
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testVisualMatrix() throws {
        for scenario in scenarios {
            for dark in [false, true] {
                for large in [false, true] {
                    let app = launch(scenario, dark: dark, large: large)
                    let name = "\(scenario)-\(dark ? "dark" : "light")-\(large ? "accessibility3" : "default")"
                    if scenario == "readiness-consent" {
                        let consent = app.switches.firstMatch
                        XCTAssertTrue(consent.waitForExistence(timeout: 5))
                        XCTAssertEqual(consent.value as? String, "0", "恢复数据同意项必须默认关闭")
                    }
                    if scenario.hasPrefix("readiness-") && scenario != "readiness-trend" && scenario != "readiness-consent" {
                        XCTAssertFalse(app.buttons["查看趋势详情"].exists)
                        let signals = ["hrv", "restingHeartRate", "sleep", "load"]
                        for signal in signals {
                            let track = app.descendants(matching: .any)
                                .matching(identifier: "readiness-signal-\(signal)").firstMatch
                            XCTAssertTrue(track.exists, "准备页必须包含 \(signal) 轨道")
                            XCTAssertTrue((track.value as? String)?.contains("近 7 天读数") == true)
                            XCTAssertTrue((track.value as? String)?.contains("，基线 ") == true,
                                "界面精简不得删去朗读中的基线")
                            if scenario == "readiness-load-only" && signal != "load" {
                                XCTAssertTrue((track.value as? String)?.contains("偏离暂无数据") == true)
                            }
                            if scenario == "readiness-partial" && signal == "hrv" {
                                XCTAssertTrue((track.value as? String)?.contains("偏离暂无数据") == true)
                            }
                            if scenario == "readiness-adverse" && signal == "restingHeartRate" {
                                XCTAssertTrue((track.value as? String)?.contains("高于基线") == true)
                            }
                            if scenario == "readiness-extreme" && signal != "load" {
                                XCTAssertTrue((track.value as? String)?.contains("超出轨道显示范围") == true)
                            }
                        }
                    }
                    capture(app, name + "-top")
                    let scroll = app.scrollViews.firstMatch
                    // 滚动留存页中／页尾；大字号需要更多视口，不把首屏当作整页。
                    var previous = app.screenshot().pngRepresentation
                    for page in 1...(large ? 12 : 6) {
                        // 从右侧留白滚动，避免图表的拖动选点手势拦截滚动。
                        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.8))
                            .press(forDuration: 0.05, thenDragTo:
                                scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.2)))
                        capture(app, name + "-scroll-\(page)")
                        let current = app.screenshot().pngRepresentation
                        if current == previous { break }
                        previous = current
                    }
                    app.terminate()
                }
            }
        }
    }

    func testShortSleepNoticeAndTrack() {
        for dark in [false, true] {
            let app = launch("readiness-short-sleep", dark: dark, large: true)
            let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
                "昨晚记录不足 6 小时，可按身体感受调整强度。这条提示不改变上方结论。")).firstMatch
            XCTAssertTrue(notice.waitForExistence(timeout: 5))
            let sleepTrack = app.descendants(matching: .any).matching(identifier: "readiness-signal-sleep").firstMatch
            let value = sleepTrack.value as? String
            XCTAssertTrue(value?.contains("昨晚 5.7 小时") == true)
            XCTAssertTrue(value?.contains("近 7 天读数") == true)
            capture(app, "readiness-short-sleep-\(dark ? "dark" : "light")-accessibility3")
            app.terminate()
        }
    }

    func testTrendAndConsentInteractions() throws {
        let app = launch("readiness-trend")
        let disclosure = app.buttons["逐日读数"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        disclosure.tap()
        let missingDay = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "0（休息）", "HRV 暂无数据")).firstMatch
        for _ in 0..<6 where !missingDay.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(missingDay.exists, "缺恢复读数的休息日须同时说明休息和 HRV 缺失")
        capture(app, "trend-expanded-missing-day")
        app.terminate()

        let consentApp = launch("readiness-consent")
        let toggle = consentApp.switches.firstMatch
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        let save = consentApp.buttons["完成并保存"]
        for _ in 0..<6 where !save.isHittable { consentApp.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(save.isHittable)
        save.tap()
        XCTAssertFalse(consentApp.staticTexts["选择未能保存，请重试。"].exists)
        capture(consentApp, "consent-saved-off")
        consentApp.terminate()

        for scenario in ["today-readiness-high", "today-readiness-low"] {
            let today = launch(scenario)
            let card = today.buttons.matching(NSPredicate(format: "label CONTAINS %@", "训练决策参考")).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5))
            card.tap()
            XCTAssertTrue(today.staticTexts["准备状态"].waitForExistence(timeout: 5))
            capture(today, scenario + "-navigated")
            today.terminate()
        }
    }

    func testAccessibilityVoiceOverTrendAndDailyReadouts() throws {
        guard #available(iOS 27.0, *) else {
            throw XCTSkip("实际 VoiceOver 自动化要求 iOS 27；不得用标签检查替代。")
        }
        let app = launch("readiness-trend")
        app.buttons["逐日读数"].tap()
        let voiceOver = XCUIDevice.shared.voiceOverService
        try voiceOver.enable()
        defer { try? voiceOver.disable(); app.terminate() }
        XCTAssertTrue(voiceOver.isEnabled)
        var speech: [String] = []
        for _ in 0..<65 {
            let spoken = try voiceOver.moveForward().utterance
            speech.append(spoken)
            if speech.contains(where: { $0.contains("HRV 偏离趋势") }) &&
                speech.contains(where: { $0.contains("训练负荷趋势") }) &&
                speech.contains(where: { $0.contains("0（休息）") && $0.contains("HRV 暂无数据") }) &&
                Set(speech.filter { $0.contains("TRIMP") && $0.contains("HRV") }).count == 7 {
                break
            }
        }
        let transcript = speech.joined(separator: "\n")
        let attachment = XCTAttachment(string: transcript)
        attachment.name = "readiness-voiceover-actual-speech"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(transcript.contains("HRV 偏离趋势"))
        XCTAssertTrue(transcript.contains("训练负荷趋势"))
        XCTAssertTrue(speech.contains { $0.contains("0（休息）") && $0.contains("HRV 暂无数据") })
        XCTAssertEqual(Set(speech.filter { $0.contains("TRIMP") && $0.contains("HRV") }).count, 7, "VoiceOver 必须实际遍历全部七天读数")
        capture(app, "trend-voiceover-focused")
    }
}
