//
//  LeavesEngine.swift
//  Pearcleaner
//
//  Pure filtering, sorting and formatting logic behind the Leaves tab,
//  extracted so it can run without SwiftUI.
//

import Foundation

enum LeavesEngine {

    /// Leaves: formulae the user asked for by name plus every cask
    static func leafPackages(formulae: [InstalledPackage], casks: [InstalledPackage]) -> [InstalledPackage] {
        let leafFormulae = formulae.filter { $0.installedOnRequest }
        return leafFormulae + casks
    }

    static func matchesQuery(_ package: InstalledPackage, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        if package.name.localizedCaseInsensitiveContains(query) { return true }
        if let displayName = package.displayName, displayName.localizedCaseInsensitiveContains(query) { return true }
        if let description = package.description, description.localizedCaseInsensitiveContains(query) { return true }
        return false
    }

    static func isOutdated(_ package: InstalledPackage, outdatedNames: Set<String>) -> Bool {
        let shortName = package.name.components(separatedBy: "/").last ?? package.name
        return outdatedNames.contains(package.name) ||
               outdatedNames.contains(shortName)
    }

    static func filter(
        _ packages: [InstalledPackage],
        filter: LeavesFilter,
        query: String,
        outdatedNames: Set<String>
    ) -> [InstalledPackage] {
        var result = packages

        switch filter {
        case .all:
            break
        case .formulae:
            result = result.filter { !$0.isCask }
        case .casks:
            result = result.filter { $0.isCask }
        case .outdated:
            result = result.filter { isOutdated($0, outdatedNames: outdatedNames) }
        }

        if !query.isEmpty {
            result = result.filter { matchesQuery($0, query: query) }
        }

        return result
    }

    static func sort(
        _ packages: [InstalledPackage],
        by option: LeavesSortOption,
        direction: SortDirection = .ascending
    ) -> [InstalledPackage] {
        // Direction applies only to the primary key; unknown dates and
        // tiebreaks keep their order in both directions.
        switch option {
        case .name:
            return direction.sorted(packages) {
                ($0.displayName ?? $0.name).sortKey < ($1.displayName ?? $1.name).sortKey
            }
        case .date:
            // Oldest first ascending, unknown dates last in both directions
            return packages.sorted { lhs, rhs in
                switch (lhs.installedOn, rhs.installedOn) {
                case let (l?, r?): return direction.applied(to: l < r)
                case (_?, nil): return true
                case (nil, _?): return false
                default: return (lhs.displayName ?? lhs.name).sortKey < (rhs.displayName ?? rhs.name).sortKey
                }
            }
        case .size:
            // Unknown sizes last in both directions; equal sizes keep no
            // tiebreak, matching the original single-key form
            return packages.sorted { lhs, rhs in
                switch (lhs.sizeBytes, rhs.sizeBytes) {
                case let (l?, r?): return direction.applied(to: l < r)
                case (_?, nil): return true
                case (nil, _?): return false
                default: return false
                }
            }
        }
    }

    static func resultsCount(shown: Int, total: Int) -> String {
        if shown == total {
            return "\(total) package\(total == 1 ? "" : "s") installed by hand"
        }
        return "\(shown) of \(total)"
    }

    /// Resolve the display name a leaf row shows: for casks, prefer the installed
    /// app name from sortedApps; otherwise the package displayName, then name.
    static func displayedName(
        for package: InstalledPackage,
        sortedApps: [AppInfo]
    ) -> String {
        let shortName = package.name.components(separatedBy: "/").last ?? package.name
        if package.isCask,
           let app = sortedApps.first(where: { $0.cask == package.name || $0.cask == shortName }) {
            return app.appName
        }
        return package.displayName ?? package.name
    }

    /// Convert InstalledPackage to HomebrewSearchResult so the details sidebar can consume it
    static func convertToSearchResult(
        _ package: InstalledPackage,
        sortedApps: [AppInfo]
    ) -> HomebrewSearchResult {
        let shortName = package.name.components(separatedBy: "/").last ?? package.name

        let displayName: String? = {
            if package.isCask {
                if let appInfo = sortedApps.first(where: { $0.cask == package.name || $0.cask == shortName }) {
                    return appInfo.appName
                }
            }
            return package.displayName
        }()

        return HomebrewSearchResult(
            name: package.name,
            displayName: displayName,
            description: package.description,
            homepage: nil,
            license: nil,
            version: package.version,
            dependencies: nil,
            caveats: nil,
            tap: package.tap,
            fullName: nil,
            isDeprecated: false,
            deprecationReason: nil,
            deprecationDate: nil,
            isDisabled: false,
            disableDate: nil,
            disableReason: nil,
            conflictsWith: nil,
            conflictsWithReasons: nil,
            isBottled: nil,
            isKegOnly: nil,
            kegOnlyReason: nil,
            buildDependencies: nil,
            optionalDependencies: nil,
            recommendedDependencies: nil,
            usesFromMacos: nil,
            aliases: nil,
            versionedFormulae: nil,
            requirements: nil,
            caskName: nil,
            autoUpdates: nil,
            artifacts: nil,
            url: nil,
            appcast: nil
        )
    }
}