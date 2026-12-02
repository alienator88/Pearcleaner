//
//  GraphEngine.swift
//  Pearcleaner
//
//  Pure logic behind the dependency graph view: root filtering, subtree
//  search, dependency counts and row text, extracted to run without SwiftUI.
//

import Foundation

enum GraphEngine {

    /// Roots visible under the current search and toggle, in graph order
    static func visibleRoots(
        in graph: BrewDependencyGraph,
        query: String,
        showOnlyLeaves: Bool
    ) -> [BrewGraphPackage] {
        let byName = graph.packageByName
        var result: [BrewGraphPackage] = []
        for rootName in graph.roots {
            guard let root = byName[rootName] else { continue }
            if showOnlyLeaves && !root.isCask && !root.installedOnRequest { continue }
            if query.isEmpty || subtreeMatches(root, query: query, in: byName) {
                result.append(root)
            }
        }
        return result
    }

    /// True when the package or any descendant matches the query
    static func subtreeMatches(
        _ package: BrewGraphPackage,
        query: String,
        in byName: [String: BrewGraphPackage]
    ) -> Bool {
        if matches(package, query: query) { return true }
        return package.dependencies.contains { depName in
            guard let dep = byName[depName] else {
                return depName.localizedCaseInsensitiveContains(query)
            }
            return subtreeMatches(dep, query: query, in: byName)
        }
    }

    static func matches(_ package: BrewGraphPackage, query: String) -> Bool {
        query.isEmpty ||
        package.name.localizedCaseInsensitiveContains(query) ||
        package.label.localizedCaseInsensitiveContains(query) ||
        (package.description?.localizedCaseInsensitiveContains(query) ?? false)
    }

    /// Dependency-only packages reachable from the currently visible roots
    static func visibleDepCount(
        _ graph: BrewDependencyGraph,
        query: String,
        showOnlyLeaves: Bool
    ) -> Int {
        let byName = graph.packageByName
        var seen: Set<String> = []
        func collect(_ package: BrewGraphPackage) {
            for depName in package.dependencies {
                if let dep = byName[depName], !seen.contains(dep.name) {
                    if !dep.isCask && !dep.installedOnRequest {
                        seen.insert(dep.name)
                    }
                    collect(dep)
                }
            }
        }
        visibleRoots(in: graph, query: query, showOnlyLeaves: showOnlyLeaves).forEach(collect)
        return seen.count
    }

    /// Number of transitive dependencies (direct + indirect)
    static func transitiveDepCount(
        of package: BrewGraphPackage,
        in byName: [String: BrewGraphPackage]
    ) -> Int {
        var seen = Set<String>()
        func collect(_ pkg: BrewGraphPackage) {
            for depName in pkg.dependencies {
                if seen.insert(depName).inserted, let dep = byName[depName] {
                    collect(dep)
                }
            }
        }
        collect(package)
        return seen.count
    }

    /// Packages that depend on the given package, nil-safe when no graph loaded
    static func dependents(of name: String, in graph: BrewDependencyGraph?) -> [String] {
        guard let graph = graph else { return [] }
        return graph.packages.filter { $0.dependencies.contains(name) }.map { $0.label }
    }

    /// Search-match check for node highlighting
    static func isHighlighted(_ package: BrewGraphPackage, query: String) -> Bool {
        !query.isEmpty && (
            package.name.localizedCaseInsensitiveContains(query) ||
            package.label.localizedCaseInsensitiveContains(query)
        )
    }

    /// Tooltip text for a graph node
    static func helpText(
        for package: BrewGraphPackage,
        in byName: [String: BrewGraphPackage]
    ) -> String {
        var parts = [package.name]
        if let version = package.version { parts.append("version \(version)") }
        if let date = package.formattedInstalledDate { parts.append("installed \(date)") }
        parts.append(package.installedOnRequest ? "installed by hand" : "pulled in as a dependency")
        if !package.dependencies.isEmpty {
            parts.append("\(package.dependencies.count) direct, \(transitiveDepCount(of: package, in: byName)) total dependencies")
        }
        return parts.joined(separator: " · ")
    }

    /// VoiceOver text for a graph node
    static func accessibilityText(for package: BrewGraphPackage) -> String {
        var parts = [package.label]
        if let version = package.version { parts.append(version) }
        if let date = package.formattedInstalledDate { parts.append("installed \(date)") }
        parts.append(package.installedOnRequest ? "installed by hand" : "pulled in as a dependency")
        return parts.joined(separator: ", ")
    }

    /// Reuse the details sidebar: build the HomebrewSearchResult the sidebar expects
    static func convertToSearchResult(_ package: BrewGraphPackage) -> HomebrewSearchResult {
        HomebrewSearchResult(
            name: package.name,
            displayName: package.displayName,
            description: package.description,
            homepage: nil,
            license: nil,
            version: package.version,
            dependencies: nil,
            caveats: nil,
            tap: nil,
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