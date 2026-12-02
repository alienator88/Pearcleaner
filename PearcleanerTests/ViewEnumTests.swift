//
//  ViewEnumTests.swift
//  PearcleanerTests
//
//  Pure enum logic pulled out of the Homebrew views: tab icons and sort
//  option icons are data, not rendering, so they are unit-testable.
//

import XCTest
@testable import Pearcleaner

final class ViewEnumTests: XCTestCase {

    func testHomebrewViewSectionIcons() {
        let expected: [HomebrewViewSection: String] = [
            .browse: "magnifyingglass",
            .leaves: "leaf",
            .graph: "point.3.filled.connected.trianglepath.dotted",
            .taps: "spigot",
            .autoUpdate: "clock.arrow.2.circlepath",
            .maintenance: "wrench.and.screwdriver.fill"
        ]
        for (section, icon) in expected {
            XCTAssertEqual(section.icon, icon, "\(section.rawValue) icon mismatch")
        }
        XCTAssertEqual(HomebrewViewSection.allCases.count, 6)
    }

    func testBrewPackageSortOptionIcons() {
        let expected: [BrewPackageSortOption: String] = [
            .name: "list.bullet",
            .size: "arrow.up.arrow.down",
            .date: "calendar"
        ]
        for (option, icon) in expected {
            XCTAssertEqual(option.systemImage, icon, "\(option.rawValue) icon mismatch")
        }
        XCTAssertEqual(BrewPackageSortOption.allCases.count, 3)
    }
}