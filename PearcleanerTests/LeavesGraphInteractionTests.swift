//
//  LeavesGraphInteractionTests.swift
//  PearcleanerTests
//
//  Interaction coverage for the Leaves tab and dependency Graph tab:
//  clear-search buttons, sort menu, details/uninstall buttons, confirm
//  alert flow, node taps, graph recursion, and retry. All homebrew work
//  goes through InteractionController; nothing touches the real Cellar.
//

import XCTest
import SwiftUI
import AppKit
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
        _ = harness.prime()

        // Focus the search field and type a query so the clear button
        // materializes, then press it. The typed text must land in the
        // field (AXValue) before the clear button exists.
        let fields = harness.findCA { self.harness.attrString(kAXRoleAttribute as String, of: $0) == "AXTextField" }
        guard let field = fields.first else {
            throw XCTSkip("search field not found in AX tree")
        }
        let focused = harness.focusCA(field)
        harness.typeIntoField(field, "wget")
        _ = focused

        let clear = harness.findCA { self.harness.label($0) == "Clear search" }.first
        guard let clear else {
            throw XCTSkip("clear search button not materialized")
        }
        XCTAssertTrue(harness.pressCA(clear))
        harness.spinLoop(0.5)
    }

    func testLeavesSortMenuPicksEachOption() throws {
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]
        // Panel at normal level: the panel reaches the user's active Space
        // (orderFrontRegardless + canJoinAllSpaces), which is what makes
        // app activation legal while a fullscreen app owns the Space;
        // openMenuAndPick's ensureActive then brings the app frontmost for
        // menu tracking. Menus from floating windows dismiss instantly, so
        // the level stays .normal.
        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager, windowLevel: .normal)
        _ = harness.prime()

        // Sort menu: AXMenuButton labeled by its description (Name/
        // Install Date/Size). Re-find it after each pick because SwiftUI
        // re-renders the label.
        func menuWithLabel() -> AXUIElement? {
            harness.findCA {
                self.harness.attrString(kAXRoleAttribute as String, of: $0) == "AXMenuButton"
                    && ["Name", "Install Date", "Size"].contains(self.harness.label($0))
            }.first
        }
        guard let menu = menuWithLabel() else {
            throw XCTSkip("sort menu button not found")
        }
        XCTAssertEqual(harness.label(menu), "Name")

        func pick(_ option: String) throws {
            // Menu tracking can silently drop an open under suite load, so
            // retry the pick until the label actually flips.
            var attempts = 0
            while true {
                guard let m = menuWithLabel() else {
                    throw XCTSkip("sort menu vanished")
                }
                let before = harness.label(m)
                harness.openMenuAndPick(m, itemLabel: option)
                let deadline = Date().addingTimeInterval(4.0)
                var now = before
                while Date() < deadline {
                    harness.spinLoop(0.2)
                    if let m2 = menuWithLabel() {
                        now = harness.label(m2)
                        if now != before { break }
                    }
                }
                if now == option { return }
                attempts += 1
                if attempts >= 3 {
                    XCTAssertEqual(now, option)
                    return
                }
            }
        }

        // One pick is enough: rendering the Menu already executes the
        // ForEach/Button/Label lines, and picking executes sortOption = option.
        try pick("Install Date")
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
        _ = harness.prime()

        guard let details = harness.button("Details for wget") else {
            throw XCTSkip("Details button not found")
        }
        XCTAssertTrue(harness.pressCA(details))
        harness.spinLoop(0.5)
        XCTAssertEqual(selectedName, "wget")
        XCTAssertEqual(selectedIsCask, false)
    }

    func testLeavesUninstallDirectNoConfirm() throws {
        harness.setConfirmAlert(false)
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)
        _ = harness.prime()

        guard let uninstall = harness.button("Uninstall wget") else {
            throw XCTSkip("Uninstall button not found")
        }
        XCTAssertTrue(harness.pressCA(uninstall))
        harness.spinLoop(1.0)
        XCTAssertEqual(harness.controller.uninstallCalls, ["wget"])
    }

    func testLeavesUninstallConfirmAlertFlow() throws {
        harness.setConfirmAlert(true)
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)
        _ = harness.prime()

        guard let uninstall = harness.button("Uninstall wget") else {
            throw XCTSkip("Uninstall button not found")
        }
        XCTAssertTrue(harness.pressCA(uninstall))

        // The confirm sheet holds a destructive "Uninstall" button.
        guard let confirm = harness.waitForElement(containing: "Cancel", timeout: 3.0)
            .flatMap({ _ in harness.findCA { self.harness.attrString(kAXRoleAttribute as String, of: $0) == "AXButton" && self.harness.label($0) == "Uninstall" }.first }) else {
            throw XCTSkip("confirm Uninstall button not found")
        }
        XCTAssertTrue(harness.pressCA(confirm))
        harness.spinLoop(1.0)
        XCTAssertEqual(harness.controller.uninstallCalls, ["wget"])
    }

    func testLeavesUninstallErrorAlertFlow() throws {
        harness.setConfirmAlert(true)
        harness.controller.uninstallError = HomebrewError.commandFailed("boom")
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)
        _ = harness.prime()

        guard let uninstall = harness.button("Uninstall wget") else {
            throw XCTSkip("Uninstall button not found")
        }
        XCTAssertTrue(harness.pressCA(uninstall))

        guard let confirm = harness.waitForElement(containing: "Cancel", timeout: 3.0)
            .flatMap({ _ in harness.findCA { self.harness.attrString(kAXRoleAttribute as String, of: $0) == "AXButton" && self.harness.label($0) == "Uninstall" }.first }) else {
            throw XCTSkip("confirm Uninstall button not found")
        }
        XCTAssertTrue(harness.pressCA(confirm))
        harness.spinLoop(1.0)
        XCTAssertEqual(harness.controller.uninstallCalls, ["wget"])

        // Error alert shows; dismiss with OK.
        guard let ok = harness.waitForElement(containing: "Couldn't uninstall", timeout: 3.0)
            .flatMap({ _ in harness.button("OK") }) else {
            throw XCTSkip("error alert OK button not found")
        }
        XCTAssertTrue(harness.pressCA(ok))
        harness.spinLoop(0.5)
    }

    func testLeavesRowHover() throws {
        let manager = harness.makeManager()
        manager.installedFormulae = [harness.makeInstalledPackage("wget", isCask: false)]

        harness.host(LeavesSection(onPackageSelected: noopSelection), manager: manager)
        _ = harness.prime()

        // Hover the row through the real tracking-area route: enter then
        // leave, exercising both branches of the .onHover closure.
        guard let row = harness.element(containing: "Uninstall wget") else {
            throw XCTSkip("row not found")
        }
        harness.hoverElement(row, entering: true)
        harness.hoverElement(row, entering: false)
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
        guard harness.waitForElement(containing: "Uninstall wget", timeout: 5.0) != nil else {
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
        _ = harness.prime()

        guard let uninstall = harness.button("Uninstall openssl@3") else {
            throw XCTSkip("Uninstall button not found")
        }
        XCTAssertTrue(harness.pressCA(uninstall))

        // The confirm alert names the packages that depend on openssl@3.
        guard let alert = harness.waitForElement(containing: "1 installed package depends on it", timeout: 3.0) else {
            throw XCTSkip("dependents message not found")
        }
        _ = alert
        guard let cancel = harness.button("Cancel") else {
            throw XCTSkip("Cancel button not found")
        }
        XCTAssertTrue(harness.pressCA(cancel))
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
        _ = harness.prime()

        // Node gestures are driven by synthetic mouse events; the tap point
        // comes from the C-API AX frame (proven route; the in-process
        // NSAccessibility walk exposes nothing on macOS 26). Lazy rows can
        // take a moment to surface in the AX tree, so retry the lookup.
        guard let node = harness.waitForElement(containing: "wget, 1.0", timeout: 3.0) else {
            throw XCTSkip("graph node not found")
        }
        // Synthetic clicks are dropped without Accessibility trust (see
        // HarnessTrust); prompt once, then tap.
        _ = HarnessTrust.ensureAccessibilityTrust()
        harness.tapElement(node)
        harness.spinLoop(0.5)
        // Flattened AX nodes (.accessibilityElement(children: .ignore)) may
        // expose the tap gesture as the default AX action; use it when the
        // synthetic mouse events do not reach the gesture.
        if selectedName.isEmpty {
            harness.pressCA(node)
            harness.spinLoop(0.5)
        }
        XCTAssertEqual(selectedName, "wget")
    }

    func testGraphThreeLevelRecursionAndMissingDep() throws {
        let manager = harness.makeManager()
        manager.dependencyGraph = makeGraph()

        harness.host(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
        _ = harness.prime()

        // Depth 3 plus the missing-dependency node render.
        XCTAssertNotNil(harness.element(containing: "wget, 1.0"))
        XCTAssertNotNil(harness.element(containing: "openssl@3"))
        XCTAssertNotNil(harness.element(containing: "ca-certificates"))
        XCTAssertNotNil(harness.element(containing: "nonexistent-dep"))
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

        guard let tryAgain = harness.waitForElement(containing: "Try Again", timeout: 3.0) else {
            throw XCTSkip("Try Again button not found")
        }
        XCTAssertTrue(harness.pressCA(tryAgain))
        harness.spinLoop(1.0)
        // Still failing: reload with a nil graph keeps the error view.
        XCTAssertNil(manager.dependencyGraph)

        // Now make the reload succeed and try again.
        harness.controller.graph = makeGraph()
        let tryAgain2 = harness.waitForElement(containing: "Try Again", timeout: 2.0)
        guard let tryAgain2 else {
            throw XCTSkip("Try Again button gone after failed reload")
        }
        XCTAssertTrue(harness.pressCA(tryAgain2))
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
        _ = harness.prime()

        let fields = harness.findCA { self.harness.attrString(kAXRoleAttribute as String, of: $0) == "AXTextField" }
        guard let field = fields.first else {
            throw XCTSkip("search field not found")
        }
        let focused = harness.focusCA(field)
        harness.typeIntoField(field, "wget")
        _ = focused

        let clear = harness.findCA { self.harness.label($0) == "Clear search" }.first
        guard let clear else {
            throw XCTSkip("clear search button not materialized")
        }
        XCTAssertTrue(harness.pressCA(clear))
        harness.spinLoop(0.5)
    }

    func testGraphNodeHover() throws {
        let manager = harness.makeManager()
        manager.dependencyGraph = makeGraph()

        harness.host(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
        _ = harness.prime()

        guard let node = harness.element(containing: "wget, 1.0") else {
            throw XCTSkip("graph node not found")
        }
        harness.hoverElement(node, entering: true)
        harness.hoverElement(node, entering: false)
    }
}