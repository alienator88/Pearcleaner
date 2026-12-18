//
//  BrowseEngine.swift
//  Pearcleaner
//
//  Pure helpers for the Browse tab: install-date lookup and date sort,
//  extracted so they can run without SwiftUI.
//

import Foundation

enum BrowseEngine {

    /// Install date shown on a search result row: matches the installed
    /// package by full or short name, in the cask or formulae list.
    static func packageInstalledDate(
        name: String,
        isCask: Bool,
        formulae: [InstalledPackage],
        casks: [InstalledPackage]
    ) -> String? {
        let shortName = name.components(separatedBy: "/").last ?? name

        if isCask {
            return casks.first(where: { $0.name == name || $0.name == shortName })?.formattedInstalledDate
        } else {
            return formulae.first(where: { $0.name == name || $0.name == shortName })?.formattedInstalledDate
        }
    }

    /// Oldest first ascending, unknown dates sink to the bottom in both
    /// directions: unknowns are not extremes, so the toggle never promotes
    /// them to the top.
    static func sortByInstallDate(
        _ packages: [HomebrewSearchResult],
        formulae: [InstalledPackage],
        casks: [InstalledPackage],
        direction: SortDirection = .ascending
    ) -> [HomebrewSearchResult] {
        return packages.sorted { pkg1, pkg2 in
            let date1 = formulae.first(where: { $0.name == pkg1.name })?.installedOn ??
                        casks.first(where: { $0.name == pkg1.name })?.installedOn
            let date2 = formulae.first(where: { $0.name == pkg2.name })?.installedOn ??
                        casks.first(where: { $0.name == pkg2.name })?.installedOn
            switch (date1, date2) {
            case let (d1?, d2?): return direction.applied(to: d1 < d2)
            case (_?, nil): return true
            case (nil, _?): return false
            default: return (pkg1.displayName ?? pkg1.name).sortKey < (pkg2.displayName ?? pkg2.name).sortKey
            }
        }
    }
}