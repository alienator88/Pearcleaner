//
//  GraphEngineTests.swift
//  PearcleanerTests
//
//  Pure logic behind the dependency graph view: root visibility, subtree
//  search, dependency counts, node text and sidebar conversion.
//

import XCTest
@testable import Pearcleaner

final class GraphEngineTests: XCTestCase {

    func makeGraphPackage(
        _ name: String,
        displayName: String? = nil,
        description: String? = nil,
        version: String? = "1.0",
        isPinned: Bool = false,
        isCask: Bool = false,
        installedOn: Date? = nil,
        installedOnRequest: Bool = false,
        dependencies: [String] = []
    ) -> BrewGraphPackage {
        BrewGraphPackage(
            name: name,
            displayName: displayName,
            description: description,
            version: version,
            isPinned: isPinned,
            isCask: isCask,
            installedOn: installedOn,
            installedOnRequest: installedOnRequest,
            dependencies: dependencies
        )
    }

    // wget -> [openssl@3 -> [ca-certificates], libidn2]
    func makeGraph() -> BrewDependencyGraph {
        let ca = makeGraphPackage("ca-certificates", installedOnRequest: false)
        let openssl = makeGraphPackage("openssl@3", installedOnRequest: false, dependencies: ["ca-certificates"])
        let libidn2 = makeGraphPackage("libidn2", installedOnRequest: false)
        let wget = makeGraphPackage("wget", installedOnRequest: true, dependencies: ["openssl@3", "libidn2"])
        let vlc = makeGraphPackage("vlc", displayName: "VLC", isCask: true, installedOnRequest: true)
        return BrewDependencyGraph(packages: [wget, openssl, libidn2, ca, vlc], roots: ["wget", "vlc"])
    }

    // MARK: - visibleRoots

    func testVisibleRootsNoQueryAllRoots() {
        let graph = makeGraph()
        let roots = GraphEngine.visibleRoots(in: graph, query: "", showOnlyLeaves: true)
        XCTAssertEqual(roots.map(\.name), ["wget", "vlc"])
    }

    func testVisibleRootsSkipsRootMissingFromPackages() {
        let graph = makeGraph()
        var roots = graph.roots
        roots.append("ghost")
        let broken = BrewDependencyGraph(packages: graph.packages, roots: roots)

        let result = GraphEngine.visibleRoots(in: broken, query: "", showOnlyLeaves: false)
        XCTAssertEqual(result.map(\.name), ["wget", "vlc"])
    }

    func testVisibleRootsShowOnlyLeavesHidesNonRequestedFormulae() {
        var graph = makeGraph()
        graph = BrewDependencyGraph(
            packages: graph.packages + [makeGraphPackage("hidden", installedOnRequest: false)],
            roots: graph.roots + ["hidden"]
        )

        let visible = GraphEngine.visibleRoots(in: graph, query: "", showOnlyLeaves: true)
        XCTAssertEqual(visible.map(\.name), ["wget", "vlc"])

        let all = GraphEngine.visibleRoots(in: graph, query: "", showOnlyLeaves: false)
        XCTAssertEqual(all.map(\.name), ["wget", "vlc", "hidden"])
    }

    func testVisibleRootsQueryMatchesSubtree() {
        let graph = makeGraph()
        // Query matches a dependency deep in wget's tree, so wget stays visible
        let roots = GraphEngine.visibleRoots(in: graph, query: "ca-cert", showOnlyLeaves: true)
        XCTAssertEqual(roots.map(\.name), ["wget"])
    }

    // MARK: - subtreeMatches

    func testSubtreeMatchesDirectAndDeep() {
        let byName = makeGraph().packageByName
        let wget = byName["wget"]!
        XCTAssertTrue(GraphEngine.subtreeMatches(wget, query: "wget", in: byName))
        XCTAssertTrue(GraphEngine.subtreeMatches(wget, query: "libidn2", in: byName))
        XCTAssertTrue(GraphEngine.subtreeMatches(wget, query: "certificates", in: byName)) // two levels deep
        XCTAssertFalse(GraphEngine.subtreeMatches(wget, query: "nonexistent", in: byName))
    }

    func testSubtreeMatchesMissingDepMatchesRawName() {
        let pkg = makeGraphPackage("tool", installedOnRequest: true, dependencies: ["not-installed"])
        let byName = ["tool": pkg]
        XCTAssertTrue(GraphEngine.subtreeMatches(pkg, query: "installed", in: byName))
        XCTAssertFalse(GraphEngine.subtreeMatches(pkg, query: "other", in: byName))
    }

    // MARK: - matches

    func testMatchesNameLabelAndDescription() {
        let pkg = makeGraphPackage("vlc", displayName: "VLC Media", description: "video player")
        XCTAssertTrue(GraphEngine.matches(pkg, query: ""))
        XCTAssertTrue(GraphEngine.matches(pkg, query: "VLC"))
        XCTAssertTrue(GraphEngine.matches(pkg, query: "video"))
        XCTAssertFalse(GraphEngine.matches(pkg, query: "audio"))
    }

    // MARK: - visibleDepCount

    func testVisibleDepCountCountsDependencyOnlyPackages() {
        let graph = makeGraph()
        // wget depends on openssl@3 (dep), libidn2 (dep), openssl@3 -> ca-certificates (dep): 3
        // vlc has no deps
        XCTAssertEqual(GraphEngine.visibleDepCount(graph, query: "", showOnlyLeaves: true), 3)
    }

    func testVisibleDepCountCasksNotCounted() {
        var packages = makeGraph().packages
        let caskDep = makeGraphPackage("some-cask", isCask: true, installedOnRequest: false)
        packages.append(caskDep)
        let tool = makeGraphPackage("tool", installedOnRequest: true, dependencies: ["some-cask"])
        packages.append(tool)
        let graph = BrewDependencyGraph(packages: packages, roots: ["tool"])

        XCTAssertEqual(GraphEngine.visibleDepCount(graph, query: "", showOnlyLeaves: true), 0)
    }

    // MARK: - transitiveDepCount

    func testTransitiveDepCountCountsAllLevels() {
        let byName = makeGraph().packageByName
        let wget = byName["wget"]!
        // Direct: openssl@3, libidn2. Indirect: ca-certificates. Total: 3
        XCTAssertEqual(GraphEngine.transitiveDepCount(of: wget, in: byName), 3)
    }

    func testTransitiveDepCountCyclesDoNotLoop() {
        let a = makeGraphPackage("a", dependencies: ["b"])
        let b = makeGraphPackage("b", dependencies: ["a"])
        let byName = ["a": a, "b": b]
        // b and a each inserted once; the cycle terminates
        XCTAssertEqual(GraphEngine.transitiveDepCount(of: a, in: byName), 2)
    }

    // MARK: - dependents

    func testDependentsFromGraphAndNilGraph() {
        let graph = makeGraph()
        XCTAssertEqual(GraphEngine.dependents(of: "openssl@3", in: graph), ["wget"])
        XCTAssertEqual(GraphEngine.dependents(of: "wget", in: graph), [])
        XCTAssertEqual(GraphEngine.dependents(of: "openssl@3", in: nil), [])
    }

    // MARK: - isHighlighted

    func testIsHighlighted() {
        let pkg = makeGraphPackage("vlc", displayName: "VLC")
        XCTAssertTrue(GraphEngine.isHighlighted(pkg, query: "vlc"))
        XCTAssertTrue(GraphEngine.isHighlighted(pkg, query: "media" + "vlc" == "x" ? "" : "VLC"))
        XCTAssertFalse(GraphEngine.isHighlighted(pkg, query: ""))
        XCTAssertFalse(GraphEngine.isHighlighted(pkg, query: "chromium"))
    }

    // MARK: - node text

    func testHelpTextParts() {
        let byName = makeGraph().packageByName
        let wget = byName["wget"]!
        let text = GraphEngine.helpText(for: wget, in: byName)
        XCTAssertTrue(text.contains("wget"))
        XCTAssertTrue(text.contains("version 1.0"))
        XCTAssertTrue(text.contains("installed by hand"))
        XCTAssertTrue(text.contains("2 direct, 3 total dependencies"))
    }

    func testHelpTextDependencyFreePackage() {
        let pkg = makeGraphPackage("solo", installedOnRequest: false)
        let text = GraphEngine.helpText(for: pkg, in: [:])
        XCTAssertTrue(text.contains("pulled in as a dependency"))
        XCTAssertFalse(text.contains("dependencies"))
    }

    func testAccessibilityTextParts() {
        let pkg = makeGraphPackage(
            "vlc", displayName: "VLC", version: "3.0.20",
            installedOn: Date(timeIntervalSince1970: 1_700_000_000), installedOnRequest: true
        )
        let text = GraphEngine.accessibilityText(for: pkg)
        XCTAssertTrue(text.contains("VLC, 3.0.20, installed"))
        XCTAssertTrue(text.contains("installed by hand"))
    }

    // MARK: - convertToSearchResult

    func testConvertToSearchResultCarriesFields() {
        let pkg = makeGraphPackage("wget", description: "retriever", installedOnRequest: true)
        let result = GraphEngine.convertToSearchResult(pkg)
        XCTAssertEqual(result.name, "wget")
        XCTAssertEqual(result.description, "retriever")
        XCTAssertEqual(result.version, "1.0")
        XCTAssertFalse(result.isDeprecated)
    }
}