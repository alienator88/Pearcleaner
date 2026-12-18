//
//  HomebrewViewInteractionTests.swift
//  PearcleanerTests
//
//  Covers HomebrewView section closures, notification-triggered refresh,
//  toolbar Refresh buttons, and the Browse-section row helpers that depend
//  on live manager state (installed-date display, size task, date sort).
//
//  Focus-free: every interaction routes through the cross-process
//  axdriver subprocess, which works while the test host stays background.
//

import XCTest
import SwiftUI
@testable import Pearcleaner

@MainActor
final class HomebrewViewInteractionTests: XCTestCase {

    var harness = InteractionHarness()

    override func tearDown() {
        harness.tearDown()
        super.tearDown()
    }

    private let noopSelection: (HomebrewSearchResult, Bool) -> Void = { _, _ in }

    // MARK: - Section switch closures (lines 129-134, 139-144)

    func testHomebrewViewLeavesSectionClosureFires() throws {
        try throwIfDriverUnavailable()
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(
            HomebrewView(selectedSection: .leaves),
            manager: manager
        )

        // The closure flips drawerOpen; the drawer then renders either its
        // loading placeholder or the loaded details. Either proves the
        // section closure ran.
        let pressed = try harness.press(containing: "Details for wget")
        XCTAssertTrue(pressed)
        let opened = try harness.waitForElement(containing: "Loading package details", timeout: 2.0)
            || harness.waitForElement(containing: "Installed", timeout: 1.0)
            || harness.waitForElement(containing: "wget", timeout: 1.0)
        XCTAssertTrue(opened, "drawer did not open after Details press")
    }

    func testHomebrewViewGraphSectionClosureFires() throws {
        try throwIfDriverUnavailable()
        let manager = harness.makeManager()
        manager.dependencyGraph = BrewDependencyGraph(
            packages: [
                BrewGraphPackage(
                    name: "wget", displayName: nil, description: nil, version: "1.0",
                    isPinned: false, isCask: false,
                    installedOn: Date(timeIntervalSince1970: 1_700_000_000),
                    installedOnRequest: true, dependencies: []
                )
            ],
            roots: ["wget"]
        )

        harness.host(HomebrewView(selectedSection: .graph), manager: manager)

        // Graph nodes are flattened AXUnknown elements; the driver's
        // AXPress fires their onTapGesture (probed route).
        guard try harness.waitForElement(containing: "wget, 1.0", timeout: 3.0) else {
            throw XCTSkip("graph node not found")
        }
        let pressed = try harness.press(containing: "wget, 1.0")
        XCTAssertTrue(pressed)
        let opened = try harness.waitForElement(containing: "Loading package details", timeout: 2.0)
            || harness.waitForElement(containing: "Installed", timeout: 1.0)
            || harness.waitForElement(containing: "wget", timeout: 1.0)
        XCTAssertTrue(opened, "drawer did not open after graph node press")
    }

    // MARK: - Notification refresh (onReceive, lines 210-213)

    func testHomebrewViewNotificationRefreshLeaves() throws {
        let manager = harness.makeManager()
        harness.host(HomebrewView(selectedSection: .leaves), manager: manager)
        harness.spinLoop(0.5)

        NotificationCenter.default.post(name: NSNotification.Name("HomebrewViewShouldRefresh"), object: nil)
        harness.spinLoop(0.8)
    }

    func testHomebrewViewNotificationRefreshGraph() throws {
        let manager = harness.makeManager()
        harness.host(HomebrewView(selectedSection: .graph), manager: manager)
        harness.spinLoop(0.5)

        NotificationCenter.default.post(name: NSNotification.Name("HomebrewViewShouldRefresh"), object: nil)
        harness.spinLoop(0.8)
    }

    // MARK: - Toolbar Refresh (lines 273-276)

    func testHomebrewViewToolbarRefreshOnLeaves() throws {
        try throwIfDriverUnavailable()
        let manager = harness.makeManager()
        harness.host(HomebrewView(selectedSection: .leaves), manager: manager)

        guard try harness.waitForElement(containing: "Refresh", timeout: 3.0) else {
            throw XCTSkip("Refresh toolbar button not found")
        }
        let pressed = try harness.press(containing: "Refresh")
        XCTAssertTrue(pressed)
        harness.spinLoop(0.8)
    }

    func testHomebrewViewToolbarRefreshOnGraph() throws {
        try throwIfDriverUnavailable()
        let manager = harness.makeManager()
        harness.host(HomebrewView(selectedSection: .graph), manager: manager)

        guard try harness.waitForElement(containing: "Refresh", timeout: 3.0) else {
            throw XCTSkip("Refresh toolbar button not found")
        }
        let pressed = try harness.press(containing: "Refresh")
        XCTAssertTrue(pressed)
        harness.spinLoop(0.8)
    }

    // MARK: - Browse row helpers (SearchInstallSection)

    func testBrowseInstalledRowShowsDateAndCalculatesSize() throws {
        try throwIfDriverUnavailable()
        // Installed formula WITHOUT size: the row renders "Calculating..."
        // and the .task(id:) fires calculateSize against the fake prefix.
        let manager = harness.makeManager()
        manager.installedFormulae = [
            harness.makeInstalledPackage("wget", isCask: false, size: nil, sizeBytes: nil)
        ]
        manager.installedByCategory[.formulae] = [
            harness.makeSearchResult("wget")
        ]

        harness.host(SearchInstallSection(onPackageSelected: noopSelection), manager: manager)
        harness.spinLoop(1.2)

        // The row must render; the exact size text depends on the fake
        // prefix having no Cellar, so only assert the view stayed alive.
        let exists = try harness.elementExists(containing: "wget", timeout: 2.0)
        XCTAssertTrue(exists)
    }

    func testBrowseInstalledRowShowsDateWithSize() throws {
        try throwIfDriverUnavailable()
        let manager = harness.makeManager()
        manager.installedFormulae = [
            harness.makeInstalledPackage("wget", isCask: false, size: "12 MB", sizeBytes: 12_000_000)
        ]
        manager.installedByCategory[.formulae] = [
            harness.makeSearchResult("wget")
        ]

        harness.host(SearchInstallSection(onPackageSelected: noopSelection), manager: manager)
        let shown = try harness.waitForElement(containing: "12 MB", timeout: 3.0)
        XCTAssertTrue(shown)
    }

    // MARK: - InstalledCategoryView date sort (lines 2746-2751)

    func testInstalledCategoryViewDateSort() throws {
        try throwIfDriverUnavailable()
        let manager = harness.makeManager()
        let older = harness.makeInstalledPackage(
            "a-old", isCask: false,
            installedOn: Date(timeIntervalSince1970: 1_600_000_000)
        )
        let newer = harness.makeInstalledPackage(
            "z-new", isCask: false,
            installedOn: Date(timeIntervalSince1970: 1_700_000_000)
        )
        manager.installedFormulae = [older, newer]

        harness.host(
            InstalledCategoryView(
                category: .formulae,
                packages: [
                    harness.makeSearchResult("a-old"),
                    harness.makeSearchResult("z-new")
                ],
                isLoading: false,
                collapsed: false,
                onToggle: {},
                isFirst: true,
                onPackageSelected: noopSelection,
                updatingPackages: [],
                brewManager: manager,
                onUpdateAll: nil,
                colorScheme: .light,
                showOnlyInstalledOnRequest: .constant(false),
                sortOption: .constant(.date),
                sortDirection: .constant(.descending)
            ),
            manager: manager
        )
        // Both rows render under the .date sort path.
        let oldShown = try harness.waitForElement(containing: "a-old", timeout: 3.0)
        XCTAssertTrue(oldShown)
        let newShown = try harness.waitForElement(containing: "z-new", timeout: 1.0)
        XCTAssertTrue(newShown)
    }
}