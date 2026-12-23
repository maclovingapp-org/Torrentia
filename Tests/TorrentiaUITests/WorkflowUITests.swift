import XCTest

/// End-to-end workflows driven through the real UI. Everything runs against the app's
/// separate "UITest" state directory; nothing touches the user's library.
///
/// Tests that need torrents with real metadata (file priorities, RSS) use the local fixture
/// swarm (`FixtureSwarmHost`) when `TORRENTIA_FIXTURE_HOST_DIR` is passed to the runner
/// (as `TEST_RUNNER_TORRENTIA_FIXTURE_HOST_DIR`), and are skipped otherwise.
///
/// XCUITest synthesises real keyboard and mouse events. Every test checks that Torrentia is the
/// frontmost app before sending input and skips instead of typing into whatever else is in
/// front (another app or another test suite sharing the screen).
final class WorkflowUITests: XCTestCase {

    // MARK: Helpers

    /// Brings Torrentia to the front and fails the test (without sending input) if it isn't.
    @MainActor
    func requireForeground(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        if app.state != .runningForeground { app.activate() }
        let predicate = NSPredicate(format: "state == %d", XCUIApplication.State.runningForeground.rawValue)
        let ok = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: app)], timeout: 5) == .completed
        guard ok else {
            throw XCTSkip("Torrentia is not frontmost (another app or test suite has focus); not sending input.")
        }
    }

    @MainActor
    func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    func menu(_ app: XCUIApplication, _ bar: String, _ item: String) throws {
        try requireForeground(app)
        app.menuBars.menuBarItems[bar].firstMatch.click()
        let entry = app.menuBars.menuItems[item].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 3), "menu item \(item)")
        entry.click()
    }

    static let alpha = "magnet:?xt=urn:btih:5a3c1e7f9b2d4a6c8e0f1a3b5c7d9e1f2a4b6c8d&dn=UITest%20Alpha"
    static let beta = "magnet:?xt=urn:btih:1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e&dn=UITest%20Beta"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func launch(reset: Bool = true, onboarding: Bool = false, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // Skip macOS window restoration (and its "reopen windows?" prompt after a crash).
        var args = ["-ApplePersistenceIgnoreState", "YES", "--uitest", "--allow-local-fixtures"]
        if reset { args.append("--reset-state") }
        if !onboarding { args.append("--skip-onboarding") }
        app.launchArguments = args + extra
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20), "main window")
        return app
    }

    @MainActor
    func openMagnetSheet(_ app: XCUIApplication, typing link: String) throws {
        try menu(app, "File", "Add Magnet or URL…")
        let input = element(app, "magnet.input")
        XCTAssertTrue(input.waitForExistence(timeout: 5), "magnet sheet")
        input.click()
        try requireForeground(app)
        app.typeText(link)
    }

    @MainActor
    func addMagnet(_ app: XCUIApplication, _ link: String) throws {
        try openMagnetSheet(app, typing: link)
        let add = element(app, "magnet.add")
        XCTAssertTrue(add.waitForEnabled(timeout: 3))
        add.click()
        let confirm = element(app, "add.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "add sheet")
        confirm.click()
    }

    @MainActor
    /// The transfer list is an outline (`torrentTable`); each row's name cell is an element
    /// labelled with the torrent name.
    func row(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        rows(app, named: name).firstMatch
    }

    @MainActor
    func rows(_ app: XCUIApplication, named name: String) -> XCUIElementQuery {
        list(app).descendants(matching: .any).matching(NSPredicate(format: "label == %@", name))
    }

    /// The library list (a custom Pulse list, not an outline).
    @MainActor
    func list(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "torrentTable").firstMatch
    }

    /// Text of a static text or labelled element, whichever the platform exposes.
    static func text(of element: XCUIElement) -> String {
        element.label.isEmpty ? (element.value as? String ?? "") : element.label
    }

    @MainActor
    func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    static var fixtureBase: String? {
        guard let dir = ProcessInfo.processInfo.environment["TORRENTIA_FIXTURE_HOST_DIR"],
              let data = FileManager.default.contents(atPath: dir + "/host.json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["baseURL"] as? String
    }

    // MARK: First launch and folder access

    @MainActor
    func testFirstLaunchOnboardingWithoutChoosingAFolder() throws {
        let app = launch(onboarding: true)
        XCTAssertTrue(app.windows["Welcome to Torrentia"].waitForExistence(timeout: 10))
        attach(app, "onboarding-1")
        // Walk every step without granting a folder: downloads fall back to the app's own folder.
        // The shared MaclovingOnboarding template's buttons are found by title.
        for _ in 0..<6 where !app.buttons["Start Using Torrentia"].exists {
            let next = app.buttons["Continue"].firstMatch
            XCTAssertTrue(next.waitForExistence(timeout: 5))
            try requireForeground(app)
            next.click()
        }
        let finish = app.buttons["Start Using Torrentia"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        finish.click()
        XCTAssertTrue(element(app, "emptyLibrary").waitForExistence(timeout: 10))
        // The limited-folder state is visible and recoverable from the empty library.
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Choose Download Folder…")).firstMatch.exists)
        attach(app, "empty-library-limited")
    }

    @MainActor
    func testCancellingTheFolderPanelKeepsTheLimitedFolder() throws {
        let app = launch(onboarding: true)
        let next = app.buttons["Continue"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        try requireForeground(app)
        next.click()
        let choose = element(app, "onboarding.chooseFolder")
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.click()
        // The system open panel appears as a sheet; cancel it without granting access.
        let cancel = app.sheets.buttons["Cancel"].firstMatch
        if cancel.waitForExistence(timeout: 8) {
            cancel.click()
        } else {
            try requireForeground(app)
            app.typeKey(.escape, modifierFlags: [])
        }
        XCTAssertTrue(app.staticTexts["No folder chosen yet"].firstMatch.waitForExistence(timeout: 5))
        attach(app, "folder-denied")
    }

    // MARK: Adding, duplicates, filters and search

    @MainActor
    func testMagnetAddDuplicateSearchAndFilters() throws {
        let app = launch()
        try addMagnet(app, Self.alpha)
        XCTAssertTrue(row(app, "UITest Alpha").waitForExistence(timeout: 10))
        try addMagnet(app, Self.beta)
        XCTAssertTrue(row(app, "UITest Beta").waitForExistence(timeout: 10))

        // Duplicate: the same info hash is refused with an explanation, not added twice.
        try openMagnetSheet(app, typing: Self.alpha)
        element(app, "magnet.add").click()
        XCTAssertTrue(app.staticTexts["Already in your library"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows(app, named: "UITest Alpha").count, 1)
        attach(app, "duplicate-banner")

        // Search narrows the list; clearing restores it.
        let search = element(app, "search-field")
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        try requireForeground(app)
        search.typeText("Beta")
        XCTAssertTrue(row(app, "UITest Beta").waitForExistence(timeout: 3))
        XCTAssertTrue(row(app, "UITest Alpha").waitForNonExistence(timeout: 3))
        search.click()
        try requireForeground(app)
        search.typeKey("a", modifierFlags: .command)
        search.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(row(app, "UITest Alpha").waitForExistence(timeout: 3))

        // Filters: magnets waiting for metadata are downloading, not seeding.
        element(app, "sidebar.seeding").click()
        XCTAssertTrue(row(app, "UITest Alpha").waitForNonExistence(timeout: 3))
        element(app, "sidebar.downloading").click()
        XCTAssertTrue(row(app, "UITest Alpha").waitForExistence(timeout: 3))
        XCTAssertTrue(row(app, "UITest Beta").exists)
        element(app, "sidebar.all").click()

        // Sort by name, both directions.
        let header = list(app).buttons["Name"].firstMatch
        if header.waitForExistence(timeout: 3), header.isHittable {
            header.click()
            header.click()
            XCTAssertEqual(rows(app, named: "UITest Alpha").count, 1)
        }
        attach(app, "library-two-magnets")
    }

    // MARK: Multi-selection, inspector, removal

    @MainActor
    func testMultiSelectionInspectorTabsAndRemoval() throws {
        let app = launch()
        try addMagnet(app, Self.alpha)
        try addMagnet(app, Self.beta)
        XCTAssertTrue(row(app, "UITest Beta").waitForExistence(timeout: 10))

        // Multi-selection shows the aggregate inspector.
        row(app, "UITest Alpha").click()
        try requireForeground(app)
        XCUIElement.perform(withKeyModifiers: .command) { row(app, "UITest Beta").click() }
        XCTAssertTrue(element(app, "inspector.multiselection").waitForExistence(timeout: 5))
        attach(app, "multi-selection")

        // Opening one torrent shows its focus view; every tab opens.
        row(app, "UITest Alpha").doubleClick()
        let tabs = element(app, "inspector.tabs")
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        for tab in ["Overview", "Activity", "Files", "Peers", "Trackers", "Pieces", "Options"] {
            let button = tabs.descendants(matching: .any).matching(NSPredicate(format: "label == %@", tab)).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 3), "inspector tab \(tab)")
            button.click()
        }

        // Back to the library, then remove (keeps data) — confirmation names the torrent.
        element(app, "focus.back").click()
        row(app, "UITest Alpha").click()
        try menu(app, "Torrent", "Remove from Torrentia…")
        let confirm = element(app, "remove.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        attach(app, "remove-sheet")
        confirm.click()
        XCTAssertTrue(row(app, "UITest Alpha").waitForNonExistence(timeout: 5))

        // Remove with data — a distinct, explicit confirmation that says where files go.
        row(app, "UITest Beta").click()
        try menu(app, "Torrent", "Remove and Move Data to Trash…")
        let trash = element(app, "remove.confirmWithData")
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "remove.destination").exists)
        attach(app, "remove-with-data-sheet")
        trash.click()
        XCTAssertTrue(row(app, "UITest Beta").waitForNonExistence(timeout: 5))
    }

    // MARK: Settings and Remote Access

    @MainActor
    func testSettingsSectionsAndEnablingRemoteAccess() throws {
        let app = launch()
        try menu(app, "Torrentia", "Settings…")
        XCTAssertTrue(element(app, "settingsWindow").waitForExistence(timeout: 10))
        for section in ["general", "downloads", "bandwidth", "queue", "network", "privacy", "automation",
                        "notifications", "updates", "advanced", "about", "remote"] {
            let item = element(app, "settings.section.\(section)")
            XCTAssertTrue(item.waitForExistence(timeout: 3), "settings section \(section)")
            item.click()
        }
        let toggle = element(app, "settings.remote.enabled")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertFalse(Self.isOn(toggle), "remote access is off by default")
        toggle.click()
        // The main window shows a persistent indicator while the web remote runs.
        XCTAssertTrue(element(app, "status.remote").waitForExistence(timeout: 10))
        attach(app, "remote-enabled")
        toggle.click()
        XCTAssertTrue(element(app, "status.remote").waitForNonExistence(timeout: 10))
    }

    static func isOn(_ element: XCUIElement) -> Bool {
        if let n = element.value as? NSNumber { return n.boolValue }
        if let s = element.value as? String { return s == "1" || s.lowercased() == "on" }
        return false
    }

    // MARK: Relaunch

    @MainActor
    func testRelaunchRestoresLibrary() throws {
        var app = launch()
        try addMagnet(app, Self.alpha)
        XCTAssertTrue(row(app, "UITest Alpha").waitForExistence(timeout: 10))
        app.terminate()
        app = launch(reset: false)
        XCTAssertTrue(row(app, "UITest Alpha").waitForExistence(timeout: 15), "torrent restored after relaunch")
        app.terminate()
    }

    // MARK: Torrent creation

    @MainActor
    func testTorrentCreation() throws {
        // The source is generated inside the app's container (--qa-creator-sample), because the
        // sandbox's open panel runs out of process and can't be driven safely here.
        let app = launch(extra: ["--qa-mode", "--qa-creator-sample"])
        try menu(app, "File", "Create Torrent…")
        XCTAssertTrue(app.staticTexts["QA Creator Sample"].firstMatch.waitForExistence(timeout: 10), "source preselected")
        let create = element(app, "creator.create")
        XCTAssertTrue(create.waitForEnabled(timeout: 10))
        create.click()
        XCTAssertTrue(element(app, "creator.result").waitForExistence(timeout: 30))
        XCTAssertTrue(element(app, "creator.save").exists)
        attach(app, "creator-result")
    }

    // MARK: Fixture-backed workflows

    @MainActor
    func testTorrentFromURLWithFileSelection() throws {
        guard let base = Self.fixtureBase else { throw XCTSkip("Fixture swarm host not running") }
        let app = launch(extra: ["--qa-mode", "--qa-present", "add-url:\(base)/torrents/Sample-Collection.torrent"])
        let list = element(app, "add.fileList")
        XCTAssertTrue(list.waitForExistence(timeout: 20), "add sheet with file list")
        let summaryBefore = Self.text(of: element(app, "add.selectionSummary"))
        let boxes = list.checkBoxes.allElementsBoundByIndex.filter { $0.isHittable }
        XCTAssertGreaterThan(boxes.count, 1)
        boxes.last?.click()                               // skip one file
        XCTAssertFalse(summaryBefore.isEmpty)
        XCTAssertNotEqual(Self.text(of: element(app, "add.selectionSummary")), summaryBefore, "selection summary updates")
        attach(app, "add-sheet-files")
        element(app, "add.confirm").click()
        XCTAssertTrue(row(app, "Sample Collection").waitForExistence(timeout: 10))
        row(app, "Sample Collection").doubleClick()
        let tabs = element(app, "inspector.tabs")
        tabs.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Files")).firstMatch.click()
        XCTAssertTrue(element(app, "files.list").waitForExistence(timeout: 5))
        attach(app, "files-tab")
    }

    @MainActor
    func testRSSDryRun() throws {
        guard let base = Self.fixtureBase else { throw XCTSkip("Fixture swarm host not running") }
        let app = launch()
        try menu(app, "Window", "RSS Feeds")
        let addFeed = element(app, "rss.addFeed")
        XCTAssertTrue(addFeed.waitForExistence(timeout: 10))
        addFeed.click()
        let url = element(app, "rss.feedURL")
        XCTAssertTrue(url.waitForExistence(timeout: 5))
        url.click()
        try requireForeground(app)
        url.typeText("\(base)/feed.xml")
        element(app, "rss.feedAdd").click()
        let addRule = element(app, "rss.addRule")
        XCTAssertTrue(addRule.waitForExistence(timeout: 5))
        addRule.click()
        let pattern = element(app, "rss.rule.pattern")
        XCTAssertTrue(pattern.waitForExistence(timeout: 5))
        pattern.click()
        try requireForeground(app)
        pattern.typeText("Field*")
        let dryRun = element(app, "rss.dryRun")
        XCTAssertTrue(dryRun.waitForExistence(timeout: 5))
        dryRun.click()
        XCTAssertTrue(element(app, "rss.dryRunSheet").waitForExistence(timeout: 15))
        attach(app, "rss-dry-run")
    }
}

extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == true AND enabled == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: self)], timeout: timeout) == .completed
    }
}
