//
//  ManagerGraphTests.swift
//  PearcleanerTests
//
//  HomebrewManager graph loading state machine and installed-package
//  streaming, driven through an injectable controller with a temp prefix.
//

import XCTest
@testable import Pearcleaner

final class ManagerGraphTests: XCTestCase {

    var prefix: URL!
    var controller: HomebrewController!
    var manager: HomebrewManager!

    @MainActor
    override func setUpWithError() throws {
        prefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("brew-manager-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        controller = HomebrewController(brewPrefix: prefix.path)
        manager = HomebrewManager()
        manager.controller = controller
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: prefix)
    }

    func installFormula(
        _ name: String, version: String, installedOnRequest: Bool,
        installedAt: Double? = nil
    ) throws {
        let keg = prefix.appendingPathComponent("Cellar/\(name)/\(version)", isDirectory: true)
        try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)
        var receipt: [String: Any] = ["installed_on_request": installedOnRequest]
        if let installedAt = installedAt { receipt["time"] = installedAt }
        let data = try JSONSerialization.data(withJSONObject: receipt)
        try data.write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))
    }

    // MARK: - loadDependencyGraph

    @MainActor
    func testLoadDependencyGraphSuccessAndCache() async throws {
        try installFormula("wget", version: "1.0", installedOnRequest: true, installedAt: 1_700_000_000)

        await manager.loadDependencyGraph()
        XCTAssertFalse(manager.isLoadingGraph)
        XCTAssertFalse(manager.graphLoadFailed)
        XCTAssertNotNil(manager.dependencyGraph)
        XCTAssertTrue(manager.hasLoadedGraph)
        XCTAssertEqual(manager.dependencyGraph?.roots, ["wget"])

        // Second call without force is cached: no reload, state untouched
        manager.dependencyGraph = nil
        await manager.loadDependencyGraph()
        XCTAssertNil(manager.dependencyGraph, "cached call must not reload")
    }

    @MainActor
    func testLoadDependencyGraphForceRefresh() async throws {
        try installFormula("wget", version: "1.0", installedOnRequest: true)

        await manager.loadDependencyGraph()
        XCTAssertNotNil(manager.dependencyGraph)

        manager.dependencyGraph = nil
        await manager.loadDependencyGraph(forceRefresh: true)
        XCTAssertNotNil(manager.dependencyGraph, "force refresh must reload")
    }

    @MainActor
    func testLoadDependencyGraphFailureSetsFlag() async throws {
        // No Cellar at all: controller returns nil
        await manager.loadDependencyGraph()
        XCTAssertFalse(manager.isLoadingGraph)
        XCTAssertTrue(manager.graphLoadFailed)
        XCTAssertNil(manager.dependencyGraph)
        XCTAssertTrue(manager.hasLoadedGraph)
    }

    // MARK: - loadInstalledPackages

    @MainActor
    func testLoadInstalledPackagesPopulatesDatesAndRequestFlags() async throws {
        try installFormula("wget", version: "1.0", installedOnRequest: true, installedAt: 1_700_000_000)
        try installFormula("openssl", version: "3.0", installedOnRequest: false)

        await manager.loadInstalledPackages()

        XCTAssertTrue(manager.hasLoadedInstalledPackages)
        XCTAssertEqual(manager.installedFormulae.count, 2)
        let wget = manager.installedFormulae.first { $0.name == "wget" }
        XCTAssertEqual(wget?.installedOn, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertNotNil(wget?.formattedInstalledDate)
        let openssl = manager.installedFormulae.first { $0.name == "openssl" }
        XCTAssertFalse(openssl!.installedOnRequest)
    }

    @MainActor
    func testLoadInstalledPackagesStreamsCasks() async throws {
        try installFormula("wget", version: "1.0", installedOnRequest: true)
        try installCask("vlc", version: "3.0.20")

        await manager.loadInstalledPackages()

        XCTAssertEqual(manager.installedFormulae.map(\.name), ["wget"])
        XCTAssertEqual(manager.installedCasks.count, 1)
        let vlc = manager.installedCasks.first
        XCTAssertEqual(vlc?.name, "vlc")
        XCTAssertEqual(vlc?.displayName, "VLC")
        XCTAssertEqual(vlc?.version, "3.0.20")
        XCTAssertTrue(vlc!.installedOnRequest, "casks are always installed on request")
        XCTAssertEqual(vlc?.installedOn, Date(timeIntervalSince1970: 1_700_000_000))

        // Categories reflect both kinds
        XCTAssertEqual(manager.installedByCategory[.formulae]?.count, 1)
        XCTAssertEqual(manager.installedByCategory[.casks]?.count, 1)
    }

    @MainActor
    func testRefreshSpecificPackagesUpdatesAndRemoves() async throws {
        try installFormula("wget", version: "1.0", installedOnRequest: true, installedAt: 1_700_000_000)
        try installCask("vlc", version: "3.0.20")

        await manager.loadInstalledPackages()
        XCTAssertEqual(manager.installedFormulae.count, 1)
        XCTAssertEqual(manager.installedCasks.count, 1)

        // Refresh an existing formula: version info gets re-streamed
        try installFormula("wget", version: "2.0", installedOnRequest: true, installedAt: 1_700_000_500)
        // Upgrade the cask: Homebrew replaces the old .metadata version dir with the new one
        try FileManager.default.removeItem(at: prefix.appendingPathComponent("Caskroom/vlc/.metadata"))
        let caskDir = prefix.appendingPathComponent("Caskroom/vlc/.metadata/3.0.21/20260101120000/Casks", isDirectory: true)
        try FileManager.default.createDirectory(at: caskDir, withIntermediateDirectories: true)
        try "name \"VLC\"".write(to: caskDir.appendingPathComponent("vlc.rb"), atomically: true, encoding: .utf8)

        await manager.refreshSpecificPackages(["wget", "vlc"])
        XCTAssertEqual(manager.installedFormulae.first?.version, "2.0")
        XCTAssertEqual(manager.installedCasks.first?.version, "3.0.21")

        // Remove a package from disk: refresh drops it from the lists
        try FileManager.default.removeItem(at: prefix.appendingPathComponent("Cellar/wget"))
        await manager.refreshSpecificPackages(["wget"])
        XCTAssertTrue(manager.installedFormulae.isEmpty)
    }

    private func installCask(_ name: String, version: String) throws {
        let caskRoot = prefix.appendingPathComponent("Caskroom/\(name)", isDirectory: true)
        let caskDir = caskRoot.appendingPathComponent(".metadata/\(version)/20260101120000/Casks", isDirectory: true)
        try FileManager.default.createDirectory(at: caskDir, withIntermediateDirectories: true)
        try "name \"VLC\"\ndesc \"Media player\"".write(
            to: caskDir.appendingPathComponent("\(name).rb"),
            atomically: true, encoding: .utf8
        )
        let receipt: [String: Any] = ["time": 1_700_000_000 as Double, "tap": "homebrew/cask"]
        let receiptData = try JSONSerialization.data(withJSONObject: receipt)
        try receiptData.write(to: caskRoot.appendingPathComponent(".metadata/INSTALL_RECEIPT.json"))
    }
}