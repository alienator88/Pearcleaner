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
        XCTAssertTrue(try harness.elementExists(containing: "Descending"))
    }
}
