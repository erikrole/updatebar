import XCTest
@testable import UpdateBar

/// Tweaks' menu bar rule, read from a throwaway suite: never the real com.erole.Tweaks domain.
@MainActor
final class MenuBarRuleTests: XCTestCase {
    private var suite = ""
    private let key = "menuBarRefresh"

    override func setUp() async throws {
        suite = "com.erole.UpdateBarTests.menuBarRule.\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    func testOffOrMissingKeepsTheItem() {
        let rule = MenuBarRule(key: key, suiteName: suite, observe: false)
        XCTAssertFalse(rule.isConditional)
        XCTAssertTrue(rule.shouldShow(hasWork: false))
    }

    func testOnShowsOnlyWithUpdatesOrWhenRevealed() throws {
        try XCTUnwrap(UserDefaults(suiteName: suite)).set(true, forKey: key)
        let rule = MenuBarRule(key: key, suiteName: suite, observe: false)
        XCTAssertTrue(rule.isConditional)
        XCTAssertFalse(rule.shouldShow(hasWork: false))
        XCTAssertTrue(rule.shouldShow(hasWork: true))
        rule.revealed = true
        XCTAssertTrue(rule.shouldShow(hasWork: false))
    }

    func testReloadPicksUpAChange() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let rule = MenuBarRule(key: key, suiteName: suite, observe: false)
        defaults.set(true, forKey: key)
        rule.reload()
        XCTAssertTrue(rule.isConditional)
        defaults.set(false, forKey: key)
        rule.reload()
        XCTAssertFalse(rule.isConditional)
    }

    func testItemStaysForUpdatesInstallsAndAnOpenPopover() {
        XCTAssertFalse(AppDelegate.statusItemHasWork(pendingCount: 0, installing: false, popoverShown: false))
        XCTAssertTrue(AppDelegate.statusItemHasWork(pendingCount: 2, installing: false, popoverShown: false))
        XCTAssertTrue(AppDelegate.statusItemHasWork(pendingCount: 0, installing: true, popoverShown: false))
        XCTAssertTrue(AppDelegate.statusItemHasWork(pendingCount: 0, installing: false, popoverShown: true))
    }

    func testCutdownsKeyDoesNotApply() throws {
        try XCTUnwrap(UserDefaults(suiteName: suite)).set(true, forKey: "menuBarCutdown")
        XCTAssertFalse(MenuBarRule(key: key, suiteName: suite, observe: false).isConditional)
    }
}
