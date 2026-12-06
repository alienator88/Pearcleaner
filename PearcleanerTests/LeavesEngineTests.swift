//
//  LeavesEngineTests.swift
//  PearcleanerTests
//
//  Pure logic behind the Leaves tab: leaf selection, filtering, sorting,
//  count text, name resolution and sidebar conversion.
//

import XCTest
@testable import Pearcleaner

final class LeavesEngineTests: XCTestCase {

    func makePackage(
        _ name: String,
        isCask: Bool = false,
        installedOnRequest: Bool = true,
        installedOn: Date? = nil,
        displayName: String? = nil,
        description: String? = nil,
        sizeBytes: Int64? = nil
    ) -> InstalledPackage {
        InstalledPackage(
            name: name,
            displayName: displayName,
            description: description,
            version: "1.0",
            isCask: isCask,
            isPinned: false,
            tap: nil,
            tapRbPath: nil,
            installedOnRequest: installedOnRequest,
            installedOn: installedOn
        )
    }

    // MARK: - leafPackages

    func testLeafPackagesJoinsRequestedFormulaeAndAllCasks() {
        let formulae = [
            makePackage("wget", installedOnRequest: true),
            makePackage("openssl", installedOnRequest: false)
        ]
        let casks = [makePackage("vlc", isCask: true)]

        let leaves = LeavesEngine.leafPackages(formulae: formulae, casks: casks)

        XCTAssertEqual(leaves.map(\.name), ["wget", "vlc"])
    }

    // MARK: - matchesQuery

    func testMatchesQueryEmptyMatchesEverything() {
        let pkg = makePackage("wget")
        XCTAssertTrue(LeavesEngine.matchesQuery(pkg, query: ""))
    }

    func testMatchesQueryNameDisplayNameDescription() {
        XCTAssertEqual(LeavesEngine.matchesQuery(makePackage("wget"), query: "WG"), true)
        XCTAssertEqual(LeavesEngine.matchesQuery(makePackage("battery", displayName: "Battery Toolkit"), query: "toolkit"), true)
        XCTAssertEqual(LeavesEngine.matchesQuery(makePackage("jq", description: "lightweight JSON parser"), query: "json"), true)
        XCTAssertEqual(LeavesEngine.matchesQuery(makePackage("jq"), query: "yaml"), false)
    }

    // MARK: - isOutdated

    func testIsOutdatedMatchesFullNameAndShortName() {
        let pkg = makePackage("homebrew/cask/vlc", isCask: true)
        XCTAssertTrue(LeavesEngine.isOutdated(pkg, outdatedNames: ["homebrew/cask/vlc"]))
        XCTAssertTrue(LeavesEngine.isOutdated(pkg, outdatedNames: ["vlc"]))
        XCTAssertFalse(LeavesEngine.isOutdated(pkg, outdatedNames: ["other"]))
    }

    // MARK: - filter

    func testFilterAllKeepsEverything() {
        let leaves = [makePackage("wget"), makePackage("vlc", isCask: true)]
        let result = LeavesEngine.filter(leaves, filter: .all, query: "", outdatedNames: [])
        XCTAssertEqual(result.count, 2)
    }

    func testFilterFormulaeAndCasks() {
        let leaves = [makePackage("wget"), makePackage("vlc", isCask: true)]
        XCTAssertEqual(LeavesEngine.filter(leaves, filter: .formulae, query: "", outdatedNames: []).map(\.name), ["wget"])
        XCTAssertEqual(LeavesEngine.filter(leaves, filter: .casks, query: "", outdatedNames: []).map(\.name), ["vlc"])
    }

    func testFilterOutdatedUsesNameSet() {
        let leaves = [makePackage("wget"), makePackage("curl")]
        let result = LeavesEngine.filter(leaves, filter: .outdated, query: "", outdatedNames: ["curl"])
        XCTAssertEqual(result.map(\.name), ["curl"])
    }

    func testFilterQueryCombined() {
        let leaves = [
            makePackage("wget", isCask: false),
            makePackage("vlc", isCask: true, description: "media player")
        ]
        let result = LeavesEngine.filter(leaves, filter: .casks, query: "media", outdatedNames: [])
        XCTAssertEqual(result.map(\.name), ["vlc"])
    }

    // MARK: - sort

    func testSortByNameUsesSortKey() {
        let leaves = [
            makePackage("zsh"),
            makePackage("bash", displayName: "Alpha Shell")
        ]
        let sorted = LeavesEngine.sort(leaves, by: .name)
        XCTAssertEqual(sorted.first?.name, "bash")
    }

    func testSortByDateOldestFirstUnknownsLast() {
        let now = Date()
        let leaves = [
            makePackage("old", installedOn: now.addingTimeInterval(-1000)),
            makePackage("none"),
            makePackage("new", installedOn: now)
        ]
        XCTAssertEqual(LeavesEngine.sort(leaves, by: .date).map(\.name), ["old", "new", "none"])
        XCTAssertEqual(LeavesEngine.sort(leaves, by: .date, direction: .descending).map(\.name), ["new", "old", "none"])
    }

    func testSortByDateBothUnknownFallsBackToName() {
        let leaves = [makePackage("zzz"), makePackage("aaa")]
        XCTAssertEqual(LeavesEngine.sort(leaves, by: .date).map(\.name), ["aaa", "zzz"])
        XCTAssertEqual(LeavesEngine.sort(leaves, by: .date, direction: .descending).map(\.name), ["aaa", "zzz"])
    }

    func testSortBySize() {
        var a = makePackage("small"); a.sizeBytes = 10
        var b = makePackage("big"); b.sizeBytes = 9000
        XCTAssertEqual(LeavesEngine.sort([a, b], by: .size).map(\.name), ["small", "big"])
        XCTAssertEqual(LeavesEngine.sort([a, b], by: .size, direction: .descending).map(\.name), ["big", "small"])
    }

    // MARK: - resultsCount

    func testResultsCountFullAndPartial() {
        XCTAssertEqual(LeavesEngine.resultsCount(shown: 3, total: 3), "3 packages installed by hand")
        XCTAssertEqual(LeavesEngine.resultsCount(shown: 1, total: 1), "1 package installed by hand")
        XCTAssertEqual(LeavesEngine.resultsCount(shown: 1, total: 3), "1 of 3")
    }

    // MARK: - displayedName

    func testDisplayedNamePrefersAppNameForCasks() {
        let pkg = makePackage("vlc", isCask: true, displayName: "VLC media player")

        let app = AppInfo(
            id: UUID(),
            path: URL(fileURLWithPath: "/Applications/VLC.app"),
            bundleIdentifier: "org.videolan.vlc",
            appName: "VLC",
            appVersion: "3.0",
            appBuildNumber: nil,
            appIcon: nil,
            webApp: false,
            wrapped: false,
            system: false,
            arch: .universal,
            cask: "vlc",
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

        XCTAssertEqual(LeavesEngine.displayedName(for: pkg, sortedApps: [app]), "VLC")
        XCTAssertEqual(LeavesEngine.displayedName(for: pkg, sortedApps: []), "VLC media player")
    }

    func testDisplayedNameForFormulae() {
        let pkg = makePackage("wget", displayName: nil)
        XCTAssertEqual(LeavesEngine.displayedName(for: pkg, sortedApps: []), "wget")
    }

    // MARK: - convertToSearchResult

    func testConvertToSearchResultCarriesFields() {
        let pkg = makePackage("vlc", isCask: true, displayName: "VLC media player", description: "plays media")
        let result = LeavesEngine.convertToSearchResult(pkg, sortedApps: [])

        XCTAssertEqual(result.name, "vlc")
        XCTAssertEqual(result.displayName, "VLC media player")
        XCTAssertEqual(result.description, "plays media")
        XCTAssertEqual(result.version, "1.0")
        XCTAssertFalse(result.isDeprecated)
        XCTAssertFalse(result.isDisabled)
    }

    func testConvertToSearchResultCaskPrefersAppNameFromSortedApps() {
        let pkg = makePackage("vlc", isCask: true, displayName: "VLC media player")
        let app = AppInfo(
            id: UUID(),
            path: URL(fileURLWithPath: "/Applications/VLC.app"),
            bundleIdentifier: "org.videolan.vlc",
            appName: "VLC",
            appVersion: "3.0",
            appBuildNumber: nil,
            appIcon: nil,
            webApp: false,
            wrapped: false,
            system: false,
            arch: .universal,
            cask: "vlc",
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

        let result = LeavesEngine.convertToSearchResult(pkg, sortedApps: [app])
        XCTAssertEqual(result.displayName, "VLC")
    }
}