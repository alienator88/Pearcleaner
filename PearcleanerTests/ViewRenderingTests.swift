//
//  ViewRenderingTests.swift
//  PearcleanerTests
//
//  Renders the Homebrew feature views offscreen so their SwiftUI bodies and
//  task blocks execute under test coverage. Each test drives one state branch
//  or section selection; assertions are secondary, execution is the point.
//

import XCTest
import SwiftUI
@testable import Pearcleaner

@MainActor
final class ViewRenderingTests: XCTestCase {

    var window: NSWindow?

    override func tearDown() {
        window?.close()
        window = nil
        // AppState is a process-wide singleton; leave sortedApps clean for other suites
        AppState.shared.sortedApps = []
        super.tearDown()
    }

    /// Host a view offscreen and spin the runloop long enough for SwiftUI to
    /// evaluate bodies and fire .task blocks.
    func render<V: View>(_ view: V, manager: HomebrewManager, for seconds: TimeInterval = 0.6) {
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingController(
            rootView: view
                .frame(minWidth: 1000, minHeight: 700)
                .environmentObject(manager)
                .environmentObject(AppState.shared)
        )
        window.contentViewController = host
        // The window stays offscreen; SwiftUI still lays out and runs tasks
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()

        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        window.close()
    }

    private func makeManager() -> HomebrewManager {
        let manager = HomebrewManager()
        manager.hasLoadedInstalledPackages = true
        manager.hasLoadedGraph = true
        return manager
    }

    private func makeInstalledPackage(
        _ name: String,
        isCask: Bool,
        version: String = "1.0",
        installedOn: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        size: String? = "12 MB",
        sizeBytes: Int64? = 12_000_000,
        tap: String? = "homebrew/core",
        description: String? = "A test package",
        installedOnRequest: Bool = true
    ) -> InstalledPackage {
        var pkg = InstalledPackage(
            name: name,
            displayName: isCask ? "Test App" : nil,
            description: description,
            version: version,
            isCask: isCask,
            isPinned: false,
            tap: tap,
            tapRbPath: nil,
            installedOnRequest: installedOnRequest,
            installedOn: installedOn
        )
        pkg.size = size
        pkg.sizeBytes = sizeBytes
        return pkg
    }

    private func makeGraphPackage(
        _ name: String,
        dependencies: [String] = [],
        version: String? = "2.0",
        isPinned: Bool = false,
        installedOn: Date? = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> BrewGraphPackage {
        BrewGraphPackage(
            name: name,
            displayName: nil,
            description: "graph package",
            version: version,
            isPinned: isPinned,
            isCask: false,
            installedOn: installedOn,
            installedOnRequest: true,
            dependencies: dependencies
        )
    }

    private func makeGraph() -> BrewDependencyGraph {
        let root = makeGraphPackage("wget", dependencies: ["openssl@3", "missing-dep"], isPinned: true)
        let dep = makeGraphPackage("openssl@3", dependencies: [], version: nil, installedOn: nil)
        let caskRoot = BrewGraphPackage(
            name: "vlc", displayName: "VLC", description: nil, version: "3.0",
            isPinned: false, isCask: true,
            installedOn: Date(timeIntervalSince1970: 1_700_000_000),
            installedOnRequest: true, dependencies: []
        )
        return BrewDependencyGraph(packages: [root, dep, caskRoot], roots: ["wget", "vlc"])
    }

    private let noopSelection: (HomebrewSearchResult, Bool) -> Void = { _, _ in }

    // MARK: - LeavesSection

    func testRenderLeavesSectionContent() {
        let manager = makeManager()
        manager.installedFormulae = [
            makeInstalledPackage("wget", isCask: false),
            makeInstalledPackage("openssl", isCask: false, size: nil, sizeBytes: nil, installedOnRequest: false)
        ]
        manager.installedCasks = [makeInstalledPackage("vlc", isCask: true, tap: "user/tap")]
        // A cask with a matching sortedApps entry exercises the app-icon branch
        AppState.shared.sortedApps = [makeAppInfo(cask: "vlc", appName: "VLC")]

        render(LeavesSection(onPackageSelected: noopSelection), manager: manager)
        // Second pass with a different sort option covers the sort menu default path
        render(LeavesSection(onPackageSelected: noopSelection, sortOption: .date), manager: manager)
    }

    func testRenderLeavesSectionEmptyState() {
        let manager = makeManager()
        manager.installedFormulae = []
        manager.installedCasks = []

        render(LeavesSection(onPackageSelected: noopSelection), manager: manager)
    }

    func testRenderLeavesSectionNoResultsState() {
        // Only dependency formulae installed: no leaves, non-empty lists
        let manager = makeManager()
        manager.installedFormulae = [makeInstalledPackage("openssl", isCask: false, installedOnRequest: false)]
        manager.installedCasks = []

        render(LeavesSection(onPackageSelected: noopSelection), manager: manager)
    }

    func testRenderLeavesSectionLoadingState() {
        let manager = makeManager()
        manager.isLoadingPackages = true

        render(LeavesSection(onPackageSelected: noopSelection), manager: manager)
        manager.isLoadingPackages = false
    }

    func testRenderLeavesSectionOutdatedFilter() {
        let manager = makeManager()
        manager.installedFormulae = [makeInstalledPackage("wget", isCask: false)]
        manager.installedCasks = []
        manager.outdatedPackagesMap["wget"] = OutdatedVersionInfo(installed: "1.0", available: "2.0")

        render(LeavesSection(onPackageSelected: noopSelection, filter: .outdated), manager: manager)
        render(LeavesSection(onPackageSelected: noopSelection, filter: .formulae), manager: manager)
        render(LeavesSection(onPackageSelected: noopSelection, filter: .casks), manager: manager)
    }

    // MARK: - DependencyGraphSection

    func testRenderGraphSectionContent() {
        let manager = makeManager()
        manager.dependencyGraph = makeGraph()

        render(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
        render(DependencyGraphSection(onPackageSelected: noopSelection, showOnlyLeaves: false), manager: manager)
    }

    func testRenderGraphSectionLoadingState() {
        let manager = makeManager()
        manager.isLoadingGraph = true

        render(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
        manager.isLoadingGraph = false
    }

    func testRenderGraphSectionErrorState() {
        let manager = makeManager()
        manager.graphLoadFailed = true

        render(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
        manager.graphLoadFailed = false
    }

    func testRenderGraphSectionEmptyState() {
        let manager = makeManager()
        manager.dependencyGraph = BrewDependencyGraph(packages: [], roots: [])

        render(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
    }

    func testRenderGraphSectionNoResultsState() {
        // Graph has packages but no roots pass the filter
        let manager = makeManager()
        let dep = makeGraphPackage("openssl@3", dependencies: [], installedOn: nil)
        let root = makeGraphPackage("wget", dependencies: ["openssl@3"])
        let rootPkg = BrewGraphPackage(
            name: root.name, displayName: root.displayName, description: root.description,
            version: root.version, isPinned: root.isPinned, isCask: false,
            installedOn: root.installedOn, installedOnRequest: false, dependencies: root.dependencies
        )
        manager.dependencyGraph = BrewDependencyGraph(packages: [rootPkg, dep], roots: [])

        render(DependencyGraphSection(onPackageSelected: noopSelection), manager: manager)
    }

    // MARK: - HomebrewView

    func testRenderHomebrewViewEachSection() {
        for section in HomebrewViewSection.allCases {
            let manager = makeManager()
            manager.installedFormulae = [makeInstalledPackage("wget", isCask: false)]
            manager.installedCasks = [makeInstalledPackage("vlc", isCask: true)]
            manager.dependencyGraph = makeGraph()
            render(HomebrewView(selectedSection: section), manager: manager, for: 0.3)
        }
    }

    // MARK: - Helpers

    private func makeAppInfo(cask: String, appName: String) -> AppInfo {
        AppInfo(
            id: UUID(),
            path: URL(fileURLWithPath: "/Applications/\(appName).app"),
            bundleIdentifier: "com.example.\(cask)",
            appName: appName,
            appVersion: "1.0",
            appBuildNumber: nil,
            appIcon: NSImage(),
            webApp: false,
            wrapped: false,
            system: false,
            arch: .universal,
            cask: cask,
            steam: false,
            hasSparkle: false,
            isAppStore: false,
            adamID: nil,
            autoUpdates: nil,
            bundleSize: 0,
            lipoSavings: nil,
            fileSize: [:],
            fileIcon: [:],
            creationDate: nil,
            contentChangeDate: nil,
            lastUsedDate: nil,
            dateAdded: nil,
            entitlements: nil,
            teamIdentifier: nil
        )
    }
}