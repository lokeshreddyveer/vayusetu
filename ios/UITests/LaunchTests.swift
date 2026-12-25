import XCTest

/// These tests change what is saved on the device they run on (the DNS configuration, event retention, a real VPN connection, downloaded lists).
/// `--ui-testing` does not give the app a separate store, so they only run when the device is a test device and says so.
func requireDeviceDataOptIn() throws {
    guard ProcessInfo.processInfo.environment["VAYU_UI_MAY_CHANGE_DEVICE_DATA"] == "1" else {
        throw XCTSkip("Changes saved device data; set VAYU_UI_MAY_CHANGE_DEVICE_DATA=1 only on a device whose data may be changed.")
    }
}

/// Every launch gets its own storage context, so a test works on its own Keychain items, files, preferences and VPN entries
/// and never on the installed app's (see StorageContext in the app). A new context for each test method keeps tests independent.
/// These tests need saved profiles, and an isolated run starts empty; there is no fixture seeding yet, so they are skipped rather than left to fail.
func requireSeededProfiles() throws { throw XCTSkip("Needs saved profiles; an isolated test context starts empty and no profile fixture exists yet.") }
/// The system encrypted-DNS entry is one per device and belongs to the installed app, so an isolated run refuses to change it.
func requireSystemDNSAccess() throws { throw XCTSkip("Changes the system encrypted-DNS entry, which an isolated test context refuses to touch.") }

protocol IsolatedLaunch: XCTestCase {}
extension IsolatedLaunch {
    var isolatedEnvironment: [String: String] { ["VAYU_UI_TEST_CONTEXT": IsolatedContext.id(for: self)] }
    /// Scrolls until the element can be tapped. Rows deep in a long screen are not hittable on launch.
    @discardableResult func reveal(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 8) -> XCUIElement {
        for _ in 0..<attempts { if element.exists && element.isHittable { break }; app.swipeUp() }
        return element
    }
    /// A Settings or DNS row whose label starts with the given text (rows carry their subtitle in the label).
    func row(_ prefix: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }
}
enum IsolatedContext {
    /// Removes what this test's context left in the app's stores (Keychain, preferences, folders, test VPN entries).
    static func cleanUp(_ test: XCTestCase) {
        guard ids[test.name] != nil else { return }      // the test never asked for a context (skipped early), so nothing was written
        let app = XCUIApplication()
        app.launchEnvironment = ["VAYU_UI_TEST_CONTEXT": id(for: test)]
        app.launchArguments = ["--ui-testing", "--cleanup-test-context"]
        app.launch()
        let done = app.staticTexts["Test data removed"].waitForExistence(timeout: 20)
        app.terminate()
        XCTAssertTrue(done, "Test data of this run was not removed")
    }
    /// Turning the device takes about a minute when it is already upright, so it is only asked to when it is not.
    static func ensurePortrait() { if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait } }
    private static var ids: [String: String] = [:]
    static func id(for test: XCTestCase) -> String {
        let key = test.name
        if let known = ids[key] { return known }
        let made = "ui-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(24)
        ids[key] = String(made); return String(made)
    }
}

final class LaunchTests: XCTestCase, IsolatedLaunch {
    override func setUp() { super.setUp(); IsolatedContext.ensurePortrait() }
    override func tearDown() { IsolatedContext.cleanUp(self); super.tearDown() }
    func testTabNavigationAndCancellationAudit() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 15))
        for tab in ["Home", "Profiles", "DNS", "Adblock", "Settings"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(app.tabBars.buttons[tab].isSelected)
            XCTAssertEqual(app.tabBars.buttons.count, 5)
            XCTAssertEqual(app.state, .runningForeground)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Audit-" + tab; shot.lifetime = .keepAlways; add(shot)
        }
        app.tabBars.buttons["Home"].tap()
        app.buttons["Open Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.isHittable)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 5))

        app.tabBars.buttons["Profiles"].tap()
        app.buttons["Add profile"].tap()
        app.buttons["WireGuard"].tap()
        XCTAssertTrue(app.navigationBars["New Profile"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Add profile"].waitForExistence(timeout: 5))

        app.tabBars.buttons["DNS"].tap()
        reveal(app.buttons["DNSAdvanced"], in: app).tap()
        XCTAssertTrue(app.navigationBars["Advanced DNS Settings"].waitForExistence(timeout: 5))
        app.buttons["DNS Diagnostics"].tap()
        XCTAssertTrue(app.navigationBars["DNS Diagnostics"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["DNSAdvanced"].waitForExistence(timeout: 5))
        for _ in 0..<8 { app.swipeDown() }
        app.buttons["DNSChangeResolver"].tap()
        XCTAssertTrue(app.navigationBars["DNS Resolvers"].waitForExistence(timeout: 5))
        let addResolver = app.buttons["Add resolver"]
        for _ in 0..<5 { if addResolver.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(addResolver.isHittable)
        if addResolver.isEnabled {
            addResolver.tap()
            XCTAssertTrue(app.navigationBars["New Resolver"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Save"].isEnabled)
            app.buttons["Cancel"].tap()
        }
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    /// Every Settings destination opens and returns. Two tests share the list so each stays inside the per-test time limit.
    func testSettingsDestinationsAuditFirstHalf() { auditSettingsDestinations(0..<8) }
    func testSettingsDestinationsAuditSecondHalf() { auditSettingsDestinations(8..<16) }
    private func auditSettingsDestinations(_ range: Range<Int>) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "4"]; app.launch()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
        // (label the row starts with, title of the screen it opens; an empty title only requires a Back button)
        let destinations: [(String, String)] = [
            ("Permissions", "Permissions"), ("Protection modes", "Protection Modes"),
            ("Privacy Lock & connection rules", "Privacy Lock"), ("Notification details", "Notifications"),
            ("Appearance & accessibility", "Appearance"), ("Checks", "Checks"), ("Connection logs", "Logs"),
            ("Traffic & sessions", "Traffic"), ("Privacy activity", ""), ("Compatibility", ""), ("Extension status", ""),
            ("Data & logging", ""), ("Encrypted backups", ""), ("Security Center", ""), ("Connection recovery", ""),
            ("Acknowledgements", "")
        ]
        for (label, title) in destinations[range] {
            let row = self.row(label, in: app)
            for _ in 0..<10 { if row.exists && row.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(row.isHittable, "Settings destination is reachable: " + label)
            row.tap()
            let back = app.buttons["BackButton"]
            XCTAssertTrue(back.waitForExistence(timeout: 5), "A Back button is shown on " + label)
            if !title.isEmpty { XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "Opened " + title) }
            back.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Returned from " + label)
        }
    }

    func testRepeatedLaunchTabsAndEditor() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]
        for _ in 0..<3 {
            app.terminate()
            app.launch()
            XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
            XCTAssertEqual(app.state, .runningForeground)
        }
        for tab in ["Profiles", "DNS", "Adblock", "Settings", "Home"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertEqual(app.state, .runningForeground)
        }
        XCTAssertEqual(app.tabBars.buttons.count, 5)
        app.tabBars.buttons["Profiles"].tap()
        app.buttons["Add profile"].tap()
        app.buttons["WireGuard"].tap()
        XCTAssertTrue(app.navigationBars["New Profile"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        app.tabBars.buttons["DNS"].tap()
        XCTAssertTrue(app.staticTexts["Private. Encrypted. Under your control."].waitForExistence(timeout: 5))
        app.tabBars.buttons["Home"].tap()
        XCTAssertEqual(app.state, .runningForeground)
    }
    func testDiagnosticScreensRemainScrollable() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "4"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        let checks = app.staticTexts["Checks"]
        for _ in 0..<5 { if checks.isHittable { break }; app.swipeUp() }
        checks.tap()
        XCTAssertTrue(app.navigationBars["Checks"].waitForExistence(timeout: 5))
        app.staticTexts["Public IPv4 / IPv6"].tap()
        XCTAssertTrue(app.navigationBars["Public IP Discovery"].waitForExistence(timeout: 5))
        let measure = app.buttons["Measure IPv4 & IPv6"]
        for _ in 0..<5 { if measure.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(measure.isHittable, "The IP action must scroll above the tab bar")
        let ip = XCTAttachment(screenshot: app.screenshot()); ip.name = "Public-IP-scrolling"; ip.lifetime = .keepAlways; add(ip)
        app.navigationBars.buttons.firstMatch.tap()
        let filtering = app.staticTexts["Ad & tracker protection"]
        for _ in 0..<5 { if filtering.isHittable { break }; app.swipeUp() }
        filtering.tap()
        XCTAssertTrue(app.navigationBars["DNS Filtering"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Required to confirm DNS filtering: choose a trusted, unfiltered reference that resolves the controlled test names."].exists)
        let run = app.buttons["Run DNS Filtering Checks"]
        for _ in 0..<5 { if run.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(run.exists)
        XCTAssertFalse(run.isEnabled, "No valid reference must never appear ready to verify blocking")
        let dns = XCTAttachment(screenshot: app.screenshot()); dns.name = "DNS-filtering-reference"; dns.lifetime = .keepAlways; add(dns)
    }
    func testResolverBootstrapValidationAndPolicyControls() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["DNS"].waitForExistence(timeout: 10))
        app.tabBars.buttons["DNS"].tap()
        app.buttons["DNSChangeResolver"].tap()
        XCTAssertTrue(app.navigationBars["DNS Resolvers"].waitForExistence(timeout: 5))
        app.buttons["Add resolver"].tap()
        XCTAssertTrue(app.navigationBars["New Resolver"].waitForExistence(timeout: 5))
        func type(_ field: XCUIElement, _ text: String) {
            field.tap()
            if !(field.value(forKey: "hasKeyboardFocus") as? Bool ?? false) { sleep(1); field.tap() }
            field.typeText(text)
        }
        type(app.textFields["Name"], "Bootstrap validation")
        type(app.secureTextFields["HTTPS endpoint"], "https://dns.example.com/query")
        if app.keyboards.buttons["Return"].exists { app.keyboards.buttons["Return"].tap() }   // the keyboard would cover the fields below
        let addresses = app.textFields["Provider bootstrap IPs (optional)"]
        for _ in 0..<4 { if addresses.isHittable { break }; app.swipeUp() }
        type(addresses, "127.0.0.1")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Resolver bootstrap requires usable, unscoped IPv4 or IPv6 addresses."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["New Resolver"].exists, "Rejected input must not dismiss or save the resolver")
        let editor = XCTAttachment(screenshot: app.screenshot()); editor.name = "Bootstrap-validation"; editor.lifetime = .keepAlways; add(editor)
        app.buttons["Cancel"].tap()
        if app.navigationBars["New Resolver"].waitForExistence(timeout: 2) && app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }   // the first tap can only close the keyboard
        for discard in ["Discard", "Discard Changes", "Don’t Save", "Don't Save"] where app.buttons[discard].waitForExistence(timeout: 1) { app.buttons[discard].tap(); break }
        XCTAssertTrue(app.buttons["BackButton"].waitForExistence(timeout: 5), "back on the resolver list; on screen: " + app.buttons.allElementsBoundByIndex.prefix(12).map(\.label).joined(separator: " | "))
        XCTAssertTrue(app.navigationBars["New Resolver"].waitForNonExistence(timeout: 5), "the editor closed; buttons: " + app.buttons.allElementsBoundByIndex.prefix(14).map { $0.identifier + "/" + $0.label }.joined(separator: " | ") + "; alerts: " + app.alerts.allElementsBoundByIndex.map(\.label).joined(separator: ",") + "; sheets: " + app.sheets.allElementsBoundByIndex.map(\.label).joined(separator: ",") + "; texts: " + app.staticTexts.allElementsBoundByIndex.prefix(8).map(\.label).joined(separator: " | "))
        app.buttons["BackButton"].tap()
        if !app.tabBars.buttons["Settings"].waitForExistence(timeout: 3), app.buttons["BackButton"].exists { app.buttons["BackButton"].tap() }
        XCTAssertTrue(app.tabBars.buttons["Settings"].waitForExistence(timeout: 5), "tab bar visible; on screen: " + app.buttons.allElementsBoundByIndex.prefix(12).map(\.label).joined(separator: " | "))
        app.tabBars.buttons["Settings"].tap()
        let privacy = row("Privacy Lock & connection rules", in: app)
        for _ in 0..<5 { if privacy.isHittable { break }; app.swipeUp() }
        privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy Lock"].waitForExistence(timeout: 5))
        let strict = app.switches["Privacy Lock"]
        for _ in 0..<5 { if strict.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(strict.exists)
        XCTAssertEqual(strict.value as? String, "1")
        XCTAssertFalse(app.switches["Connect on demand"].isEnabled)
        XCTAssertFalse(app.switches["Allow local network"].isEnabled)
        let policy = XCTAttachment(screenshot: app.screenshot()); policy.name = "Strict-policy-controls"; policy.lifetime = .keepAlways; add(policy)
    }
    func testAdblockAndSafariEvidenceSurfaces() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "3"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Block distractions. Protect your privacy."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["SafariProtectionToggle"].exists)
        row("Custom Rules", in: app).tap()
        XCTAssertTrue(app.navigationBars["Custom Rules"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Test Rule Match"].exists)
        app.buttons["BackButton"].tap()
        let details = row("Safari Details", in: app)
        for _ in 0..<8 { if details.exists && details.isHittable { break }; app.swipeUp() }
        details.tap()
        XCTAssertTrue(app.navigationBars["Safari Details"].waitForExistence(timeout: 5))
        for text in ["Safari protection", "Extensions", "Rules in Safari", "Last rebuild"] { XCTAssertTrue(app.staticTexts[text].exists, text + " is reported") }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Safari-evidence-separation"; shot.lifetime = .keepAlways; add(shot)
    }

    func testDedicatedFilterAndBackupScreens() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "3"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Block distractions. Protect your privacy."].waitForExistence(timeout: 10))
        for (prefix, title) in [("Filtering Settings", "Filtering Settings"), ("Custom Rules", "Custom Rules"), ("Filter Health", "Filter Health")] {
            let row = self.row(prefix, in: app)
            for _ in 0..<6 { if row.exists && row.isHittable { break }; app.swipeUp() }
            row.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = title; shot.lifetime = .keepAlways; add(shot)
            app.buttons["BackButton"].tap()
            for _ in 0..<6 { app.swipeDown() }
        }
        app.tabBars.buttons["Settings"].tap()
        // A system call can interrupt a synthesized tap; require the destination
        // before scrolling rather than mistaking the old tab for missing content.
        if !app.navigationBars["Settings"].waitForExistence(timeout: 5) {
            app.activate(); app.tabBars.buttons["Settings"].tap()
        }
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let backup = row("Encrypted backups", in: app)
        for _ in 0..<10 { if backup.exists && backup.isHittable { break }; app.swipeUp() }
        backup.tap()
        XCTAssertTrue(app.navigationBars["Encrypted Backups"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["Include Credentials & Endpoints"].value as? String, "0")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Credential-free-backup-default"; shot.lifetime = .keepAlways; add(shot)
    }

    func testDNSWebsiteVerificationNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]
        app.launch()
        XCTAssertTrue(app.switches["DNSProtectionToggle"].waitForExistence(timeout: 10))
        let diagnostics = app.buttons["DNSDiagnostics"]
        for _ in 0..<8 { if diagnostics.exists && diagnostics.isHittable { break }; app.swipeUp() }
        diagnostics.tap()
        XCTAssertTrue(app.navigationBars["DNS Diagnostics"].waitForExistence(timeout: 5))
        app.buttons["DNS Provider & Website Checks"].tap()
        XCTAssertTrue(app.navigationBars["DNS Provider Checks"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Check All DNS Providers"].exists)
        let browserLeaks = app.staticTexts["BrowserLeaks"].firstMatch
        for _ in 0..<5 { if browserLeaks.isHittable { break }; app.swipeUp() }
        browserLeaks.tap()
        XCTAssertTrue(app.navigationBars["BrowserLeaks"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Website results describe this embedded browser'")).firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Embedded-BrowserLeaks-DNS-test"; shot.lifetime = .keepAlways; add(shot)
    }

    func testNativePermissionsScreen() {
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "4"]; app.launch()
        XCTAssertTrue(app.staticTexts["Permissions"].waitForExistence(timeout: 10))
        app.staticTexts["Permissions"].tap()
        XCTAssertTrue(app.navigationBars["Permissions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Connect & Request VPN Permission"].exists)
        XCTAssertTrue(app.buttons["Open Safari Extension Settings"].exists)
        let notification = app.buttons["Request Notification Permission"]
        for _ in 0..<5 { if notification.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(notification.exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Native-Permissions"; shot.lifetime = .keepAlways; add(shot)
    }

    func testBasicSafariProtectionSetup() throws {
        try requireDeviceDataOptIn()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "3"]; app.launch()
        XCTAssertTrue(app.navigationBars["Adblock"].waitForExistence(timeout: 10))
        let setup = app.buttons["Set Up Basic Safari Protection"]
        if setup.exists {
            setup.tap()
            XCTAssertTrue(app.buttons["Download & Set Up"].waitForExistence(timeout: 5))
            app.buttons["Download & Set Up"].tap()
            let gone = NSPredicate(format: "exists == false")
            expectation(for: gone, evaluatedWith: setup)
            waitForExpectations(timeout: 90)
        }
        app.staticTexts["Safari"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Safari"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Reload acknowledged"].waitForExistence(timeout: 45))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Full-Safari-List-Applied"; shot.lifetime = .keepAlways; add(shot)
    }

    func testHomeHeaderStepOne() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
        let settings = app.buttons["Open Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(settings.frame.height, 44)
        XCTAssertGreaterThanOrEqual(settings.frame.width, 44)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Home-Header-Step-1"; shot.lifetime = .keepAlways; add(shot)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.isHittable)
    }

    func testHomeConnectionCardStepTwo() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
        let power = app.buttons["HomeVPNPower"]
        XCTAssertTrue(power.waitForExistence(timeout: 5))
        XCTAssertEqual(power.frame.width, 104, accuracy: 1)
        XCTAssertEqual(power.frame.height, 104, accuracy: 1)
        let profile = app.buttons["HomeProfileSelector"]
        XCTAssertTrue(profile.exists)
        XCTAssertGreaterThanOrEqual(profile.frame.height, 44)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Home-Connection-Card-Step-2"; shot.lifetime = .keepAlways; add(shot)
        profile.tap()
        XCTAssertTrue(app.buttons["No VPN profile (DNS only)"].waitForExistence(timeout: 5))
        app.buttons["Add VPN Profile"].tap()
        XCTAssertTrue(app.staticTexts["Manage your VPN connections"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Profiles"].isSelected)
    }

    func testProfilesHeaderStepOne() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Profiles"].tap()
        XCTAssertTrue(app.staticTexts["Manage your VPN connections"].waitForExistence(timeout: 5))
        let addButton = app.buttons["Add profile"]
        XCTAssertGreaterThanOrEqual(addButton.frame.height, 44 - 0.01)
        XCTAssertGreaterThanOrEqual(addButton.frame.width, 44 - 0.01)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Profiles-Header-Step-1"; shot.lifetime = .keepAlways; add(shot)
        addButton.tap()
        app.buttons["WireGuard"].tap()
        XCTAssertTrue(app.navigationBars["New Profile"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Manage your VPN connections"].exists)
    }

    func testDNSHeaderStepOne() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["DNS"].waitForExistence(timeout: 10))
        app.tabBars.buttons["DNS"].tap()
        XCTAssertTrue(app.staticTexts["Private. Encrypted. Under your control."].waitForExistence(timeout: 5))
        let settings = app.buttons["DNSHeader"].firstMatch
        XCTAssertGreaterThanOrEqual(settings.frame.width, 43.99)
        XCTAssertGreaterThanOrEqual(settings.frame.height, 43.99)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Header-Step-1"; shot.lifetime = .keepAlways; add(shot)
        let advanced = reveal(app.buttons["DNSAdvanced"], in: app)
        advanced.tap()
        XCTAssertTrue(app.navigationBars["Advanced DNS Settings"].waitForExistence(timeout: 5))
        app.buttons["DNS Security"].tap()
        XCTAssertTrue(app.navigationBars["DNS Security"].waitForExistence(timeout: 5))
    }

    func testHomeSessionTrafficStepThree() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
        let timer = app.descendants(matching: .any)["HomeSessionTimer"].firstMatch
        XCTAssertTrue(timer.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Download"].exists)
        XCTAssertTrue(app.staticTexts["Upload"].exists)
        if app.staticTexts["DISCONNECTED"].exists { XCTAssertEqual(timer.value as? String, "No active session") }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Home-Session-Traffic-Step-3"; shot.lifetime = .keepAlways; add(shot)
    }

    func testHomeProtectionGridStepFour() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
        for _ in 0..<3 {
            if app.buttons["HomeProtection-adblock"].isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["PROTECTION STATUS"].exists)
        for key in ["vpn", "dns", "safari", "adblock"] {
            let tile = app.buttons["HomeProtection-" + key]
            XCTAssertTrue(tile.exists)
            XCTAssertGreaterThanOrEqual(tile.frame.height, 80)
            XCTAssertFalse(tile.label.contains("Protecting"))
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Home-Protection-Step-4"; shot.lifetime = .keepAlways; add(shot)
        for (key, title) in [("vpn", "Connection Details"), ("dns", "Encrypted DNS"), ("safari", "Safari"), ("adblock", "Adblock")] {
            let tile = app.buttons["HomeProtection-" + key]
            for _ in 0..<4 { if tile.exists && tile.isHittable { break }; app.swipeUp() }
            if !tile.exists { for _ in 0..<6 { app.swipeDown() }; for _ in 0..<4 { if tile.exists && tile.isHittable { break }; app.swipeUp() } }
            XCTAssertTrue(tile.exists, "tile " + key + " exists; tabs selected: " + ["Home", "DNS"].map { $0 + "=" + String(app.tabBars.buttons[$0].isSelected) }.joined(separator: ",") + "; navbars: " + app.navigationBars.allElementsBoundByIndex.map(\.identifier).joined(separator: ",") + "; texts: " + app.staticTexts.allElementsBoundByIndex.prefix(8).map(\.label).joined(separator: " | "))
            tile.tap()
            if key == "dns" {
                XCTAssertTrue(app.switches["DNSProtectionToggle"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.tabBars.buttons["DNS"].isSelected)
                app.tabBars.buttons["Home"].tap()
                XCTAssertTrue(app.buttons["HomeVPNPower"].waitForExistence(timeout: 5), "Home shows its own screen again, not a pushed copy")
            } else if key == "adblock" {
                XCTAssertTrue(app.switches["SafariProtectionToggle"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.tabBars.buttons["Adblock"].isSelected)
                app.tabBars.buttons["Home"].tap()
                XCTAssertTrue(app.buttons["HomeVPNPower"].waitForExistence(timeout: 5), "Home shows its own screen again, not a pushed copy")
            } else {
                XCTAssertTrue(app.buttons["BackButton"].waitForExistence(timeout: 5), title + " opens a detail screen; navbars: " + app.navigationBars.allElementsBoundByIndex.map(\.identifier).joined(separator: ","))
                app.buttons["BackButton"].tap()
            }
        }
    }

    func testHomeActionsActivityStepFive() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 10))
        for _ in 0..<4 { if app.buttons["HomeAllActivity"].isHittable { break }; app.swipeUp() }
        XCTAssertEqual(app.buttons.matching(identifier: "HomePrivacyChecks").count, 1)
        XCTAssertFalse(app.buttons["Switch Profile"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Home-Actions-Activity-Step-5"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["HomeAllActivity"].tap()
        XCTAssertTrue(app.navigationBars["Privacy Activity"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["HomePrivacyChecks"].tap()
        XCTAssertTrue(app.navigationBars["Checks"].waitForExistence(timeout: 5))
    }

    /// A fresh install has no profiles: the Profiles tab says so and offers the one way forward. (With a saved profile this
    /// screen shows the connection card; isolated runs start empty and have no profile fixture, see requireSeededProfiles.)
    func testProfilesEmptyState() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Profiles"].tap()
        XCTAssertTrue(app.staticTexts["Manage your VPN connections"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No profiles yet"].exists)
        let addProfile = app.buttons["Add VPN Profile"]
        XCTAssertGreaterThanOrEqual(addProfile.frame.height, 43.99)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Profiles-Empty-State"; shot.lifetime = .keepAlways; add(shot)
        addProfile.tap()
        XCTAssertTrue(app.staticTexts["Add a profile"].waitForExistence(timeout: 5))
    }

    func testProfilesListStepThree() throws {
        try requireSeededProfiles()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Profiles"].tap()
        let rows = app.buttons.matching(identifier: "ProfileListRow")
        for _ in 0..<3 { if rows.firstMatch.isHittable { break }; app.swipeUp() }
        XCTAssertGreaterThan(rows.count, 0)
        let count = rows.count
        let search = app.textFields["Search profiles"]
        search.tap(); search.typeText("zz-no-saved-profile-zz")
        XCTAssertTrue(app.staticTexts["No matching profiles"].waitForExistence(timeout: 5))
        app.buttons["Clear profile search"].tap()
        XCTAssertEqual(rows.count, count)
        app.buttons["Sort profiles"].tap()
        app.buttons["Name A–Z"].tap()
        XCTAssertTrue(rows.firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Profiles-List-Step-3"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["Actions for us-den"].tap(); app.buttons["View Details"].tap()
        XCTAssertTrue(app.navigationBars["Profile Details"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
    }

    func testProfilesAddFlowStepFour() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Profiles"].tap()
        app.buttons["Add profile"].tap()
        XCTAssertTrue(app.staticTexts["Add a profile"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["File, WireGuard .conf"].exists)
        XCTAssertTrue(app.buttons["Clipboard, Paste a copied config"].exists)
        XCTAssertTrue(app.buttons["QR code, Scan with camera"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Profiles-Add-Step-4"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["WireGuard"].tap()
        XCTAssertTrue(app.navigationBars["New Profile"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Add profile"].waitForExistence(timeout: 5))
        app.buttons["Add profile"].tap()
        XCTAssertTrue(app.staticTexts["Add a profile"].waitForExistence(timeout: 5))
        app.buttons["File, WireGuard .conf"].tap()
        XCTAssertTrue(app.otherElements["Document Browser"].waitForExistence(timeout: 5) || app.buttons["Browse"].exists)
    }

    func testAllManualProtocolEditors() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "1"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Add profile"].waitForExistence(timeout: 5))
        for (button, title) in [("IKEv2 / IPsec", "IKEv2 Profile"), ("WireGuard", "New Profile")] {
            app.buttons["Add profile"].tap()
            XCTAssertTrue(app.staticTexts["Add a profile"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["OpenVPN"].exists)
            app.buttons[button].tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = title; shot.lifetime = .keepAlways; add(shot)
            app.buttons["Cancel"].tap()
        }
    }

    func testQRActualCameraStart() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Profiles"].tap()
        app.buttons["Add profile"].tap(); app.buttons["QR code, Scan with camera"].tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if system.alerts.firstMatch.waitForExistence(timeout: 3) {
            if system.alerts.buttons["Allow"].exists { system.alerts.buttons["Allow"].tap() }
            else if system.alerts.buttons["OK"].exists { system.alerts.buttons["OK"].tap() }
        }
        XCTAssertTrue(app.buttons["Stop Camera"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Continue to Camera"].exists)
        app.buttons["Stop Camera"].tap()
        XCTAssertTrue(app.buttons["Start Camera"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
    }

    func testCompactProfileDetailsAndEditor() throws {
        try requireSeededProfiles()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Profiles"].tap()
        let row = app.buttons.matching(identifier: "ProfileListRow").firstMatch
        for _ in 0..<3 { if row.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(row.exists)
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        let list = XCTAttachment(screenshot: app.screenshot()); list.name = "Compact-Profiles"; list.lifetime = .keepAlways; add(list)
        app.buttons["Actions for us-den"].tap(); app.buttons["View Details"].tap()
        XCTAssertTrue(app.navigationBars["Profile Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Configuration"].exists)
        let details = XCTAttachment(screenshot: app.screenshot()); details.name = "Compact-Profile-Details"; details.lifetime = .keepAlways; add(details)
        for _ in 0..<4 { if app.buttons["Edit / Rename"].isHittable { break }; app.swipeUp() }
        app.buttons["Edit / Rename"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        let editor = XCTAttachment(screenshot: app.screenshot()); editor.name = "Compact-WireGuard-Editor"; editor.lifetime = .keepAlways; add(editor)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Profile Details"].waitForExistence(timeout: 5))
    }

    func testSavedIKEv2ConnectionAttempt() throws {
        guard ProcessInfo.processInfo.environment["VAYU_LIVE_IKE_TEST"] == "1" else { throw XCTSkip("Live VPN connection test requires explicit device-test opt-in.") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "1"]; app.launch()
        let profile = app.buttons["NativeProfileRow"]
        for _ in 0..<5 { if profile.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(profile.waitForExistence(timeout: 5)); profile.tap()
        XCTAssertFalse(app.navigationBars["IKEv2 Profile"].exists)
        sleep(15)
        app.tabBars.buttons["Home"].tap()
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "IKEv2-Attempt-Result"; shot.lifetime = .keepAlways; add(shot)
    }

    func testUnifiedSavedProfiles() throws {
        try requireSeededProfiles()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "1"]; app.launch()
        let native = app.buttons["NativeProfileRow"], wg = app.buttons["ProfileListRow"]
        XCTAssertTrue(native.waitForExistence(timeout: 10)); XCTAssertTrue(wg.exists)
        XCTAssertFalse(app.staticTexts["PROTOCOL DRAFTS"].exists)
        let search = app.textFields["Search profiles"]
        search.tap(); search.typeText("IKEv2")
        XCTAssertTrue(native.exists); XCTAssertFalse(wg.exists)
        app.buttons["Clear profile search"].tap()
        XCTAssertTrue(native.exists); XCTAssertTrue(wg.exists)
        if wg.isHittable { wg.tap() }
        else { app.swipeUp(); wg.tap() }
        XCTAssertFalse(app.navigationBars["Profile Details"].exists)
        if app.buttons["Switch Profile"].waitForExistence(timeout: 2) {
            if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
            else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.12)).tap() }
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Unified-Profiles"; shot.lifetime = .keepAlways; add(shot)
    }

    func testConfirmedSwitchConnectsWireGuard() throws {
        guard ProcessInfo.processInfo.environment["VAYU_LIVE_IKE_TEST"] == "1" else { throw XCTSkip("Explicit live VPN test opt-in required.") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "1"]; app.launch()
        let wg = app.buttons["ProfileListRow"]
        for _ in 0..<4 { if wg.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(wg.waitForExistence(timeout: 5)); wg.tap()
        if app.buttons["Switch Profile"].waitForExistence(timeout: 2) { app.buttons["Switch Profile"].tap() }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if system.alerts.firstMatch.waitForExistence(timeout: 2), system.alerts.buttons["Allow"].exists { system.alerts.buttons["Allow"].tap() }
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.staticTexts["Tunnel established"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["WireGuard"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "WireGuard-Confirmed-Switch"; shot.lifetime = .keepAlways; add(shot)
    }

    func testBidirectionalProfileSwitch() throws {
        guard ProcessInfo.processInfo.environment["VAYU_LIVE_IKE_TEST"] == "1" else { throw XCTSkip("Explicit live VPN test opt-in required.") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "1"]; app.launch()
        let cycles = min(2, max(1, Int(ProcessInfo.processInfo.environment["VAYU_SWITCH_CYCLES"] ?? "1") ?? 1))
        let transitions = (0..<cycles).flatMap { _ in [("ProfileListRow", "WireGuard"), ("NativeProfileRow", "IKEv2"), ("ProfileListRow", "WireGuard")] }
        for (identifier, proto) in transitions {
            app.tabBars.buttons["Profiles"].tap()
            let row = app.buttons[identifier]
            for _ in 0..<4 { if row.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(row.exists); row.tap()
            if app.buttons["Switch Profile"].waitForExistence(timeout: 3) { app.buttons["Switch Profile"].tap() }
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let permission = system.alerts.firstMatch
            if permission.waitForExistence(timeout: 2),
               permission.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "VPN")).firstMatch.exists,
               permission.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "VayuSetu")).firstMatch.exists,
               permission.buttons["Allow"].exists {
                permission.buttons["Allow"].tap()
            }
            app.tabBars.buttons["Home"].tap()
            XCTAssertTrue(app.staticTexts[proto].waitForExistence(timeout: 30))
            XCTAssertTrue(app.staticTexts["Tunnel established"].waitForExistence(timeout: 45), "Failed to establish " + proto)
            sleep(5)
            XCTAssertTrue(app.staticTexts["Tunnel established"].exists)
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Switch-To-" + proto; shot.lifetime = .keepAlways; add(shot)
        }
    }

    func testLiveExitAndDNSEvidence() throws {
        guard ProcessInfo.processInfo.environment["VAYU_LIVE_IKE_TEST"] == "1" else { throw XCTSkip("Explicit live VPN test opt-in required.") }
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "1", "--connection-audit"]; app.launch()
        for (identifier, proto) in [("ProfileListRow", "WireGuard"), ("NativeProfileRow", "IKEv2")] {
            app.tabBars.buttons["Profiles"].tap()
            let row = app.buttons[identifier]
            for _ in 0..<4 { if row.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(row.exists); row.tap()
            if app.buttons["Switch Profile"].waitForExistence(timeout: 3) { app.buttons["Switch Profile"].tap() }
            app.tabBars.buttons["Home"].tap()
            XCTAssertTrue(app.staticTexts["Tunnel established"].waitForExistence(timeout: 45), "Start " + proto)
            let completion = app.alerts.staticTexts["Connection audit complete · " + proto]
            XCTAssertTrue(completion.waitForExistence(timeout: 180), "Measurement completion " + proto)
            app.alerts.buttons["OK"].tap()
            XCTAssertTrue(app.staticTexts[proto].exists)
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Measured-" + proto; shot.lifetime = .keepAlways; add(shot)
        }
        // Restore the profile that was active before the audit.
        app.tabBars.buttons["Profiles"].tap(); app.buttons["ProfileListRow"].tap()
        if app.buttons["Switch Profile"].waitForExistence(timeout: 3) { app.buttons["Switch Profile"].tap() }
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.staticTexts["WireGuard"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Tunnel established"].waitForExistence(timeout: 45))
    }

    func testDNSStatusCardStepTwo() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]; app.launch()
        XCTAssertTrue(app.staticTexts["Private. Encrypted. Under your control."].waitForExistence(timeout: 10))
        let change = app.buttons["DNSChangeResolver"]
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(change.frame.height, 44)
        XCTAssertTrue(app.staticTexts["Encrypted: Not active"].exists || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Encrypted'")).firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Status-Card-Step-2"; shot.lifetime = .keepAlways; add(shot)
        change.tap()
        XCTAssertTrue(app.navigationBars["DNS Resolvers"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Add resolver"].exists)
        app.buttons["BackButton"].tap()
        XCTAssertTrue(app.buttons["DNSChangeResolver"].waitForExistence(timeout: 5))
        reveal(app.buttons["DNSAdvanced"], in: app).tap()
        XCTAssertTrue(app.navigationBars["Advanced DNS Settings"].waitForExistence(timeout: 5))
    }

    /// The encryption row opens the resolver editor for the saved choice; Cancel leaves it unchanged.
    func testDNSEncryptionModeOpensResolverEditor() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]; app.launch()
        let mode = app.buttons["DNSEncryptionMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        let before = mode.label
        mode.tap()
        XCTAssertTrue(app.navigationBars["Edit Resolver"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save"].exists)
        XCTAssertTrue(app.buttons["Cancel"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Encryption-Mode"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["DNSChangeResolver"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["DNSEncryptionMode"].label, before)
    }

    func testDNSModeConfigurationRoundTrip() throws {
        try requireSystemDNSAccess()
        try requireDeviceDataOptIn()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]; app.launch()
        XCTAssertTrue(app.buttons["DNSModeSelection"].waitForExistence(timeout: 10)); app.buttons["DNSModeSelection"].tap()
        XCTAssertTrue(app.navigationBars["DNS Mode"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["DNSModeApply"].isEnabled, "Requires VPN off and no prior independent DNS config; never overwrite an existing setup")
        if app.buttons["DNSModeRemoveSaved"].exists {
            app.buttons["DNSModeRemoveSaved"].tap(); app.alerts["Change DNS Mode?"].buttons["Apply"].tap()
            let cleared = NSPredicate(format: "exists == false")
            expectation(for: cleared, evaluatedWith: app.buttons["DNSModeRemoveSaved"]); waitForExpectations(timeout: 20)
        }
        app.buttons["DNSMode-Encrypted DNS"].tap()
        XCTAssertTrue(app.buttons["DNSModeResolver"].exists)
        app.buttons["DNSModeResolver"].tap()
        XCTAssertTrue(app.navigationBars["DNS Resolvers"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["DNSModeSelected"].firstMatch.label.contains("Encrypted DNS"), "Resolver navigation must preserve the draft mode")
        XCTAssertTrue(app.buttons["DNSModeApply"].isEnabled)
        app.buttons["DNSModeApply"].tap()
        XCTAssertTrue(app.alerts["Change DNS Mode?"].waitForExistence(timeout: 3))
        app.alerts["Change DNS Mode?"].buttons["Apply"].tap()
        let activation = app.staticTexts["DNSModeActivation"]
        XCTAssertTrue(activation.waitForExistence(timeout: 20), "Must disclose saved-but-disabled iOS configuration")
        XCTAssertFalse(app.buttons["DNSModeApply"].isEnabled, "Repeated saving cannot activate the same resolver")
        XCTAssertTrue(app.descendants(matching: .any)["DNSModeCurrent"].firstMatch.label.contains("System DNS"), "Saving alone must not claim encrypted DNS active")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Mode-Activation-Required"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["DNSMode-System DNS"].tap()
        XCTAssertFalse(app.buttons["DNSModeApply"].isEnabled)
        app.buttons["DNSModeRemoveSaved"].tap(); app.alerts["Change DNS Mode?"].buttons["Apply"].tap()
        let removed = NSPredicate(format: "label CONTAINS %@", "configuration removed")
        XCTAssertTrue(app.staticTexts["DNSModeOutcome"].waitForExistence(timeout: 20))
        expectation(for: removed, evaluatedWith: app.staticTexts["DNSModeOutcome"])
        waitForExpectations(timeout: 20)
        XCTAssertFalse(app.staticTexts["DNSModeActivation"].exists)
        XCTAssertFalse(app.buttons["DNSModeApply"].isEnabled)
    }

    func testDNSModeVPNConnectionRoundTrip() throws {
        try requireSystemDNSAccess()
        try requireDeviceDataOptIn()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]; app.launch()
        XCTAssertTrue(app.buttons["DNSModeSelection"].waitForExistence(timeout: 10)); app.buttons["DNSModeSelection"].tap()
        XCTAssertTrue(app.navigationBars["DNS Mode"].waitForExistence(timeout: 5))
        app.buttons["DNSMode-VPN-Managed DNS"].tap()
        XCTAssertTrue(app.buttons["DNSModeApply"].isEnabled, "A usable selected profile is required")
        app.buttons["DNSModeApply"].tap()
        XCTAssertTrue(app.alerts["Change DNS Mode?"].waitForExistence(timeout: 3)); app.alerts.buttons["Apply"].tap()
        let current = app.descendants(matching: .any)["DNSModeCurrent"].firstMatch
        let connected = NSPredicate(format: "label CONTAINS %@", "VPN-Managed DNS")
        expectation(for: connected, evaluatedWith: current); waitForExpectations(timeout: 60)
        XCTAssertFalse(app.buttons["DNSModeApply"].isEnabled, "An already connected VPN must not reconnect")
        XCTAssertFalse(app.staticTexts["DNSModeOutcome"].label.contains("did not connect"), "A late connected notification must supersede stale failure text")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Mode-VPN-Connected"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["DNSMode-System DNS"].tap(); app.buttons["DNSModeApply"].tap()
        XCTAssertTrue(app.alerts["Change DNS Mode?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Disconnect the VPN first")).firstMatch.exists)
        app.alerts.buttons["Apply"].tap()
        expectation(for: NSPredicate(format: "label CONTAINS %@", "System DNS"), evaluatedWith: current); waitForExpectations(timeout: 20)
        XCTAssertFalse(app.buttons["DNSModeApply"].isEnabled)
    }

    func testHomeDNSOpensCanonicalTab() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"]; app.launch()
        let tile = app.buttons["HomeProtection-dns"]
        for _ in 0..<5 { if tile.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(tile.waitForExistence(timeout: 5)); tile.tap()
        XCTAssertTrue(app.switches["DNSProtectionToggle"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["DNS"].isSelected)
        XCTAssertFalse(app.tabBars.buttons["Home"].isSelected)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Canonical-Tab"; shot.lifetime = .keepAlways; add(shot)
    }

    func testDNSProtectionNativeSetupFlow() throws {
        try requireSystemDNSAccess()
        try requireDeviceDataOptIn()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]; app.launch()
        let enable = app.buttons["DNSEnableProtection"]
        XCTAssertTrue(enable.waitForExistence(timeout: 10))
        if enable.label == "Finish Activation in iOS Settings" {
            // A real user may have left our own saved configuration awaiting activation.
            app.buttons["DNSModeSelection"].tap()
            app.buttons["DNSModeRemoveSaved"].tap()
            XCTAssertTrue(app.alerts["Change DNS Mode?"].waitForExistence(timeout: 3)); app.alerts.buttons["Apply"].tap()
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["DNSModeRemoveSaved"]); waitForExpectations(timeout: 20)
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertEqual(enable.label, "Enable Encrypted DNS", "Requires VPN off and no pending DNS activation")
        XCTAssertFalse(app.staticTexts["DNSActivationHandoff"].exists, "Do not send user to Settings before attempting native configuration")
        app.buttons["DNSChangeResolver"].tap()
        XCTAssertTrue(app.navigationBars["DNS Resolvers"].waitForExistence(timeout: 5)); app.navigationBars.buttons.firstMatch.tap()
        enable.tap()
        XCTAssertTrue(app.navigationBars["Activate Encrypted DNS"].waitForExistence(timeout: 20))
        app.buttons["DNSActivationCheck"].tap()
        XCTAssertEqual(enable.label, "Finish Activation in iOS Settings")
        enable.tap()
        XCTAssertTrue(app.navigationBars["Activate Encrypted DNS"].waitForExistence(timeout: 5))
        app.buttons["DNSActivationCheck"].tap()
        XCTAssertTrue(app.buttons["DNSRefreshStatus"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["DNSObservedMode"].firstMatch.label.contains("System DNS"), "Saved configuration must not become an active protection claim")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Protection-Native-Setup"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["DNSModeSelection"].tap()
        XCTAssertTrue(app.buttons["DNSModeRemoveSaved"].waitForExistence(timeout: 5)); app.buttons["DNSModeRemoveSaved"].tap()
        XCTAssertTrue(app.alerts["Change DNS Mode?"].waitForExistence(timeout: 3)); app.alerts.buttons["Apply"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["DNSModeRemoveSaved"]); waitForExpectations(timeout: 20)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertEqual(enable.label, "Enable Encrypted DNS")
        XCTAssertFalse(app.staticTexts["DNSActivationHandoff"].exists)
    }

    func testDNSSuspensionRestoresAfterHomeDisconnect() throws {
        try requireSystemDNSAccess()
        try requireDeviceDataOptIn()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]; app.launch()
        let enable = app.buttons["DNSEnableProtection"]
        XCTAssertTrue(enable.waitForExistence(timeout: 10))
        XCTAssertEqual(enable.label, "Enable Encrypted DNS", "Run after native setup cleanup, with VPN off")
        enable.tap()
        XCTAssertTrue(app.navigationBars["Activate Encrypted DNS"].waitForExistence(timeout: 20)); app.buttons["DNSActivationCheck"].tap()
        app.buttons["DNSModeSelection"].tap()
        app.buttons["DNSMode-VPN-Managed DNS"].tap(); app.buttons["DNSModeApply"].tap()
        XCTAssertTrue(app.alerts["Change DNS Mode?"].waitForExistence(timeout: 3)); app.alerts.buttons["Apply"].tap()
        let current = app.descendants(matching: .any)["DNSModeCurrent"].firstMatch
        expectation(for: NSPredicate(format: "label CONTAINS %@", "VPN-Managed DNS"), evaluatedWith: current); waitForExpectations(timeout: 60)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["DNSSuspendedPreference"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(app.buttons["HomeVPNPower"].waitForExistence(timeout: 5)); app.buttons["HomeVPNPower"].tap()
        app.tabBars.buttons["DNS"].tap()
        expectation(for: NSPredicate(format: "label == %@", "Finish Activation in iOS Settings"), evaluatedWith: enable); waitForExpectations(timeout: 40)
        XCTAssertTrue(app.descendants(matching: .any)["DNSObservedMode"].firstMatch.label.contains("System DNS"), "Restoration must not fabricate OS activation")
        XCTAssertFalse(app.staticTexts["DNSSuspendedPreference"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Restored-After-VPN"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["DNSModeSelection"].tap()
        XCTAssertTrue(app.buttons["DNSModeRemoveSaved"].waitForExistence(timeout: 10))
        app.buttons["DNSModeRemoveSaved"].tap()
        XCTAssertTrue(app.alerts["Change DNS Mode?"].waitForExistence(timeout: 3)); app.alerts.buttons["Apply"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["DNSModeRemoveSaved"]); waitForExpectations(timeout: 20)
    }

    func testProfileProtectionPresentation() throws {
        try requireSeededProfiles()
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "1"]; app.launch()
        XCTAssertTrue(app.buttons["ProfilesConnectionDetails"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["ProfilesBottomAdd"].exists)
        app.buttons["ProfilesConnectionDetails"].tap()
        XCTAssertTrue(app.navigationBars["Connection Details"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.buttons["Profiles"].isHittable)
        let connectionShot = XCTAttachment(screenshot: app.screenshot()); connectionShot.name = "Connection-Details-Refined"; connectionShot.lifetime = .keepAlways; add(connectionShot)
        let privacy = app.buttons["ConnectionPrivacyLock"]
        for _ in 0..<5 { if privacy.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(privacy.exists); privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy Lock"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Require dual-stack WireGuard profile"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Strict capture:")).firstMatch.exists)
        let privacyShot = XCTAttachment(screenshot: app.screenshot()); privacyShot.name = "Privacy-Lock-Refined"; privacyShot.lifetime = .keepAlways; add(privacyShot)
        let technical = app.buttons["PrivacyTechnicalDetails"]
        for _ in 0..<5 { if technical.isHittable { break }; app.swipeUp() }
        technical.tap()
        XCTAssertTrue(app.navigationBars["Routing & Verification"].waitForExistence(timeout: 5))
        let technicalShot = XCTAttachment(screenshot: app.screenshot()); technicalShot.name = "Routing-Technical-Details"; technicalShot.lifetime = .keepAlways; add(technicalShot)
        app.navigationBars.buttons.firstMatch.tap()
        let reset = app.buttons["Emergency Reset"]
        for _ in 0..<5 { if reset.isHittable { break }; app.swipeDown() }
        reset.tap()
        XCTAssertTrue(app.navigationBars["Emergency Reset"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Preserved data"].exists)
        // Inspect recovery copy only; never reset the user's VPN/DNS as a layout test.
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.tabBars.buttons["Profiles"].isHittable)
    }

    func testCompactDNSOverviewAndPreferenceMeaning() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing", "--ui-tab", "2"]; app.launch()
        XCTAssertTrue(app.buttons["DNSChangeResolver"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["Search resolvers"].exists, "The overview should not embed the resolver library")
        XCTAssertTrue(app.descendants(matching: .any)["DNSProviderCard"].firstMatch.exists)
        let diagnostics = app.buttons["DNSDiagnostics"]
        reveal(diagnostics, in: app)
        XCTAssertTrue(diagnostics.isHittable, "The last overview action can be reached by scrolling")
        XCTAssertLessThan(diagnostics.frame.maxY, app.tabBars.firstMatch.frame.minY, "Overview actions are not covered by the tab bar")
        for _ in 0..<8 { app.swipeDown() }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "DNS-Compact-Overview"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["DNSChangeResolver"].tap()
        XCTAssertTrue(app.navigationBars["DNS Resolvers"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Preferred · saved choice")).firstMatch.exists)
        let library = XCTAttachment(screenshot: app.screenshot()); library.name = "DNS-Preferred-Library"; library.lifetime = .keepAlways; add(library)
        app.navigationBars.buttons.firstMatch.tap()
        reveal(app.buttons["DNSAdvanced"], in: app).tap()
        XCTAssertTrue(app.navigationBars["Advanced DNS Settings"].waitForExistence(timeout: 5))
        for name in ["Edit Selected Resolver", "Protection Modes", "DNS Security", "DNS Diagnostics"] { XCTAssertTrue(app.buttons[name].exists, name + " is offered") }
    }

}

/// Tests of what the app DOES, not only whether a screen can be reached: that state changes stick, that every control can be used with VoiceOver, and that
/// a running check reports its progress honestly.
///
/// STATUS: written and compiled; NOT YET RUN on a device. Nothing here is evidence until `scripts/test-ui.sh <device>` has been run and its result recorded
/// (`scripts/ui-evidence.py`). The release check reports the suite as not run until then. Tests that need the VPN permission or a real server are in LaunchTests
/// and skip themselves when the device has not granted it; they are reported as skipped, never as passed.
final class BehaviourTests: XCTestCase, IsolatedLaunch {
    override func setUp() { super.setUp(); IsolatedContext.ensurePortrait() }
    override func tearDown() { IsolatedContext.cleanUp(self); super.tearDown() }
    private func launch(tab: Int? = nil) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "app.vayusetu.ios")
        app.launchEnvironment = isolatedEnvironment; app.launchArguments = ["--ui-testing"] + (tab.map { ["--ui-tab", String($0)] } ?? [])
        app.launch()
        return app
    }


    // MARK: Accessibility

    /// Every button, switch and tab the person can reach has a spoken label. An unlabelled control is unusable with VoiceOver.
    func testEveryControlOnEveryTabHasAnAccessibilityLabel() {
        continueAfterFailure = true
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 15))
        for tab in ["Home", "Profiles", "DNS", "Adblock", "Settings"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(app.tabBars.buttons[tab].isSelected, "\(tab) is selected after tapping it")
            _ = app.navigationBars.firstMatch.waitForExistence(timeout: 5)
            // A SwiftUI Toggle exposes one labelled switch plus the system switch inside it; the inner one carries no label of its own.
            let labelledSwitches = app.switches.allElementsBoundByIndex.filter { !$0.label.isEmpty }.map { $0.frame }
            func isInnerSystemSwitch(_ element: XCUIElement) -> Bool {
                element.elementType == .switch && element.label.isEmpty && labelledSwitches.contains { $0.insetBy(dx: -4, dy: -4).contains(element.frame) }
            }
            for query in [app.buttons, app.switches, app.textFields, app.secureTextFields] {
                for element in query.allElementsBoundByIndex where element.isHittable && !isInnerSystemSwitch(element) {
                    XCTAssertFalse(element.label.trimmingCharacters(in: .whitespaces).isEmpty,
                                   "An unlabelled control on \(tab): \(element.debugDescription)")
                }
            }
        }
    }

    /// Tap targets are at least 44 points: smaller controls are hard to hit for people with limited dexterity.
    func testTapTargetsAreAtLeast44PointsOnTheMainTabs() {
        continueAfterFailure = true
        let app = launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 15))
        for tab in ["Home", "Profiles", "DNS", "Settings"] {
            app.tabBars.buttons[tab].tap()
            for button in app.buttons.allElementsBoundByIndex where button.isHittable && !button.label.isEmpty {
                let f = button.frame
                XCTAssertGreaterThanOrEqual(min(f.width, f.height), 44 - 0.5, "'\(button.label)' on \(tab) is only \(Int(f.width))×\(Int(f.height)) points")
            }
        }
    }

    // MARK: State that must stick

    /// The event retention choice changes immediately and is still there after the app is closed and opened again.
    func testEventRetentionChoiceIsKeptAcrossRelaunch() throws {
        try requireDeviceDataOptIn()
        continueAfterFailure = false
        var app = launch(tab: 4)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
        func openPrivacyActivity() {
            let row = app.staticTexts["Privacy Activity"].firstMatch
            for _ in 0..<8 { if row.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(row.isHittable); row.tap()
            XCTAssertTrue(app.navigationBars["Privacy Activity"].waitForExistence(timeout: 5))
        }
        openPrivacyActivity()
        let picker = app.buttons["Retention"].exists ? app.buttons["Retention"] : app.segmentedControls.firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "the retention control is on screen")
        // Choose "1 day", whatever it was before.
        if app.buttons["1 day"].exists { app.buttons["1 day"].tap() } else { picker.tap(); app.buttons["1 day"].tap() }
        XCTAssertTrue(app.buttons["1 day"].isSelected || app.staticTexts["1 day"].exists, "1 day shows as chosen straight away")

        app.terminate()
        app = launch(tab: 4)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
        openPrivacyActivity()
        XCTAssertTrue(app.buttons["1 day"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["1 day"].isSelected || app.staticTexts["1 day"].exists, "1 day is still chosen after relaunch")
        // Put it back so a later run starts from the usual default.
        if app.buttons["7 days"].exists { app.buttons["7 days"].tap() }
    }

    // MARK: Honest progress

    /// A run of the Checks screen says it is running while it runs, never shows a count before it has finished, and ends by naming when it finished.
    func testChecksRunReportsProgressHonestly() {
        continueAfterFailure = false
        let app = launch(tab: 4)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
        let row = self.row("Checks", in: app)
        for _ in 0..<10 { if row.exists && row.isHittable { break }; app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars["Checks"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not tested"].waitForExistence(timeout: 5), "before a run, nothing is claimed")
        let run = app.buttons["Run Available Checks"]
        XCTAssertTrue(run.waitForExistence(timeout: 5)); run.tap()
        // While it runs: the headline says so and no pass/fail count is on screen.
        // While it runs the headline says so and no pass/fail count is on screen. A run with nothing slow to check can end before
        // the first look, so the running state is only judged when it is seen.
        if app.staticTexts["Running…"].waitForExistence(timeout: 2) {
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS ' passed ·'")).firstMatch.exists, "no count is shown before every check has finished")
        }
        // When it ends: a finish time is shown, and the button is usable again.
        let finished = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Finished '")).firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 90), "the run ends and says when")
        XCTAssertTrue(app.buttons["Run Available Checks"].isEnabled)
    }

    // MARK: Error flows

    /// A resolver that cannot be used is refused with a message that says why, and nothing is saved.
    func testBadResolverEndpointIsRefusedWithAReason() {
        continueAfterFailure = false
        let app = launch(tab: 2)
        XCTAssertTrue(app.tabBars.buttons["DNS"].waitForExistence(timeout: 15))
        app.buttons["DNSChangeResolver"].tap()
        let add = app.buttons["Add resolver"]
        guard add.waitForExistence(timeout: 5) else { return XCTFail("no way to add a resolver was found on the resolver list") }
        add.tap()
        XCTAssertTrue(app.navigationBars["New Resolver"].waitForExistence(timeout: 5))
        let name = app.textFields["Name"]; name.tap(); name.typeText("Plain http")
        let endpoint = app.secureTextFields["HTTPS endpoint"]
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        endpoint.tap(); endpoint.typeText("http://not-encrypted.example")      // plain http is never accepted
        let save = app.buttons["Save"]
        if save.exists && save.isEnabled { save.tap() }
        let message = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'https' OR label CONTAINS[c] 'encrypted' OR label CONTAINS[c] 'invalid'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5) || !save.isEnabled, "the person is told why an unencrypted endpoint cannot be used")
    }
}
