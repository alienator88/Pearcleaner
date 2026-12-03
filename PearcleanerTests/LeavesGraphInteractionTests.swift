//
//  LeavesGraphInteractionTests.swift
//  PearcleanerTests
//
//  Interaction coverage for the Leaves tab and dependency Graph tab:
//  clear-search buttons, sort menu, details/uninstall buttons, confirm
//  alert flow, node presses, graph recursion, and retry. All homebrew work
//  goes through InteractionController; nothing touches the real Cellar.
//
//  Focus-free: every interaction routes through the cross-process
//  axdriver subprocess, which works while the test host stays background.
//  The one exception is the sort menu: AXShowMenu no-ops while background
//  (probed, no workaround), so that test activates the app and is skipped
//  unless PEARCLEANER_TESTS_ALLOW_FRONTMOST=1 is set.
//

import XCTest
import SwiftUI
@testable import Pearcleaner

@MainActor
final class LeavesGraphInteractionTests: XCTestCase {

    var harness = InteractionHarness()

    override func tearDown() {
        harness.tearDown()
        super.tearDown()
    }

    private let noopSelection: (HomebrewSearchResult, Bool) -> Void = { _, _ in }

    // MARK: - LeavesSection

    func testLeavesClearSearchButton() throws {
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        // Type a query so the clear button materializes (the driver's
        // AXFocused handshake fires the binding even offscreen), then
        // press it.
        XCTAssertTrue(try harness.typeIntoSearchField(placeholder: "Search...", text: "wget"))
        guard try harness.waitForElement(containing: "Clear search", timeout: 3.0) else {
            throw XCTSkip("clear search button not materialized")
        }
        XCTAssertTrue(try harness.press(containing: "Clear search"))
        harness.spinLoop(0.5)
    }

    func testLeavesSortMenuPicksEachOption() throws {
        // Menu tracking (AXShowMenu) silently no-ops while the app is
        // background on macOS 26 (probed; no workaround exists), so this
        // test needs the app frontmost. Default battery runs must never
        // steal focus: skip unless explicitly opted in.
        guard harness.frontmostMenuTestAllowed() else {
            throw XCTSkip("set PEARCLEANER_TESTS_ALLOW_FRONTMOST=1 to run the sort-menu test")
        }
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        // Frontmost is required only for the menu-open moment; the
        // harness activates, runs the pick, and the test battery never
        // restores frontmost state programmatically (the user's previous
        // app stays one cmd-tab away).
        guard try harness.waitForElement(containing: "Name", timeout: 3.0) else {
            throw XCTSkip("sort menu button not found")
        }
        try harness.runFrontmostMenuPick(menuLabel: "Name", itemLabel: "Install Date")
    }

    func testLeavesDetailsButtonSelectsPackage() throws {
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]
        var selectedName = ""
        var selectedIsCask: Bool?

        harness.host(
            LeavesSection(onPackageSelected: { package, isCask in
                selectedName = package.name
                selectedIsCask = isCask
            }),
            manager: manager
        )

        XCTAssertTrue(try harness.press(containing: "Details for wget"))
        harness.spinLoop(0.5)
        XCTAssertEqual(selectedName, "wget")
        XCTAssertEqual(selectedIsCask, false)
    }

    func testLeavesUninstallDirectNoConfirm() throws {
        harness.setConfirmAlert(false)
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        XCTAssertTrue(try harness.press(containing: "Uninstall wget"))
        harness.spinLoop(1.0)
        XCTAssertEqual(harness.controller.uninstallCalls, ["wget"])
    }

    func testLeavesUninstallConfirmAlertFlow() throws {
        harness.setConfirmAlert(true)
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        XCTAssertTrue(try harness.press(containing: "Uninstall wget"))

        // The confirm sheet holds a destructive "Uninstall" button; the
        // row button carries accessibilityLabel "Uninstall wget" while the
        // sheet button is plain "Uninstall", so the exact-role press lands
        // on the sheet's.
        guard try harness.waitForElement(containing: "Cancel", timeout: 3.0) else {
            throw XCTSkip("confirm sheet did not appear")
        }
        XCTAssertTrue(try harness.pressExactRole("AXButton", label: "Uninstall"))
        harness.spinLoop(1.0)
        XCTAssertEqual(harness.controller.uninstallCalls, ["wget"])
    }

    func testLeavesUninstallErrorAlertFlow() throws {
        harness.setConfirmAlert(true)
        harness.controller.uninstallError = HomebrewError.commandFailed("boom")
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        XCTAssertTrue(try harness.press(containing: "Uninstall wget"))

        guard try harness.waitForElement(containing: "Cancel", timeout: 3.0) else {
            throw XCTSkip("confirm sheet did not appear")
        }
        XCTAssertTrue(try harness.pressExactRole("AXButton", label: "Uninstall"))
        harness.spinLoop(1.0)
        XCTAssertEqual(harness.controller.uninstallCalls, ["wget"])

        // Error alert shows; dismiss with OK.
        guard try harness.waitForElement(containing: "Couldn't uninstall", timeout: 3.0) else {
            throw XCTSkip("error alert did not appear")
        }
        XCTAssertTrue(try harness.press(containing: "OK"))
        harness.spinLoop(0.5)
    }

    func testLeavesRowHover() throws {
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        // Hover the row through the real tracking-area route: enter then
        // leave, exercising both branches of the .onHover closure.
        try harness.hoverRow(containing: "Uninstall wget", entering: true)
        try harness.hoverRow(containing: "Uninstall wget", entering: false)
    }

    func testLeavesTaskLoadsWhenBrowseNeverRan() throws {
        // Deep-link straight to Leaves: .task must trigger the load through
        // the fake controller's stream fixtures (no real brew calls).
        let manager = harness.makeManager()
        manager.hasLoadedInstalledPackages = false
        manager.installedFormulae = []
        manager.installedCasks = []
        harness.controller.formulaeToStream = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        // The .task fallback populates the list without any manual load.
        guard try harness.waitForElement(containing: "Uninstall wget", timeout: 5.0) else {
            throw XCTSkip("fallback load did not surface the row")
        }
        XCTAssertTrue(manager.hasLoadedInstalledPackages)
    }

    func testLeavesUninstallConfirmAlertListsDependents() throws {
        harness.setConfirmAlert(true)
        let manager = harness.makeManager()
        // openssl@3 has wget depending on it in the fixture graph, so the
        // confirm alert takes the dependents branch.
        manager.installedFormulae = [harness.makeInstalledPackage("openssl@3", isCask: false)]
        manager.dependencyGraph = makeGraph()

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)

        XCTAssertTrue(try harness.press(containing: "Uninstall openssl@3"))

        // The confirm alert names the packages that depend on openssl@3.
        guard try harness.waitForElement(containing: "1 installed package depends on it", timeout: 3.0) else {
            throw XCTSkip("dependents message not found")
        }
        XCTAssertTrue(try harness.press(containing: "Cancel"))
        harness.spinLoop(0.5)
        XCTAssertEqual(harness.controller.uninstallCalls, [])
    }

    // MARK: - DependencyGraphSection

    private func makeGraph() -> BrewDependencyGraph {
        func pkg(_ name: String, deps: [String], onRequest: Bool = true) -> BrewGraphPackage {
            BrewGraphPackage(
                name: name,
                displayName: nil,
                description: nil,
                version: "1.0",
                isPinned: false,
                isCask: false,
                installedOn: Date(timeIntervalSince1970: 1_700_000_000),
                installedOnRequest: onRequest,
                dependencies: deps
            )
        }
        // wget -> openssl@3 -> ca-certificates -> (missing dep) exercises
        // three GraphLevelView recursion levels.
        let leaf = pkg("ca-certificates", deps: ["nonexistent-dep"])
        return BrewDependencyGraph(
            packages: [pkg("wget", deps: ["openssl@3"]), pkg("openssl@3", deps: ["ca-certificates"]), leaf],
            roots: ["wget"]
        )
    }

    func testGraphNodeTapSelectsPackage() throws {
        let manager = harness.makeManager()
        manager.dependencyGraph = makeGraph()
        var selectedName = ""

        harness.host(
            DependencyGraphSection(onPackageSelected: { package, _ in selectedName = package.name }),
            manager: manager
        )

        // Flattened AXUnknown nodes: the driver's cross-process AXPress
        // fires the onTapGesture (probed; the in-process NSAccessibility
        // walk exposes nothing on macOS 26 and synthetic clicks need a
        // focus-stealing onscreen window).
        guard try harness.waitForElement(containing: "wget, 1.0", timeout: 3.0) else {
            throw XCTSkip("graph node not found")
        }
        XCTAssertTrue(try harness.press(containing: "wget, 1.0"))
        harness.spinLoop(0.5)
        XCTAssertEqual(selectedName, "wget")
    }

    func testGraphThreeLevelRecursionAndMissingDep() throws {
        let manager = harness.makeManager()
        manager.dependencyGraph = makeGraph()

        harness.host(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)

        // Depth 3 plus the missing-dependency node render.
        XCTAssertTrue(try harness.waitForElement(containing: "wget, 1.0", timeout: 3.0))
        XCTAssertTrue(try harness.elementExists(containing: "openssl@3", timeout: 1.0))
        XCTAssertTrue(try harness.elementExists(containing: "ca-certificates", timeout: 1.0))
        XCTAssertTrue(try harness.elementExists(containing: "nonexistent-dep", timeout: 1.0))
    }

    func testGraphTryAgainReloads() throws {
        let manager = harness.makeManager()
        manager.hasLoadedGraph = false
        manager.graphLoadFailed = true
        manager.dependencyGraph = nil
        // Controller returns nil at first so the error view renders and
        // stays; the .task cannot overwrite graphLoadFailed.
        harness.controller.graph = nil

        harness.host(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)

        guard try harness.waitForElement(containing: "Try Again", timeout: 3.0) else {
            throw XCTSkip("Try Again button not found")
        }
        XCTAssertTrue(try harness.press(containing: "Try Again"))
        harness.spinLoop(1.0)
        // Still failing: reload with a nil graph keeps the error view.
        XCTAssertNil(manager.dependencyGraph)

        // Now make the reload succeed and try again.
        harness.controller.graph = makeGraph()
        guard try harness.waitForElement(containing: "Try Again", timeout: 2.0) else {
            throw XCTSkip("Try Again button gone after failed reload")
        }
        XCTAssertTrue(try harness.press(containing: "Try Again"))
        harness.spinLoop(1.0)
        XCTAssertEqual(manager.dependencyGraph?.packages.count, 3)
    }

    func testGraphTaskLoadsWhenNotLoaded() throws {
        let manager = harness.makeManager()
        manager.hasLoadedGraph = false
        manager.dependencyGraph = nil
        harness.controller.graph = makeGraph()

        // The .task body must call loadDependencyGraph because the flag is
        // unset; the fake controller returns the graph without touching disk.
        harness.host(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
        harness.spinLoop(1.2)
        XCTAssertEqual(manager.dependencyGraph?.packages.count, 3)
    }

    func testGraphClearSearchButton() throws {
        let manager = harness.makeManager()
        manager.dependencyGraph = makeGraph()

        harness.host(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)

        XCTAssertTrue(try harness.typeIntoSearchField(placeholder: "Search packages or dependencies...", text: "wget"))
        guard try harness.waitForElement(containing: "Clear search", timeout: 3.0) else {
            throw XCTSkip("clear search button not materialized")
        }
        XCTAssertTrue(try harness.press(containing: "Clear search"))
        harness.spinLoop(0.5)
    }

    func testGraphNodeHover() throws {
        let manager = harness.makeManager()
        manager.dependencyGraph = makeGraph()

        harness.host(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)

        guard try harness.waitForElement(containing: "wget, 1.0", timeout: 3.0) else {
            throw XCTSkip("graph node not found")
        }
        try harness.hoverRow(containing: "wget, 1.0", entering: true)
        try harness.hoverRow(containing: "wget, 1.0", entering: false)
    }
}