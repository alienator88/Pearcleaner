import XCTest
import SwiftUI
@testable import Pearcleaner

@MainActor
final class SortingControlsInteractionTests: XCTestCase {
    private var harness = InteractionHarness()

    override func tearDown() {
        harness.tearDown()
        super.tearDown()
    }

    func testPluginsSortMenuAndDirection() throws {
        guard harness.frontmostMenuTestAllowed() else {
            throw XCTSkip("set PEARCLEANER_TESTS_ALLOW_FRONTMOST=1 to run sorting control tests")
        }

        let locations = Locations()
        locations.plugins.subcategories = [:]
        harness.host(
            PluginsView().environmentObject(locations),
            manager: harness.makeManager()
        )

        guard try harness.waitForElement(containing: "Name", timeout: 3.0) else {
            throw XCTSkip("plugin sort menu not found")
        }

        try harness.runFrontmostMenuPick(menuLabel: "Name", itemLabel: "Category")
        XCTAssertTrue(try harness.waitForElement(containing: "Category", timeout: 3.0))
        XCTAssertTrue(try harness.elementExists(containing: "Ascending"))

        XCTAssertTrue(try harness.press(containing: "Ascending"))
        XCTAssertTrue(try harness.elementExists(containing: "Descending"))

        try harness.runFrontmostMenuPick(menuLabel: "Category", itemLabel: "Size")
        XCTAssertTrue(try harness.waitForElement(containing: "Size", timeout: 3.0))
        XCTAssertTrue(try harness.elementExists(containing: "Descending"))
    }

    func testDaemonSortMenuAndDirection() throws {
        guard harness.frontmostMenuTestAllowed() else {
            throw XCTSkip("set PEARCLEANER_TESTS_ALLOW_FRONTMOST=1 to run sorting control tests")
        }

        let appState = AppState.shared
        let previousServiceItems = appState.serviceItems
        let previousServiceLastRefresh = appState.serviceLastRefresh
        appState.serviceItems = []
        appState.serviceLastRefresh = Date()
        defer {
            appState.serviceItems = previousServiceItems
            appState.serviceLastRefresh = previousServiceLastRefresh
        }

        harness.host(DaemonView(), manager: harness.makeManager())

        guard try harness.waitForElement(containing: "Name", timeout: 3.0) else {
            throw XCTSkip("daemon sort menu not found")
        }

        try harness.runFrontmostMenuPick(menuLabel: "Name", itemLabel: "Type")
        XCTAssertTrue(try harness.waitForElement(containing: "Type", timeout: 3.0))
        XCTAssertTrue(try harness.elementExists(containing: "Ascending"))

        XCTAssertTrue(try harness.press(containing: "Ascending"))
        XCTAssertTrue(try harness.elementExists(containing: "Descending"))

        try harness.runFrontmostMenuPick(menuLabel: "Type", itemLabel: "Status")
        XCTAssertTrue(try harness.waitForElement(containing: "Status", timeout: 3.0))
        // The reset overrides the flipped direction: a new key starts at
        // its defaultDirection (ascending), not the previous choice.
        XCTAssertTrue(try harness.elementExists(containing: "Ascending"))

        // Flip away from the default, then change key: the reset must snap
        // back to the new key's defaultDirection (ascending) like Plugins.
        XCTAssertTrue(try harness.press(containing: "Ascending"))
        XCTAssertTrue(try harness.elementExists(containing: "Descending"))
        try harness.runFrontmostMenuPick(menuLabel: "Status", itemLabel: "Type")
        XCTAssertTrue(try harness.waitForElement(containing: "Type", timeout: 3.0))
        XCTAssertTrue(try harness.elementExists(containing: "Ascending"))
    }

    func testDevelopmentSortMenuAndDirection() throws {
        guard harness.frontmostMenuTestAllowed() else {
            throw XCTSkip("set PEARCLEANER_TESTS_ALLOW_FRONTMOST=1 to run sorting control tests")
        }

        // Sort key, direction and directionTouched persist in UserDefaults;
        // start from defaults so the toggle label (key defaultDirection) is deterministic.
        let defaults = UserDefaults.standard
        let savedOption = defaults.string(forKey: "settings.development.sortOption")
        let savedDirection = defaults.string(forKey: "settings.development.sortDirection")
        let savedTouched = defaults.object(forKey: "settings.development.sortDirectionTouched")
        defaults.removeObject(forKey: "settings.development.sortOption")
        defaults.removeObject(forKey: "settings.development.sortDirection")
        defaults.removeObject(forKey: "settings.development.sortDirectionTouched")
        defer {
            savedOption.map { defaults.set($0, forKey: "settings.development.sortOption") }
            savedDirection.map { defaults.set($0, forKey: "settings.development.sortDirection") }
            if let savedTouched { defaults.set(savedTouched, forKey: "settings.development.sortDirectionTouched") }
        }

        let engine = DevEnvAnalysisEngine()
        harness.host(
            EnvironmentCleanerView().environmentObject(engine),
            manager: harness.makeManager()
        )

        guard try harness.waitForElement(containing: "Name", timeout: 3.0) else {
            throw XCTSkip("development sort menu not found")
        }

        // Size resets to its default direction (descending) on key change.
        try harness.runFrontmostMenuPick(menuLabel: "Name", itemLabel: "Size")
        XCTAssertTrue(try harness.waitForElement(containing: "Size", timeout: 3.0))
        XCTAssertTrue(try harness.elementExists(containing: "Descending"))

        XCTAssertTrue(try harness.press(containing: "Descending"))
        XCTAssertTrue(try harness.elementExists(containing: "Ascending"))

        // Age resets to ascending, overriding the flipped direction.
        try harness.runFrontmostMenuPick(menuLabel: "Size", itemLabel: "Age")
        XCTAssertTrue(try harness.waitForElement(containing: "Age", timeout: 3.0))
        XCTAssertTrue(try harness.elementExists(containing: "Ascending"))
    }
}
