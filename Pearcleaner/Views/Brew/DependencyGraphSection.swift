//
//  DependencyGraphSection.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 12/02/26.
//

import SwiftUI
import AlinFoundation

/// Dependency graph: each manually-installed package with its dependency tree below it.
/// Left column = roots, indented columns = dependencies, drawn edges connect the levels.
struct DependencyGraphSection: View {
    let onPackageSelected: (HomebrewSearchResult, Bool) -> Void

    @EnvironmentObject var brewManager: HomebrewManager
    @Environment(\.colorScheme) var colorScheme
    @State private var searchQuery: String = ""
    @State private var showOnlyLeaves: Bool = true
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true

    /// Packages whose subtree matches the search query, keeping the full tree context
    private var visibleRoots: [BrewGraphPackage] {
        guard let graph = brewManager.dependencyGraph else { return [] }
        let byName = graph.packageByName

        var result: [BrewGraphPackage] = []
        for rootName in graph.roots {
            guard let root = byName[rootName] else { continue }
            if showOnlyLeaves && !root.isCask && !root.installedOnRequest { continue }

            if searchQuery.isEmpty || subtreeMatches(root, in: byName) {
                result.append(root)
            }
        }
        return result
    }

    /// True when the package or any descendant matches the query
    private func subtreeMatches(_ package: BrewGraphPackage, in byName: [String: BrewGraphPackage]) -> Bool {
        if matches(package) { return true }
        return package.dependencies.contains { depName in
            guard let dep = byName[depName] else {
                return depName.localizedCaseInsensitiveContains(searchQuery)
            }
            return subtreeMatches(dep, in: byName)
        }
    }

    private func matches(_ package: BrewGraphPackage) -> Bool {
        searchQuery.isEmpty ||
        package.name.localizedCaseInsensitiveContains(searchQuery) ||
        package.label.localizedCaseInsensitiveContains(searchQuery) ||
        (package.description?.localizedCaseInsensitiveContains(searchQuery) ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header with search
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    TextField("Search packages or dependencies...", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .controlGroup(Capsule(style: .continuous), level: .primary)

                Spacer()

                Toggle(isOn: $showOnlyLeaves) {
                    Label("Hide dependencies", systemImage: "leaf")
                        .font(.caption)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Show only packages you installed yourself at the top level")
                .disabled(brewManager.isLoadingGraph)
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 10)

            // Count bar
            HStack {
                if let graph = brewManager.dependencyGraph {
                    let rootCount = visibleRoots.count
                    let depCount = visibleDepCount(graph)
                    Text("\(rootCount) root\(rootCount == 1 ? "" : "s") | \(depCount) shared dependenc\(depCount == 1 ? "y" : "ies")")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }

                if brewManager.isLoadingGraph {
                    Text("Loading...")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            // Graph content
            if brewManager.isLoadingGraph && brewManager.dependencyGraph == nil {
                loadingView
            } else if brewManager.graphLoadFailed {
                errorView
            } else if let graph = brewManager.dependencyGraph, graph.packages.isEmpty {
                emptyGraphView
            } else if visibleRoots.isEmpty {
                noResultsView
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        let byName = brewManager.dependencyGraph?.packageByName ?? [:]

                        ForEach(visibleRoots) { root in
                            GraphRootView(
                                root: root,
                                byName: byName,
                                searchQuery: searchQuery,
                                colorScheme: colorScheme,
                                onPackageSelected: onPackageSelected
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(scrollIndicators ? .automatic : .never)
            }
        }
        .task {
            // Load graph on first visit; leaves list handles its own data
            if !brewManager.hasLoadedGraph {
                await brewManager.loadDependencyGraph()
            }
        }
    }

    /// Dependency-only packages reachable from the currently visible roots
    private func visibleDepCount(_ graph: BrewDependencyGraph) -> Int {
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
        visibleRoots.forEach(collect)
        return seen.count
    }

    private var loadingView: some View {
        VStack(alignment: .center, spacing: 10) {
            Spacer()
            ProgressView()
                .scaleEffect(1.5)
            Text("Building dependency graph...")
                .font(.title2)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var errorView: some View {
        VStack(alignment: .center, spacing: 15) {
            Spacer()
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 50))
                .foregroundStyle(.orange)
            Text("Couldn't load the dependency graph")
                .font(.title2)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
            Text("Check that Homebrew is installed and the Cellar is readable")
                .font(.caption)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Button("Try Again") {
                Task {
                    await brewManager.loadDependencyGraph(forceRefresh: true)
                }
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyGraphView: some View {
        VStack(alignment: .center, spacing: 15) {
            Spacer()
            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                .font(.system(size: 50))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Text("No packages to graph")
                .font(.title2)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Text("Install a formula to see its dependency tree")
                .font(.caption)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var noResultsView: some View {
        VStack(alignment: .center, spacing: 15) {
            Spacer()
            Image(systemName: "exclamationmark.magnifyingglass")
                .font(.system(size: 50))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Text("No results found")
                .font(.title2)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Text("Try a different search term or turn off \"Hide dependencies\"")
                .font(.caption)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Graph Root (one manually-installed package and its tree)

private struct GraphRootView: View {
    let root: BrewGraphPackage
    let byName: [String: BrewGraphPackage]
    let searchQuery: String
    let colorScheme: ColorScheme
    let onPackageSelected: (HomebrewSearchResult, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GraphNodeView(
                package: root,
                isRoot: true,
                isHighlighted: root.name.localizedCaseInsensitiveContains(searchQuery) || root.label.localizedCaseInsensitiveContains(searchQuery),
                colorScheme: colorScheme,
                byName: byName,
                onPackageSelected: onPackageSelected
            )

            if !root.dependencies.isEmpty {
                GraphLevelView(
                    packages: root.dependencies,
                    byName: byName,
                    depth: 1,
                    searchQuery: searchQuery,
                    colorScheme: colorScheme,
                    onPackageSelected: onPackageSelected
                )
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(ThemeColors.shared(for: colorScheme).secondaryBG.opacity(0.5))
        )
    }
}

// MARK: - One dependency level with connector lines

private struct GraphLevelView: View {
    let packages: [String]
    let byName: [String: BrewGraphPackage]
    let depth: Int
    let searchQuery: String
    let colorScheme: ColorScheme
    let onPackageSelected: (HomebrewSearchResult, Bool) -> Void

    /// Names rendered at this level: installed packages or raw missing deps
    private var nodes: [(name: String, package: BrewGraphPackage?, missing: Bool)] {
        packages.map { depName in
            if let pkg = byName[depName] {
                return (depName, pkg, false)
            }
            return (depName, nil, true)
        }
    }

    var body: some View {
        // Vertical spine under the root node
        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.4))
                .frame(width: 1.5)
                .padding(.leading, 27)
                .padding(.vertical, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(nodes, id: \.name) { node in
                    HStack(alignment: .center, spacing: 8) {
                        // Horizontal elbow into each node
                        Rectangle()
                            .fill(ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.4))
                            .frame(width: 14, height: 1.5)
                            .accessibilityHidden(true)

                        if let pkg = node.package {
                            GraphNodeView(
                                package: pkg,
                                isRoot: false,
                                isHighlighted: searchQuery.isEmpty ? false : (pkg.name.localizedCaseInsensitiveContains(searchQuery) || pkg.label.localizedCaseInsensitiveContains(searchQuery)),
                                colorScheme: colorScheme,
                                byName: byName,
                                onPackageSelected: onPackageSelected
                            )
                        } else {
                            // Dependency recorded in the receipt but not installed under this prefix
                            GraphMissingNodeView(name: node.name, colorScheme: colorScheme)
                        }
                    }

                    // Recurse deeper
                    if let pkg = node.package, !pkg.dependencies.isEmpty {
                        GraphLevelView(
                            packages: pkg.dependencies,
                            byName: byName,
                            depth: depth + 1,
                            searchQuery: searchQuery,
                            colorScheme: colorScheme,
                            onPackageSelected: onPackageSelected
                        )
                        .padding(.leading, 22)
                    }
                }
            }
            .padding(.leading, 0)
        }
    }
}

// MARK: - Node View

private struct GraphNodeView: View {
    let package: BrewGraphPackage
    let isRoot: Bool
    let isHighlighted: Bool
    let colorScheme: ColorScheme
    let byName: [String: BrewGraphPackage]
    let onPackageSelected: (HomebrewSearchResult, Bool) -> Void

    @State private var isHovered: Bool = false

    /// Number of transitive dependencies (direct + indirect)
    private func transitiveDepCount() -> Int {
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

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: package.isPinned ? "pin.fill" : (isRoot ? "mug" : "terminal"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isRoot ? ThemeColors.shared(for: colorScheme).accent : ThemeColors.shared(for: colorScheme).secondaryText)
                .frame(width: 16)

            Text(package.label)
                .font(isRoot ? .headline : .subheadline)
                .fontWeight(isRoot ? .semibold : .regular)
                .foregroundStyle(isHighlighted ? ThemeColors.shared(for: colorScheme).accent : ThemeColors.shared(for: colorScheme).primaryText)

            if let version = package.version, !version.isEmpty {
                Text(verbatim: version)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }

            if !package.dependencies.isEmpty {
                Text(verbatim: "(\(package.dependencies.count) dep\(package.dependencies.count == 1 ? "" : "s"))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }

            if let date = package.formattedInstalledDate {
                Label(date, systemImage: "calendar")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.7))
                    .labelStyle(.titleAndIcon)
                    .help("Installed on \(date)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHighlighted ?
                    ThemeColors.shared(for: colorScheme).secondaryBG.opacity(0.9) :
                    ThemeColors.shared(for: colorScheme).secondaryBG.opacity(isRoot ? 0.7 : isHovered ? 0.65 : 0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isHighlighted ? ThemeColors.shared(for: colorScheme).accent.opacity(0.6) : .clear, lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens package details")
        .contentShape(Rectangle())
        .onTapGesture {
            let searchResult = convertToSearchResult(package)
            onPackageSelected(searchResult, package.isCask)
        }
    }

    private var helpText: String {
        var parts = [package.name]
        if let version = package.version { parts.append("version \(version)") }
        if let date = package.formattedInstalledDate { parts.append("installed \(date)") }
        parts.append(package.installedOnRequest ? "installed by hand" : "pulled in as a dependency")
        if !package.dependencies.isEmpty {
            parts.append("\(package.dependencies.count) direct, \(transitiveDepCount()) total dependencies")
        }
        return parts.joined(separator: " · ")
    }

    private var accessibilityText: String {
        var parts = [package.label]
        if let version = package.version { parts.append(version) }
        if let date = package.formattedInstalledDate { parts.append("installed \(date)") }
        parts.append(package.installedOnRequest ? "installed by hand" : "pulled in as a dependency")
        return parts.joined(separator: ", ")
    }

    /// Reuse the details sidebar: build the HomebrewSearchResult the sidebar expects
    private func convertToSearchResult(_ package: BrewGraphPackage) -> HomebrewSearchResult {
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

// MARK: - Missing Dependency Node

private struct GraphMissingNodeView: View {
    let name: String
    let colorScheme: ColorScheme

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 13))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                .frame(width: 16)

            Text(name)
                .font(.subheadline)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .help("Dependency not found under the current Homebrew prefix (may be provided by macOS)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), dependency not installed")
    }
}