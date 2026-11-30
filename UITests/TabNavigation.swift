import XCTest

extension XCUIApplication {
    /// Selects a top-level tab by name across device idioms.
    ///
    /// On iPhone the `TabView` renders a classic tab bar, so
    /// `app.tabBars.buttons[name]` works. On iPad (iOS 26) it renders a
    /// floating pill at the *top* instead, which is not a `TabBar` element at
    /// all — the tabs are plain buttons, and each is reported twice (a button
    /// nested inside an identical button). There, `tabBars` matches nothing
    /// ("Failed to tap … No matches found for Descendants matching type
    /// TabBar") and a bare `buttons[name]` is ambiguous.
    ///
    /// So: try the tab bar, then fall back to `.firstMatch` on the button
    /// query.
    ///
    /// A tab that exists is not necessarily on screen: right after signing
    /// in, the keyboard still covers the tab bar, and a tap then lands
    /// nowhere (XCTest reports a hit point of {-1, -1}) while the test goes
    /// on as if the tab had changed. So the tab is tapped only once it can
    /// be hit.
    @discardableResult
    func selectTab(_ name: String, timeout: TimeInterval = 3) -> Bool {
        let tabBarButton = tabBars.buttons[name]
        if tabBarButton.waitForExistence(timeout: timeout) {
            guard waitUntilHittable(tabBarButton, timeout: timeout) else { return false }
            tabBarButton.tap()
            return true
        }
        let button = buttons[name].firstMatch
        if button.waitForExistence(timeout: timeout) {
            guard waitUntilHittable(button, timeout: timeout) else { return false }
            button.tap()
            return true
        }
        return false
    }

    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        if element.isHittable { return true }
        let hittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: element
        )
        return XCTWaiter.wait(for: [hittable], timeout: timeout) == .completed
    }
}
