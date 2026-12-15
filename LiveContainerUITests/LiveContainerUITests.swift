import CoreGraphics
import XCTest

/// Drives the production LiveContainer UI through XCUITest.
///
/// The suite asserts on production accessibility identifiers, never on English
/// or Hebrew labels, so every scenario is localization-safe. Setup Assistant
/// and Refresh Manager are reached through the real `livecontainer://` routes:
/// the test announces `SSA_UI_TEST ready_for_deep_link` and the host workflow
/// answers with `xcrun simctl openurl`. The workflow then asserts the
/// production `[V3_SETUP] OPEN source=deep-link` log line. No app source is
/// linked into this target and no view is instantiated directly.
///
/// A startup alert is acknowledged explicitly and recorded, never accepted as
/// a rendered Home screen. Any alert observed by a scenario marks its evidence
/// `DEGRADED_UI` in the JSON record attached to the test result.
final class LiveContainerUITests: XCTestCase {
    private var app: XCUIApplication!
    private var alertsObserved: [String] = []
    private var tabIdentifiers: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        alertsObserved = []
        tabIdentifiers = []
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Home scenarios

    func testHomeDefault() {
        homeScenario(named: "home-default")
    }

    func testHomeDark() {
        // UIKit reads AppleInterfaceStyle from the argument domain, so this is
        // the production dark appearance without touching simulator state.
        homeScenario(named: "home-dark",
                     arguments: ["-AppleInterfaceStyle", "Dark"])
    }

    func testHomeAccessibilityXXL() {
        // UIKit's preferred content size category override.
        homeScenario(named: "home-ax-xxl",
                     arguments: ["-UIPreferredContentSizeCategoryName",
                                 "UICTContentSizeCategoryAccessibilityXXL"])
    }

    func testHomeHebrewRTL() {
        // The product reads V3AppLanguage from the argument domain, the same
        // preference the in-app picker writes; it drives the app's own RTL
        // layout direction. The system language is not involved.
        homeScenario(named: "home-he-rtl", language: "he")
    }

    // MARK: - Production deep-link scenarios

    func testSetupAssistant() {
        deepLinkScenario(named: "setup", language: "en",
                         screen: "V3_SETUP_SCREEN", assertsTunnelEvidence: true)
    }

    func testSetupHebrewRTL() {
        deepLinkScenario(named: "setup-he-rtl", language: "he",
                         screen: "V3_SETUP_SCREEN", assertsTunnelEvidence: true)
    }

    func testRefreshManager() {
        deepLinkScenario(named: "refresh-manager", language: "en",
                         screen: "V3_REFRESH_SCREEN", assertsTunnelEvidence: false)
    }

    func testRefreshManagerHebrewRTL() {
        deepLinkScenario(named: "refresh-manager-he-rtl", language: "he",
                         screen: "V3_REFRESH_SCREEN", assertsTunnelEvidence: false)
    }

    // MARK: - Scenario drivers

    private func homeScenario(named name: String, language: String = "en",
                              arguments: [String] = []) {
        launch(language: language, arguments: arguments)
        settleToHome(scenario: name)
        assertUnifiedTabs()
        attachScreenshot(named: name)
        attachEvidence(named: name, screen: "V3_HOME_SCREEN")
    }

    /// The unified shell is structural evidence, not a label: four tabs are
    /// expected and their production identifiers are recorded when SwiftUI
    /// propagates them to the tab bar buttons.
    private func assertUnifiedTabs() {
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10), "Unified tab bar did not render")
        XCTAssertEqual(tabs.buttons.count, 4, "Unified shell must expose four tabs")
        tabIdentifiers = tabs.buttons.allElementsBoundByIndex.map(\.identifier)
        print("SSA_UI_TEST tab_identifiers=\(tabIdentifiers.joined(separator: ","))")
    }

    private func deepLinkScenario(named name: String, language: String,
                                  screen identifier: String,
                                  assertsTunnelEvidence: Bool) {
        launch(language: language)
        // The host opens the URL on its own schedule, so Setup can already be
        // presented while Home is still settling. In that case the target
        // screen is the settled state, not Home behind a sheet.
        settleToHome(scenario: name, orScreen: identifier)
        if identifier == "V3_REFRESH_SCREEN" {
            // The production refresh route activates the NavigationLink near
            // the end of Home. Scroll the lazy List to it first so its isActive
            // binding is observed when the URL arrives.
            for _ in 0..<8 { app.swipeUp() }
        }
        // Breadcrumb for the xcodebuild log. The host waits for the launched
        // app process, then opens the production URL with simctl openurl.
        print("SSA_UI_TEST ready_for_deep_link scenario=\(name)")
        guard let screen = waitForScreen(identifier) else {
            attachScreenshot(named: "\(name)-missing", allowingAlert: true)
            XCTFail("\(identifier) did not appear after the production deep link for \(name)")
            attachEvidence(named: name, screen: identifier)
            return
        }
        attachScreenshot(named: name)
        if assertsTunnelEvidence {
            assertTunnelEvidence(scenario: name, screen: screen)
        }
        attachEvidence(named: name, screen: identifier)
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
    /// acknowledged (OK) and recorded, never treated as Home. When `orScreen`
    /// is supplied, that production identifier is also a settled state: the
    /// host may deliver a deep link before Home has been stable for 10 s.
    private func settleToHome(scenario: String, orScreen screen: String? = nil,
                              timeout: TimeInterval = 120) {
        var homeStableSince: Date?
        let home = app.descendants(matching: .any)["V3_HOME_SCREEN"]
        let target = screen.map { app.descendants(matching: .any)[$0] }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.alerts.firstMatch.exists {
                homeStableSince = nil
                handleAppAlert()
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                continue
            }
            if springboard.alerts.firstMatch.exists {
                homeStableSince = nil
                handleSystemAlert(springboard.alerts.firstMatch)
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                continue
            }
            if target?.exists == true { return }
            if home.exists {
                if let since = homeStableSince, Date().timeIntervalSince(since) >= 10 {
                    return
                }
                if homeStableSince == nil { homeStableSince = Date() }
            } else {
                homeStableSince = nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        attachScreenshot(named: "\(scenario)-timeout", allowingAlert: true)
        XCTFail("Home did not stay rendered within \(Int(timeout))s for \(scenario)")
    }

    private func handleAppAlert() {
        let alert = app.alerts.firstMatch
        guard alert.exists else { return }
        let text = alertText(alert)
        print("SSA_UI_TEST app_alert=\(oneLine(text))")

        let buttons = alert.buttons.allElementsBoundByIndex
        let labels = buttons.map(\.label)
        let isNotificationsPrompt = labels.contains("Later") || labels.contains("Allow Notifications")
        if isNotificationsPrompt {
            let later = alert.buttons["Later"]
            if later.exists { tap(later) } else if let last = buttons.last { tap(last) }
            return
        }

        // Any other alert is production failure evidence. Keep it even when it
        // is not the known SS-LAUNCH alert, and dismiss it explicitly. The
        // message is localized by V3AppLanguage, so classification only uses
        // the owned error-ID tokens; the recorded text is evidence either way.
        alertsObserved.append(text)
        let looksLikeStartup = isStartupAlert(text)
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
    }

    private func isStartupAlert(_ text: String) -> Bool {
        ["could not be launched", "SS-LAUNCH", "embedded SideStore"].contains {
            text.localizedCaseInsensitiveContains($0)
        }
    }

    private func handleSystemAlert(_ alert: XCUIElement) {
        let text = alertText(alert)
        print("SSA_UI_TEST system_alert=\(oneLine(text))")
        let record = XCTAttachment(string: text)
        record.name = "system-alert"
        record.lifetime = .keepAlways
        add(record)
        for label in ["Allow", "Open", "OK", "Continue", "Don't Allow", "Don’t Allow"] {
            let button = alert.buttons[label]
            if button.exists {
                tap(button)
                return
            }
        }
        if let last = alert.buttons.allElementsBoundByIndex.last { tap(last) }
    }

    /// Dismisses every app or system alert that is presented and returns true
    /// once none is left. The embedded SideStore launch failure is reported
    /// asynchronously, so a screen that exists is not yet a settled capture
    /// target: callers retry after this instead of assuming no alert can
    /// appear. A dismissed alert is recorded as degraded evidence by
    /// `handleAppAlert`, never hidden.
    @discardableResult
    private func clearAlerts(timeout: TimeInterval = 30) -> Bool {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.alerts.firstMatch.exists {
                handleAppAlert()
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                continue
            }
            if springboard.alerts.firstMatch.exists {
                handleSystemAlert(springboard.alerts.firstMatch)
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                continue
            }
            return true
        }
        return false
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

    // MARK: - Deep-link evidence

    /// Waits for a production screen identifier to stay rendered and
    /// alert-free for a stability window. The identifier alone is not a
    /// settled state: opening Setup asks the embedded SideStore service to
    /// start, and its launch failure is reported as an alert up to a couple of
    /// seconds later. Returning on first existence let that alert cover the
    /// screenshot, so any alert resets the window and is acknowledged.
    private func waitForScreen(_ identifier: String,
                               timeout: TimeInterval = 180,
                               stability: TimeInterval = 3) -> XCUIElement? {
        let element = app.descendants(matching: .any)[identifier]
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(timeout)
        var stableSince: Date?
        while Date() < deadline {
            if app.alerts.firstMatch.exists {
                stableSince = nil
                handleAppAlert()
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                continue
            }
            // The host opens the URL while this loop is running, so
            // LaunchServices can ask "Open in ...?" here, after the Home settle
            // loop has already finished. Leaving that confirmation unanswered
            // drops the deep link, so it is handled for the whole wait too.
            if springboard.alerts.firstMatch.exists {
                stableSince = nil
                handleSystemAlert(springboard.alerts.firstMatch)
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                continue
            }
            if element.exists {
                if let since = stableSince, Date().timeIntervalSince(since) >= stability {
                    return element
                }
                if stableSince == nil { stableSince = Date() }
            } else {
                stableSince = nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return nil
    }

    /// Asserts the rendered VPN tunnel evidence row. The production row's
    /// identifier carries its evidence state, so the assertion never reads a
    /// localized label. The same state is also logged by Setup as
    /// `[V3_SETUP] STATUS step=tunnel evidence=...` and checked by the host.
    private func assertTunnelEvidence(scenario: String, screen: XCUIElement) {
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "V3_SETUP_TUNNEL_EVIDENCE_")).firstMatch
        // The Network section can start below the fold, so scroll within the
        // Setup list until the row is created by the lazy List. The service can
        // also fail while this runs, so an alert is acknowledged instead of
        // being allowed to swallow the scroll.
        let deadline = Date().addingTimeInterval(60)
        var attempts = 0
        while !row.exists && Date() < deadline && attempts < 12 {
            if app.alerts.firstMatch.exists {
                handleAppAlert()
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                continue
            }
            screen.swipeUp()
            attempts += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        guard row.exists else {
            XCTFail("Setup Assistant did not render the VPN tunnel evidence row for \(scenario)")
            return
        }
        let state = row.identifier.replacingOccurrences(of: "V3_SETUP_TUNNEL_EVIDENCE_", with: "")
        let known = ["actionRequired", "detected", "checking", "failed"]
        XCTAssertTrue(known.contains(state),
                      "Unexpected VPN tunnel evidence state '\(state)' for \(scenario)")
        print("SSA_UI_TEST vpn_tunnel_state=\(state) label=\(oneLine(row.label))")
    }

    // MARK: - Attachments

    private func attachScreenshot(named name: String, allowingAlert: Bool = false) {
        guard !allowingAlert else {
            addScreenshot(named: name)
            return
        }
        // An alert that appears now is production evidence, not something to
        // hide: clearAlerts acknowledges it through its own button and records
        // it as degraded evidence. The capture is accepted only when the
        // hierarchy is alert-free before and after it, so a screenshot can
        // never silently contain an alert covering the UI. A persistent alert
        // still fails the test.
        for _ in 0..<3 {
            XCTAssertTrue(clearAlerts(), "An alert covering \(name) could not be dismissed")
            XCTAssertEqual(app.alerts.count, 0,
                           "Refusing to capture \(name) while an alert covers the UI")
            let attachment = XCTAttachment(screenshot: app.screenshot())
            // The alert can also arrive while the screenshot is being taken;
            // in that case the image is discarded instead of exported.
            guard app.alerts.count == 0 else { continue }
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            print("SSA_UI_TEST screenshot=\(name)")
            return
        }
        XCTFail("Could not capture \(name) without an alert covering the UI")
    }

    private func addScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("SSA_UI_TEST screenshot=\(name)")
    }

    /// Machine-readable per-scenario evidence. The workflow exports this
    /// attachment and labels the scenario DEGRADED_UI when an alert was
    /// dismissed, so a degraded-service UI is never reported as a successful
    /// embedded SideStore startup.
    private func attachEvidence(named name: String, screen: String) {
        let startupAlerts = alertsObserved.filter { isStartupAlert($0) }
        let payload: [String: Any] = [
            "scenario": name,
            "screen": screen,
            "alerts": alertsObserved,
            "startup_alert_detected": !startupAlerts.isEmpty,
            "tab_identifiers": tabIdentifiers,
            "verdict": alertsObserved.isEmpty ? "UI_OK" : "DEGRADED_UI",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload,
                                                    options: [.sortedKeys]) else {
            XCTFail("Could not encode the evidence record for \(name)")
            return
        }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "ssa-evidence.\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " | ")
    }
}
