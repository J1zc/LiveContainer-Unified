import CoreGraphics
import XCTest

/// Drives the production LiveContainer UI through XCUITest.
///
/// No app source is linked into this target and no service is replaced: the
/// tests launch the application built from this same project and interact with
/// its real views. A startup alert is acknowledged explicitly and recorded,
/// never accepted as a rendered Home screen.
final class LiveContainerUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Scenarios

    func testHomeDefault() {
        launch()
        settleToHome(scenario: "home-default")
        attachScreenshot(named: "home-default")
    }

    func testHomeDark() {
        // UIKit reads AppleInterfaceStyle from the argument domain, so this is
        // the production dark appearance without touching simulator state.
        launch(arguments: ["-AppleInterfaceStyle", "Dark"])
        settleToHome(scenario: "home-dark")
        attachScreenshot(named: "home-dark")
    }

    func testHomeAccessibilityXXL() {
        // UIKit's preferred content size category override.
        launch(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"])
        settleToHome(scenario: "home-ax-xxl")
        attachScreenshot(named: "home-ax-xxl")
    }

    func testHomeHebrewRTL() {
        // The product reads V3AppLanguage from the argument domain, the same
        // preference the in-app picker writes.
        launch(language: "he")
        settleToHome(scenario: "home-he-rtl")
        attachScreenshot(named: "home-he-rtl")
    }

    func testSetupAssistant() {
        launch()
        settleToHome(scenario: "setup")
        openSettings()
        let setup = findButton("Setup Assistant", scrolling: true)
        XCTAssertTrue(setup.exists, "Setup Assistant entry is missing from Settings")
        setup.tap()
        XCTAssertTrue(app.navigationBars["Setup Assistant"].waitForExistence(timeout: 60),
                      "Setup Assistant did not open")
        XCTAssertTrue(app.staticTexts["Pairing"].waitForExistence(timeout: 60),
                      "Setup Assistant content did not render")
        attachScreenshot(named: "setup")
    }

    func testRefreshManager() {
        launch()
        settleToHome(scenario: "refresh-manager")
        let manager = findButton("Open Refresh Manager", scrolling: true)
        XCTAssertTrue(manager.exists, "Open Refresh Manager entry is missing from Home")
        manager.tap()
        let navigation = app.navigationBars.matching(
            NSPredicate(format: "identifier IN %@", ["Refresh", "SideStore refresh"])).firstMatch
        XCTAssertTrue(navigation.waitForExistence(timeout: 60), "Refresh Manager did not open")
        let status = app.staticTexts["Status"]
        let schedule = app.switches["Scheduled refresh"]
        let manual = app.buttons["Refresh SideStore now"]
        XCTAssertTrue(status.waitForExistence(timeout: 10)
                      || schedule.waitForExistence(timeout: 10)
                      || manual.waitForExistence(timeout: 30),
                      "Refresh Manager content did not render")
        attachScreenshot(named: "refresh-manager")
    }

    // MARK: - Launch and startup alert

    private func launch(language: String = "en", arguments: [String] = []) {
        // The notification prompt is one-time onboarding, not a scenario under
        // test. Suppressing it through the argument domain keeps every launch
        // deterministic without persisting a product setting.
        app.launchArguments = ["-V3NotificationsPromptShown", "YES",
                               "-V3AppLanguage", language] + arguments
        app.launch()
    }

    /// Waits until Home is the stable foreground UI. A startup alert is
    /// acknowledged (OK) and recorded, never treated as Home.
    @discardableResult
    private func settleToHome(scenario: String, timeout: TimeInterval = 120) -> String? {
        var startupAlert: String?
        var homeStableSince: Date?
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.alerts.firstMatch.exists {
                homeStableSince = nil
                if let text = handleAppAlert() { startupAlert = text }
                continue
            }
            if springboard.alerts.firstMatch.exists {
                homeStableSince = nil
                handleSystemAlert(springboard.alerts.firstMatch)
                continue
            }
            if app.navigationBars["Home"].exists {
                if let since = homeStableSince, Date().timeIntervalSince(since) >= 10 {
                    return startupAlert
                }
                if homeStableSince == nil { homeStableSince = Date() }
            } else {
                homeStableSince = nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        attachScreenshot(named: "\(scenario)-timeout", allowingAlert: true)
        XCTFail("Home did not stay rendered within \(Int(timeout))s for \(scenario)")
        return startupAlert
    }

    /// Returns the alert text when it was a startup/issue alert.
    private func handleAppAlert() -> String? {
        let alert = app.alerts.firstMatch
        guard alert.exists else { return nil }
        let text = alertText(alert)
        print("SSA_UI_TEST app_alert=\(oneLine(text))")

        let buttons = alert.buttons.allElementsBoundByIndex
        let labels = buttons.map(\.label)
        let isNotificationsPrompt = labels.contains("Later") || labels.contains("Allow Notifications")
        if isNotificationsPrompt {
            let later = alert.buttons["Later"]
            if later.exists { tap(later) } else if let last = buttons.last { tap(last) }
            return nil
        }

        // Any other alert at startup is production failure evidence. Keep it
        // even when it is not the known SS-LAUNCH alert, and dismiss it
        // explicitly. The message is localized by V3AppLanguage, so the marker
        // check only classifies English presentations; the recorded text below
        // is evidence either way.
        let startupMarkers = ["could not be launched", "SS-LAUNCH", "embedded SideStore"]
        let looksLikeStartup = startupMarkers.contains { text.localizedCaseInsensitiveContains($0) }
        let kind = looksLikeStartup ? "startup-alert" : "app-alert"
        attachScreenshot(named: "\(kind)-observed", allowingAlert: true)
        let record = XCTAttachment(string: text)
        record.name = "\(kind)-acknowledged"
        record.lifetime = .keepAlways
        add(record)

        let ok = alert.buttons["OK"]
        if ok.exists {
            tap(ok)
        } else if let last = buttons.last {
            // The label may be localized; OK is the last (cancel) button.
            tap(last)
        } else {
            XCTFail("Alert has no button to acknowledge it: \(oneLine(text))")
        }
        return looksLikeStartup ? text : nil
    }

    private func handleSystemAlert(_ alert: XCUIElement) {
        let text = alertText(alert)
        print("SSA_UI_TEST system_alert=\(oneLine(text))")
        let record = XCTAttachment(string: text)
        record.name = "system-alert"
        record.lifetime = .keepAlways
        add(record)
        for label in ["Allow", "OK", "Continue", "Don't Allow", "Don’t Allow"] {
            let button = alert.buttons[label]
            if button.exists {
                tap(button)
                return
            }
        }
        if let last = alert.buttons.allElementsBoundByIndex.last { tap(last) }
    }

    /// Taps by coordinate when large accessibility sizes push a control out of
    /// the hittable area but keep it on screen.
    private func tap(_ element: XCUIElement) {
        if element.isHittable {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func alertText(_ alert: XCUIElement) -> String {
        var lines: [String] = []
        if !alert.label.isEmpty { lines.append(alert.label) }
        for text in alert.staticTexts.allElementsBoundByIndex where !text.label.isEmpty {
            lines.append(text.label)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Navigation and evidence

    private func openSettings() {
        let settings = app.tabBars.buttons["Settings"]
        if settings.waitForExistence(timeout: 10) {
            settings.tap()
            return
        }
        let fallback = app.buttons["Settings"]
        XCTAssertTrue(fallback.waitForExistence(timeout: 20), "Settings tab did not appear")
        fallback.tap()
    }

    private func findButton(_ label: String, scrolling: Bool) -> XCUIElement {
        let button = app.buttons[label].firstMatch
        if button.waitForExistence(timeout: 10), button.isHittable { return button }
        guard scrolling else { return button }
        for _ in 0..<8 {
            app.swipeUp()
            if button.exists, button.isHittable { return button }
        }
        return button
    }

    private func attachScreenshot(named name: String, allowingAlert: Bool = false) {
        if !allowingAlert {
            XCTAssertEqual(app.alerts.count, 0,
                           "Refusing to capture \(name) while an alert covers the UI")
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("SSA_UI_TEST screenshot=\(name)")
    }

    private func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " | ")
    }
}
