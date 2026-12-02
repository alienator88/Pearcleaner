//
//  GraphBuilderTests.swift
//  PearcleanerTests
//
//  loadDependencyGraph / getRuntimeDependencies / getFormulaNameDescVersionPin
//  against a fake Homebrew prefix built in a temp directory.
//

import XCTest
@testable import Pearcleaner

final class GraphBuilderTests: XCTestCase {

    var prefix: URL!
    var controller: HomebrewController!

    override func setUpWithError() throws {
        prefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("brew-graph-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        controller = HomebrewController(brewPrefix: prefix.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: prefix)
    }

    /// Create Cellar/<name>/<version>/ with INSTALL_RECEIPT.json and optional .brew/<name>.rb
    @discardableResult
    func installFormula(
        _ name: String,
        version: String,
        installedOnRequest: Bool,
        installedAt: Double? = nil,
        runtimeDeps: [[String: Any]] = [],
        description: String? = nil
    ) throws -> URL {
        let keg = prefix.appendingPathComponent("Cellar/\(name)/\(version)", isDirectory: true)
        try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)

        var receipt: [String: Any] = ["installed_on_request": installedOnRequest]
        if let installedAt = installedAt {
            receipt["time"] = installedAt
        }
        if !runtimeDeps.isEmpty {
            receipt["runtime_dependencies"] = runtimeDeps
        }
        let receiptData = try JSONSerialization.data(withJSONObject: receipt)
        try receiptData.write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))

        if let description = description {
            let brewDir = keg.appendingPathComponent(".brew", isDirectory: true)
            try FileManager.default.createDirectory(at: brewDir, withIntermediateDirectories: true)
            try "desc \"\(description)\"".write(
                to: brewDir.appendingPathComponent("\(name).rb"),
                atomically: true, encoding: .utf8
            )
        }
        return keg
    }

    func testGraphBuildsFromCellarReceipts() async throws {
        try installFormula("wget", version: "1.24.0", installedOnRequest: true, installedAt: 1_700_000_000,
                            runtimeDeps: [["full_name": "openssl@3"], ["full_name": "libidn2"]],
                            description: "Internet file retriever")
        try installFormula("openssl@3", version: "3.5.1", installedOnRequest: false)
        try installFormula("libidn2", version: "2.3.7", installedOnRequest: false)

        let graph = await controller.loadDependencyGraph()

        XCTAssertNotNil(graph)
        XCTAssertEqual(graph?.packages.count, 3)
        XCTAssertEqual(graph?.roots, ["wget"])

        let byName = graph!.packageByName
        XCTAssertEqual(byName["wget"]?.dependencies, ["openssl@3", "libidn2"])
        XCTAssertEqual(byName["wget"]?.description, "Internet file retriever")
        XCTAssertEqual(byName["wget"]?.installedOn, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertFalse(byName["openssl@3"]!.installedOnRequest)
    }

    func testGraphNilWhenCellarMissing() async throws {
        let graph = await controller.loadDependencyGraph()
        XCTAssertNil(graph)
    }

    func testRuntimeDependenciesEmptyForMissingReceipt() async throws {
        try installFormula("bare", version: "1.0", installedOnRequest: true)
        // No receipt file: installFormula always writes one, so remove it
        let keg = prefix.appendingPathComponent("Cellar/bare/1.0/INSTALL_RECEIPT.json")
        try FileManager.default.removeItem(at: keg)

        let deps = controller.getRuntimeDependencies(formulaName: "bare")
        XCTAssertTrue(deps.isEmpty)
    }

    func testRuntimeDependenciesShortensTapNames() async throws {
        try installFormula("tool", version: "2.0", installedOnRequest: true,
                           runtimeDeps: [["full_name": "user/tap/dep"]])

        let deps = controller.getRuntimeDependencies(formulaName: "tool")
        XCTAssertEqual(deps, ["user/tap/dep"])

        // Graph builder strips the tap prefix down to the formula name
        try installFormula("dep", version: "1.0", installedOnRequest: false)
        let graph = await controller.loadDependencyGraph()
        XCTAssertEqual(graph?.packageByName["tool"]?.dependencies, ["dep"])
    }

    func testCasksJoinGraphAsRoots() async throws {
        try installFormula("leaf", version: "1.0", installedOnRequest: true)

        // Caskroom cask with .metadata path: .metadata/1.0/20260101/Casks/cask.rb
        let caskRoot = prefix.appendingPathComponent("Caskroom/vlc", isDirectory: true)
        let caskDir = caskRoot.appendingPathComponent(".metadata/3.0.20/20260101120000/Casks", isDirectory: true)
        try FileManager.default.createDirectory(at: caskDir, withIntermediateDirectories: true)
        try "name \"VLC\"\ndesc \"Media player\"".write(
            to: caskDir.appendingPathComponent("vlc.rb"),
            atomically: true, encoding: .utf8
        )

        let graph = await controller.loadDependencyGraph()
        XCTAssertEqual(graph?.roots, ["leaf", "vlc"])
        let vlc = graph?.packageByName["vlc"]
        XCTAssertEqual(vlc?.isCask, true)
        XCTAssertEqual(vlc?.displayName, "VLC")
        XCTAssertEqual(vlc?.version, "3.0.20")
        XCTAssertTrue(vlc!.installedOnRequest)
    }

    func testFormulaWithoutVersionDirSkipped() async throws {
        // Cellar dir for package exists but empty: no version keg
        try FileManager.default.createDirectory(
            at: prefix.appendingPathComponent("Cellar/broken", isDirectory: true),
            withIntermediateDirectories: true
        )
        try installFormula("ok", version: "1.0", installedOnRequest: true)

        let graph = await controller.loadDependencyGraph()
        XCTAssertEqual(graph?.packages.map(\.name), ["ok"])
    }

    func testGetFormulaNameDescVersionPinDefaults() async throws {
        try installFormula("node", version: "24.1.0_1", installedOnRequest: false)
        // Remove receipt to hit defaults
        try FileManager.default.removeItem(
            at: prefix.appendingPathComponent("Cellar/node/24.1.0_1/INSTALL_RECEIPT.json")
        )

        let entry = await controller.getFormulaNameDescVersionPin(name: "node")
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.0, "node")
        XCTAssertNil(entry?.1) // displayName
        XCTAssertEqual(entry?.3, "24.1.0_1") // version = directory name
        XCTAssertNil(entry?.7) // installedOn
        XCTAssertFalse(entry!.8) // installedOnRequest defaults to false
        XCTAssertEqual(entry?.2, "No description available") // desc default
    }

    func testPinStateDetectedFromFile() async throws {
        try installFormula("pinnedpkg", version: "1.0", installedOnRequest: true)
        let pinDir = prefix.appendingPathComponent("var/homebrew/pinned", isDirectory: true)
        try FileManager.default.createDirectory(at: pinDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: pinDir.appendingPathComponent("pinnedpkg").path, contents: nil)

        let entry = await controller.getFormulaNameDescVersionPin(name: "pinnedpkg")
        XCTAssertEqual(entry?.4, true) // isPinned
    }

    func testCaskReceiptProvidesTapAndInstalledDate() async throws {
        // Caskroom layout: .metadata/<version>/<stamp>/Casks/<name>.rb for the cask file,
        // plus .metadata/INSTALL_RECEIPT.json for tap + poured time
        let caskRoot = prefix.appendingPathComponent("Caskroom/vlc", isDirectory: true)
        let caskDir = caskRoot.appendingPathComponent(".metadata/3.0.20/20260101120000/Casks", isDirectory: true)
        try FileManager.default.createDirectory(at: caskDir, withIntermediateDirectories: true)
        try "name \"VLC\"\ndesc \"Media player\"".write(
            to: caskDir.appendingPathComponent("vlc.rb"),
            atomically: true, encoding: .utf8
        )

        let receipt: [String: Any] = [
            "time": 1_700_000_000 as Double,
            "tap": "homebrew/cask"
        ]
        let receiptData = try JSONSerialization.data(withJSONObject: receipt)
        try receiptData.write(to: caskRoot.appendingPathComponent(".metadata/INSTALL_RECEIPT.json"))

        var found: InstalledPackage?
        try await controller.streamInstalledPackages(cask: true) { name, displayName, desc, version, isPinned, tap, tapRbPath, installedOn, installedOnRequest in
            if name == "vlc" {
                found = InstalledPackage(
                    name: name, displayName: displayName, description: desc, version: version,
                    isCask: true, isPinned: isPinned, tap: tap, tapRbPath: tapRbPath,
                    installedOnRequest: installedOnRequest, installedOn: installedOn
                )
            }
        }

        XCTAssertEqual(found?.tap, "homebrew/cask")
        XCTAssertEqual(found?.installedOn, Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testCaskReceiptSourceFormatProvidesTapAndRbPath() async throws {
        let caskRoot = prefix.appendingPathComponent("Caskroom/picpick", isDirectory: true)
        let caskDir = caskRoot.appendingPathComponent(".metadata/2.0/20260101120000/Casks", isDirectory: true)
        try FileManager.default.createDirectory(at: caskDir, withIntermediateDirectories: true)
        try "name \"PicPick\"".write(
            to: caskDir.appendingPathComponent("picpick.rb"),
            atomically: true, encoding: .utf8
        )

        let receipt: [String: Any] = [
            "time": 1_699_000_000 as Double,
            "source": ["tap": "user/tap", "path": "/opt/homebrew/library/taps/user/tap/picpick.rb"]
        ]
        let receiptData = try JSONSerialization.data(withJSONObject: receipt)
        try receiptData.write(to: caskRoot.appendingPathComponent(".metadata/INSTALL_RECEIPT.json"))

        var found: InstalledPackage?
        try await controller.streamInstalledPackages(cask: true) { name, displayName, desc, version, isPinned, tap, tapRbPath, installedOn, installedOnRequest in
            if name == "picpick" {
                found = InstalledPackage(
                    name: name, displayName: displayName, description: desc, version: version,
                    isCask: true, isPinned: isPinned, tap: tap, tapRbPath: tapRbPath,
                    installedOnRequest: installedOnRequest, installedOn: installedOn
                )
            }
        }

        XCTAssertEqual(found?.tap, "user/tap")
        XCTAssertEqual(found?.tapRbPath, "/opt/homebrew/library/taps/user/tap/picpick.rb")
        XCTAssertEqual(found?.installedOn, Date(timeIntervalSince1970: 1_699_000_000))
    }
}