//
//  HomebrewCoverageTests.swift
//  PearcleanerTests
//
//  Created by Alin Lupascu on 12/02/26.
//

import XCTest
@testable import Pearcleaner

final class HomebrewCoverageTests: XCTestCase {

    // MARK: - BrewGraphPackage

    func testGraphPackageLabelFallsBackToNameWhenNoDisplayName() {
        let pkg = BrewGraphPackage(
            name: "autoconf", displayName: nil, description: nil, version: "2.73",
            isPinned: false, isCask: false, installedOn: nil, installedOnRequest: true, dependencies: []
        )
        XCTAssertEqual(pkg.label, "autoconf")
    }

    func testGraphPackageLabelUsesDisplayName() {
        let pkg = BrewGraphPackage(
            name: "battery-toolkit", displayName: "Battery Toolkit", description: nil, version: "1.0",
            isPinned: false, isCask: true, installedOn: nil, installedOnRequest: true, dependencies: []
        )
        XCTAssertEqual(pkg.label, "Battery Toolkit")
    }

    func testGraphPackageEqualityByNameOnly() {
        let a = BrewGraphPackage(
            name: "gmp", displayName: nil, description: nil, version: "6.3.0",
            isPinned: false, isCask: false, installedOn: nil, installedOnRequest: false, dependencies: []
        )
        let b = BrewGraphPackage(
            name: "gmp", displayName: "different", description: "other", version: "9.9",
            isPinned: true, isCask: true, installedOn: Date(), installedOnRequest: true, dependencies: ["x"]
        )
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.hashValue, b.hashValue)
    }

    func testGraphPackageFormattedDateNilWhenNoDate() {
        let pkg = BrewGraphPackage(
            name: "wget", displayName: nil, description: nil, version: nil,
            isPinned: false, isCask: false, installedOn: nil, installedOnRequest: false, dependencies: []
        )
        XCTAssertNil(pkg.formattedInstalledDate)
    }

    func testGraphPackageFormattedDateFormatsPouredTime() {
        // 29 Apr 2026 12:00:00 UTC
        let date = Date(timeIntervalSince1970: 1_777_377_600)
        let pkg = BrewGraphPackage(
            name: "wget", displayName: nil, description: nil, version: nil,
            isPinned: false, isCask: false, installedOn: date, installedOnRequest: false, dependencies: []
        )
        let formatted = pkg.formattedInstalledDate
        XCTAssertNotNil(formatted)
        XCTAssertTrue(formatted!.contains("2026"), "expected year in '\(formatted!)'")
    }

    // MARK: - InstalledPackage date

    func testInstalledPackageFormattedDate() {
        let withDate = InstalledPackage(
            name: "jq", displayName: nil, description: nil, version: "1.7",
            isCask: false, isPinned: false, tap: nil, tapRbPath: nil,
            installedOnRequest: true, installedOn: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertNotNil(withDate.formattedInstalledDate)

        let withoutDate = InstalledPackage(
            name: "jq", displayName: nil, description: nil, version: "1.7",
            isCask: false, isPinned: false, tap: nil, tapRbPath: nil,
            installedOnRequest: true, installedOn: nil
        )
        XCTAssertNil(withoutDate.formattedInstalledDate)
    }

    // MARK: - BrewDependencyGraph

    func testGraphPackageByNameDictionary() {
        let gmp = BrewGraphPackage(
            name: "gmp", displayName: nil, description: nil, version: "6.3.0",
            isPinned: false, isCask: false, installedOn: nil, installedOnRequest: false, dependencies: []
        )
        let autoconf = BrewGraphPackage(
            name: "autoconf", displayName: nil, description: nil, version: "2.73",
            isPinned: false, isCask: false, installedOn: nil, installedOnRequest: true, dependencies: ["gmp", "m4"]
        )
        let graph = BrewDependencyGraph(packages: [gmp, autoconf], roots: ["autoconf"])

        let byName = graph.packageByName
        XCTAssertEqual(byName.count, 2)
        XCTAssertEqual(byName["gmp"]?.version, "6.3.0")
        XCTAssertEqual(byName["autoconf"]?.dependencies, ["gmp", "m4"])
        XCTAssertNil(byName["missing"])
    }
}