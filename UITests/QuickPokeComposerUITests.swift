import XCTest

/// Reproduces the reported bug: with a quick-poke friend configured on the
/// Remote dashboard, the card's "⋯" button opened a sheet that said "Friend
/// not found" even though that friend was plainly visible on the Friends tab.
///
/// Runs against a **real Jolt Server** (no `-snapshotMode`), because the bug
/// never reproduced against `MockSocialBackend` — the difference is exactly
/// what's under test. Requires the app to be built pointing at a reachable
/// server (`JOLT_DEFAULT_SERVER_URL`) and a test account on it with at least
/// one friend, passed in as `JOLT_TEST_SERVER_URL`, `JOLT_TEST_EMAIL` and
/// `JOLT_TEST_PASSWORD` (from the command line, `TEST_RUNNER_`-prefixed).
final class QuickPokeComposerUITests: XCTestCase {
    private struct TestAccount {
        let serverURL: URL
        let email: String
        let password: String

        /// Must match the server the app under test was built with. Passed
        /// in because a UI-test bundle runs out-of-process and can't import
        /// the app's types.
        static func fromEnvironment() -> TestAccount? {
            let env = ProcessInfo.processInfo.environment
            guard let server = env["JOLT_TEST_SERVER_URL"].flatMap(URL.init(string:)),
                  let email = env["JOLT_TEST_EMAIL"], !email.isEmpty,
                  let password = env["JOLT_TEST_PASSWORD"], !password.isEmpty else { return nil }
            return TestAccount(serverURL: server, email: email, password: password)
        }
    }

    private var account: TestAccount!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let account = TestAccount.fromEnvironment() else {
            throw XCTSkip("Set JOLT_TEST_SERVER_URL, JOLT_TEST_EMAIL and JOLT_TEST_PASSWORD to run live-server tests.")
        }
        self.account = account
        try skipUnlessServerReachable()
    }

    /// This is a live-server test: it needs the configured Jolt Server and the
    /// test account. Skip — rather than fail — where neither exists,
    /// so an unreachable server on a CI runner doesn't read as a code defect.
    private func skipUnlessServerReachable() throws {
        let probeURL = account.serverURL.appendingPathComponent("me")
        var request = URLRequest(url: probeURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 8

        var reachable = false
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, _ in
            reachable = response != nil
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 12)

        if !reachable {
            throw XCTSkip("Jolt server at \(probeURL.host() ?? "?") is unreachable.")
        }
    }

    /// - Parameter resetState: pass `false` to keep settings persisted by an
    ///   earlier launch, which is how the app is actually used day to day.
    @MainActor
    private func launchApp(resetState: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        // No -snapshotMode: this must exercise HTTPSocialBackend against a
        // real server. `-fakeDevice` only stands in for the wearable, so the
        // tab bar is reachable; `-resetPersistedState` keeps a quick-poke
        // target from a previous run out of the way.
        app.launchArguments += ["-fakeDevice"]
        if resetState {
            app.launchArguments += ["-resetPersistedState"]
        }
        app.launch()
        return app
    }

    /// The end-to-end path the bug report describes: pick the friend in
    /// Quick Poke settings, then open the dashboard card's composer.
    @MainActor
    func testQuickPokeComposerResolvesConfiguredFriend() throws {
        let app = launchApp()

        let friendName = try signInAndReadFirstFriendName(app)
        try configureQuickPoke(app, friendName: friendName)

        app.selectTab("Remote")

        let composerButton = app.buttons["quickPokeComposerButton"]
        XCTAssertTrue(
            composerButton.waitForExistence(timeout: 10),
            "Quick poke card should be on the dashboard once a friend is configured"
        )
        composerButton.tap()

        // The actual regression: this must resolve to the composer, never to
        // the "Friend not found" state, for a friend that demonstrably exists.
        let composer = app.descendants(matching: .any)["quickPokeComposerSheet"]
        let notFound = app.descendants(matching: .any)["quickPokeFriendNotFound"]

        let settled = NSPredicate { _, _ in composer.exists || notFound.exists }
        wait(for: [expectation(for: settled, evaluatedWith: app)], timeout: 25)

        XCTAssertFalse(notFound.exists, "Composer showed \"Friend not found\" for a friend that exists")
        XCTAssertTrue(composer.exists, "Composer never appeared")
        XCTAssertTrue(
            app.buttons["sendPokeButton"].waitForExistence(timeout: 10),
            "Composer should offer the same full poke controls as the Friends tab"
        )
    }

    /// The everyday path, and the one the bug was reported from: quick poke
    /// was configured in an earlier session, so on this launch the target ID
    /// comes off disk and the friends list from session restore — nothing is
    /// freshly assigned in the tap that opens the sheet.
    @MainActor
    func testQuickPokeComposerResolvesFriendConfiguredInAnEarlierSession() throws {
        let first = launchApp()
        let friendName = try signInAndReadFirstFriendName(first)
        try configureQuickPoke(first, friendName: friendName)
        first.terminate()

        // Relaunch without the reset flag: the quick-poke target and the auth
        // token both survive, exactly as they do between real app launches.
        let app = launchApp(resetState: false)
        app.selectTab("Remote")

        let composerButton = app.buttons["quickPokeComposerButton"]
        XCTAssertTrue(
            composerButton.waitForExistence(timeout: 20),
            "Quick poke card should still be configured after a relaunch"
        )
        composerButton.tap()

        let composer = app.descendants(matching: .any)["quickPokeComposerSheet"]
        let notFound = app.descendants(matching: .any)["quickPokeFriendNotFound"]
        let settled = NSPredicate { _, _ in composer.exists || notFound.exists }
        wait(for: [expectation(for: settled, evaluatedWith: app)], timeout: 25)

        XCTAssertFalse(notFound.exists, "Composer showed \"Friend not found\" after a relaunch")
        XCTAssertTrue(
            app.buttons["sendPokeButton"].waitForExistence(timeout: 10),
            "Composer should offer the full poke controls after a relaunch"
        )
    }

    // MARK: - Steps

    /// Signs in if needed and returns the display name of the first friend on
    /// the account, failing the test if the account has none.
    @MainActor
    private func signInAndReadFirstFriendName(_ app: XCUIApplication) throws -> String {
        app.selectTab("Friends")

        let emailField = app.textFields["emailField"]
        if emailField.waitForExistence(timeout: 10) {
            emailField.tap()
            emailField.typeText(account.email)
            let password = app.secureTextFields["passwordField"]
            password.tap()
            password.typeText(account.password)
            app.buttons["authSubmitButton"].tap()
            dismissSavePasswordPrompt()
        }

        let friendsList = app.descendants(matching: .any)["friendsList"]
        XCTAssertTrue(
            friendsList.waitForExistence(timeout: 30),
            "Friends list never appeared — is the server reachable and the test account valid?"
        )

        // The friend rows are the cells under the "Friends" section; the
        // account is expected to have exactly one.
        let friendCell = app.cells.containing(
            NSPredicate(format: "label CONTAINS %@", "can send:")
        ).firstMatch
        XCTAssertTrue(friendCell.waitForExistence(timeout: 20), "Test account should have at least one friend")

        // Row label is "<display name>, @<handle> · can send: …" — the
        // display name is the leading static text.
        let name = friendCell.staticTexts.firstMatch.label
        XCTAssertFalse(name.isEmpty, "Could not read the friend's display name")
        return name
    }

    /// After a sign-in, iOS offers to save the password in a sheet of its
    /// own, outside the app's hierarchy, which covers the tab bar until it
    /// is answered: a tab tapped meanwhile never changes.
    @MainActor
    private func dismissSavePasswordPrompt() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let notNow = springboard.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 5) {
            notNow.tap()
        }
    }

    @MainActor
    private func configureQuickPoke(_ app: XCUIApplication, friendName: String) throws {
        XCTAssertTrue(app.selectTab("Settings", timeout: 10), "Could not select the Settings tab")
        XCTAssertTrue(
            app.navigationBars["Settings"].waitForExistence(timeout: 10),
            "Settings screen never appeared"
        )
        let link = app.descendants(matching: .any)["quickPokeSettingsLink"].firstMatch
        XCTAssertTrue(scrollToElement(link, in: app), "Quick poke settings link never became reachable")
        link.tap()

        let enableToggle = app.switches["quickPokeEnableToggle"]
        XCTAssertTrue(enableToggle.waitForExistence(timeout: 10))
        if enableToggle.value as? String != "1" {
            enableToggle.switches.firstMatch.tap()
        }

        let picker = app.descendants(matching: .any)["quickPokeFriendPicker"]
        XCTAssertTrue(
            picker.waitForExistence(timeout: 20),
            "Friend picker missing — the settings screen never received the friends list"
        )
        picker.tap()

        let option = app.buttons[friendName].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 10), "Friend \(friendName) not offered in the picker")
        option.tap()

        // Back out to the settings root so the tab switch lands cleanly.
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    /// Waits for `element`, scrolling until it exists and is hittable. List
    /// rows below the fold aren't in the hierarchy until near; swiping only
    /// up can also overshoot — recover by scrolling back down, same as the
    /// design-reference UI helpers.
    @MainActor
    private func scrollToElement(
        _ element: XCUIElement,
        in app: XCUIApplication,
        maxSwipes: Int = 6
    ) -> Bool {
        _ = element.waitForExistence(timeout: 5)
        var swipes = 0
        while !(element.exists && element.isHittable) && swipes < maxSwipes {
            app.swipeUp()
            swipes += 1
        }
        while !(element.exists && element.isHittable) && swipes < maxSwipes * 3 {
            app.swipeDown()
            swipes += 1
        }
        return element.exists && element.isHittable
    }
}
