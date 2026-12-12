//
//  CheckerAndBrowseTests.swift
//  PearcleanerTests
//
//  HomebrewUpdateChecker installedOn plumbing and BrowseEngine date helpers.
//

import XCTest
@testable import Pearcleaner

/// Controller double that reports a fixed outdated list, used to drive the
/// checker's formulae branch without any network access.
final class FakeOutdatedController: HomebrewController {
    var outdated: [HomebrewController.HomebrewOutdatedPackage] = []

    override func getOutdatedPackagesHybrid(formulae: [InstalledPackage], casks: [InstalledPackage]) async -> [HomebrewController.HomebrewOutdatedPackage] {
        return outdated
    }
}

final class CheckerAndBrowseTests: XCTestCase {

    var prefix: URL!
    var controller: HomebrewController!

    override func setUpWithError() throws {
        prefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("brew-checker-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        controller = HomebrewController(brewPrefix: prefix.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: prefix)
    }

    func makeApp(cask: String) -> AppInfo {
        AppInfo(
            id: UUID(),
            path: URL(fileURLWithPath: "/Applications/\(cask).app"),
            bundleIdentifier: "com.example.\(cask)",
            appName: cask,
            appVersion: "1.0",
            appBuildNumber: nil,
            appIcon: nil,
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

    @MainActor
    func testCheckerScansCasksAndFormulaeWithDates() async throws {
        // One cask: .metadata/2.0/20260101/Casks/picpick.rb
        let caskDir = prefix
            .appendingPathComponent("Caskroom/picpick/.metadata/2.0/20260101120000/Casks", isDirectory: true)
        try FileManager.default.createDirectory(at: caskDir, withIntermediateDirectories: true)
        try "name \"PicPick\"".write(to: caskDir.appendingPathComponent("picpick.rb"), atomically: true, encoding: .utf8)

        // Empty outdated map: getOutdatedPackagesHybrid hits the network for core packages.
        // Both fake packages are unknown to the API, so API lookups fail and none
        // come back outdated; the checker should return an empty list without crashing.
        let result = await HomebrewUpdateChecker.checkForUpdates(
            apps: [makeApp(cask: "picpick")],
            includeFormulae: true,
            controller: controller
        )

        // No outdated data in fixtures: nothing to update
        XCTAssertTrue(result.isEmpty)
    }

    @MainActor
    func testCheckerFormulaeDisabledSkipsFormulaScan() async throws {
        let result = await HomebrewUpdateChecker.checkForUpdates(
            apps: [],
            includeFormulae: false,
            controller: controller
        )
        XCTAssertTrue(result.isEmpty)
    }

    @MainActor
    func testCheckerOutdatedFormulaBecomesUpdateableApp() async throws {
        // A formula in the Cellar so the formulae scan streams it
        let keg = prefix
            .appendingPathComponent("Cellar/wget/1.24.0", isDirectory: true)
        try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)
        let receipt: [String: Any] = ["installed_on_request": true, "time": 1_700_000_000 as Double]
        let receiptData = try JSONSerialization.data(withJSONObject: receipt)
        try receiptData.write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))

        let fake = FakeOutdatedController(brewPrefix: prefix.path)
        fake.outdated = [
            HomebrewController.HomebrewOutdatedPackage(
                name: "wget",
                installedVersion: "1.24.0",
                availableVersion: "1.25.0",
                isPinned: false,
                isCask: false
            )
        ]

        let result = await HomebrewUpdateChecker.checkForUpdates(
            apps: [],
            includeFormulae: true,
            controller: fake
        )

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.appInfo.cask, "wget")
        XCTAssertEqual(result.first?.appInfo.appVersion, "1.24.0")
        XCTAssertEqual(result.first?.availableVersion, "1.25.0")
        XCTAssertEqual(result.first?.source, .homebrew)
    }

    @MainActor
    func testCheckerOutdatedCaskSkippedWhenAppMissing() async throws {
        // Outdated cask with no matching app in `apps`: falls through without result
        let fake = FakeOutdatedController(brewPrefix: prefix.path)
        fake.outdated = [
            HomebrewController.HomebrewOutdatedPackage(
                name: "ghost",
                installedVersion: "1.0",
                availableVersion: "2.0",
                isPinned: false,
                isCask: true
            )
        ]

        let result = await HomebrewUpdateChecker.checkForUpdates(
            apps: [makeApp(cask: "other")],
            includeFormulae: false,
            controller: fake
        )
        XCTAssertTrue(result.isEmpty)
    }

    @MainActor
    func testCheckerOutdatedCaskNewerInstalledVersionFiltered() async throws {
        // Installed app (ground truth) is already newer than Homebrew's record
        let fake = FakeOutdatedController(brewPrefix: prefix.path)
        fake.outdated = [
            HomebrewController.HomebrewOutdatedPackage(
                name: "picpick",
                installedVersion: "1.0",
                availableVersion: "2.0",
                isPinned: false,
                isCask: true
            )
        ]

        let app = makeApp(cask: "picpick")
        // appVersion is "1.0" from makeApp; rebuild with newer version
        let newerApp = AppInfo(
            id: app.id, path: app.path, bundleIdentifier: app.bundleIdentifier,
            appName: app.appName, appVersion: "2.1", appBuildNumber: nil, appIcon: nil,
            webApp: false, wrapped: false, system: false, arch: .universal,
            cask: "picpick", steam: false, hasSparkle: false, isAppStore: false,
            adamID: nil, autoUpdates: nil, bundleSize: 0, lipoSavings: nil,
            fileSize: [:], fileIcon: [:], creationDate: nil, contentChangeDate: nil,
            lastUsedDate: nil, dateAdded: nil, entitlements: nil, teamIdentifier: nil
        )

        let result = await HomebrewUpdateChecker.checkForUpdates(
            apps: [newerApp],
            includeFormulae: false,
            controller: fake
        )
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: - BrowseEngine

    func testPackageInstalledDateForCaskByShortAndFullName() {
        let cask = InstalledPackage(
            name: "picpick", displayName: nil, description: nil, version: "2.0",
            isCask: true, isPinned: false, tap: nil, tapRbPath: nil,
            installedOnRequest: true, installedOn: Date(timeIntervalSince1970: 1_700_000_000)
        )

        let byFull = BrowseEngine.packageInstalledDate(
            name: "picpick", isCask: true, formulae: [], casks: [cask]
        )
        XCTAssertNotNil(byFull)

        let byShort = BrowseEngine.packageInstalledDate(
            name: "homebrew/cask/picpick", isCask: true, formulae: [], casks: [cask]
        )
        XCTAssertNotNil(byShort)

        let missing = BrowseEngine.packageInstalledDate(
            name: "other", isCask: true, formulae: [], casks: [cask]
        )
        XCTAssertNil(missing)
    }

    func testPackageInstalledDateForFormula() {
        let formula = InstalledPackage(
            name: "wget", displayName: nil, description: nil, version: "1.0",
            isCask: false, isPinned: false, tap: nil, tapRbPath: nil,
            installedOnRequest: true, installedOn: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let date = BrowseEngine.packageInstalledDate(
            name: "wget", isCask: false, formulae: [formula], casks: []
        )
        XCTAssertNotNil(date)
    }

    func testSortByInstallDateNewestFirstUnknownsLast() {
        let now = Date()
        func searchResult(_ name: String) -> HomebrewSearchResult {
            HomebrewSearchResult(
                name: name, displayName: nil, description: nil, homepage: nil, license: nil,
                version: nil, dependencies: nil, caveats: nil, tap: nil, fullName: nil,
                isDeprecated: false, deprecationReason: nil, deprecationDate: nil,
                isDisabled: false, disableDate: nil, disableReason: nil,
                conflictsWith: nil, conflictsWithReasons: nil, isBottled: nil,
                isKegOnly: nil, kegOnlyReason: nil, buildDependencies: nil,
                optionalDependencies: nil, recommendedDependencies: nil, usesFromMacos: nil,
                aliases: nil, versionedFormulae: nil, requirements: nil,
                caskName: nil, autoUpdates: nil, artifacts: nil, url: nil, appcast: nil
            )
        }
        func installed(_ name: String, _ date: Date?) -> InstalledPackage {
            InstalledPackage(
                name: name, displayName: nil, description: nil, version: "1",
                isCask: false, isPinned: false, tap: nil, tapRbPath: nil,
                installedOnRequest: true, installedOn: date
            )
        }

        let formulae = [
            installed("old", now.addingTimeInterval(-5000)),
            installed("new", now),
            installed("nodate", nil)
        ]
        let packages = [searchResult("old"), searchResult("new"), searchResult("nodate")]

        let sorted = BrowseEngine.sortByInstallDate(packages, formulae: formulae, casks: [])
        // The comparator is ascending (oldest first); unknown dates sink
        // in both directions.
        XCTAssertEqual(sorted.map(\.name), ["old", "new", "nodate"])

        let descending = BrowseEngine.sortByInstallDate(packages, formulae: formulae, casks: [], direction: .descending)
        XCTAssertEqual(descending.map(\.name), ["new", "old", "nodate"])
    }

    func testSortByInstallDateBothUnknownFallsBackToSortKey() {
        func searchResult(_ name: String) -> HomebrewSearchResult {
            HomebrewSearchResult(
                name: name, displayName: nil, description: nil, homepage: nil, license: nil,
                version: nil, dependencies: nil, caveats: nil, tap: nil, fullName: nil,
                isDeprecated: false, deprecationReason: nil, deprecationDate: nil,
                isDisabled: false, disableDate: nil, disableReason: nil,
                conflictsWith: nil, conflictsWithReasons: nil, isBottled: nil,
                isKegOnly: nil, kegOnlyReason: nil, buildDependencies: nil,
                optionalDependencies: nil, recommendedDependencies: nil, usesFromMacos: nil,
                aliases: nil, versionedFormulae: nil, requirements: nil,
                caskName: nil, autoUpdates: nil, artifacts: nil, url: nil, appcast: nil
            )
        }

        let packages = [searchResult("zzz"), searchResult("aaa")]
        XCTAssertEqual(BrowseEngine.sortByInstallDate(packages, formulae: [], casks: []).map(\.name), ["aaa", "zzz"])
        // sortKey tiebreak holds in both directions
        XCTAssertEqual(BrowseEngine.sortByInstallDate(packages, formulae: [], casks: [], direction: .descending).map(\.name), ["aaa", "zzz"])
    }
}