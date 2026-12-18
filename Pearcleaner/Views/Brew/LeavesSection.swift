//
//  LeavesSection.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 12/02/26.
//

import SwiftUI
import AlinFoundation

/// Filter modes for the manually-installed list
enum LeavesFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case formulae = "Formulae"
    case casks = "Casks"
    case outdated = "Outdated"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .formulae: return "terminal"
        case .casks: return "shippingbox"
        case .outdated: return "arrow.triangle.2.circlepath"
        }
    }
}

enum LeavesSortOption: String, CaseIterable, Identifiable {
    case name = "Name"
    case date = "Install Date"
    case size = "Size"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .name: return "list.bullet"
        case .date: return "calendar"
        case .size: return "arrow.up.arrow.down"
        }
    }

    /// Direction each key showed before the direction toggle existed:
    /// name was A-to-Z, install date and size were biggest/newest first.
    var defaultDirection: SortDirection {
        switch self {
        case .name: .ascending
        case .date, .size: .descending
        }
    }
}

/// Lists packages installed by hand (formulae with installed_on_request plus all casks)
struct LeavesSection: View {
    let onPackageSelected: (HomebrewSearchResult, Bool) -> Void

    @EnvironmentObject var brewManager: HomebrewManager
    @EnvironmentObject var appState: AppState
    @Environment(\.colorScheme) var colorScheme
    @State private var searchQuery: String = ""
    @State private var filter: LeavesFilter = .all
    @State private var sortOption: LeavesSortOption = .name
    // Key change resets it to the key's defaultDirection, the fixed order
    // that key showed before the toggle existed.
    @State private var sortDirection: SortDirection = .ascending
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @AppStorage("settings.general.confirmAlert") private var confirmAlert: Bool = false

    init(onPackageSelected: @escaping (HomebrewSearchResult, Bool) -> Void, filter: LeavesFilter = .all, sortOption: LeavesSortOption = .name) {
        self.onPackageSelected = onPackageSelected
        _filter = State(initialValue: filter)
        _sortOption = State(initialValue: sortOption)
    }

    /// Leaves: formulae the user asked for by name plus every cask
    private var leafPackages: [InstalledPackage] {
        LeavesEngine.leafPackages(
            formulae: brewManager.installedFormulae,
            casks: brewManager.installedCasks
        )
    }

    private var filteredLeaves: [InstalledPackage] {
        LeavesEngine.filter(
            leafPackages,
            filter: filter,
            query: searchQuery,
            outdatedNames: Set(brewManager.outdatedPackagesMap.keys)
        )
    }

    private var sortedLeaves: [InstalledPackage] {
        LeavesEngine.sort(filteredLeaves, by: sortOption, direction: sortDirection)
    }

    private var resultsCountText: String {
        LeavesEngine.resultsCount(shown: filteredLeaves.count, total: leafPackages.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header with search and filters
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    TextField("Search...", text: $searchQuery)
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

                Picker("", selection: $filter) {
                    ForEach(LeavesFilter.allCases) { option in
                        Label(option.rawValue, systemImage: option.icon)
                            .tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                // Sort menu
                Menu {
                    ForEach(LeavesSortOption.allCases) { option in
                        Button {
                            sortOption = option
                        } label: {
                            Label(option.rawValue, systemImage: option.systemImage)
                        }
                    }
                } label: {
                    Label(sortOption.rawValue, systemImage: sortOption.systemImage)
                        .font(.caption)
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.plain)
                .fixedSize()
                .help("Sort by \(sortOption.rawValue)")

                SortDirectionToggle(direction: $sortDirection)
                    .onChange(of: sortOption) { newOption in
                        sortDirection = newOption.defaultDirection
                    }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 10)

            // Count bar
            HStack {
                Text(resultsCountText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                if brewManager.isLoadingPackages {
                    Text("Loading...")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            // List content
            if brewManager.isLoadingPackages && sortedLeaves.isEmpty {
                VStack(alignment: .center, spacing: 10) {
                    Spacer()
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("Loading packages...")
                        .font(.title2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if brewManager.installedFormulae.isEmpty && brewManager.installedCasks.isEmpty && !brewManager.isLoadingPackages {
                VStack(alignment: .center, spacing: 15) {
                    Spacer()
                    Image(systemName: "leaf")
                        .font(.system(size: 50))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Text("No packages installed by hand")
                        .font(.title2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Text("Packages you install yourself will show up here")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if sortedLeaves.isEmpty && !brewManager.isLoadingPackages {
                VStack(alignment: .center, spacing: 15) {
                    Spacer()
                    Image(systemName: "exclamationmark.magnifyingglass")
                        .font(.system(size: 50))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Text("No results found")
                        .font(.title2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Text("Try a different search term or filter")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(sortedLeaves) { package in
                            LeavesRowView(
                                package: package,
                                onInfoTapped: {
                                    let searchResult = LeavesEngine.convertToSearchResult(package, sortedApps: AppState.shared.sortedApps)
                                    onPackageSelected(searchResult, package.isCask)
                                },
                                brewManager: brewManager,
                                colorScheme: colorScheme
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
            // Trigger load if Browse never ran (e.g. deep link straight to Leaves)
            // Skip under XCTest: loadInstalledPackages shells out to brew list and
            // the test host has no real Homebrew workflow to serve it.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            if !brewManager.hasLoadedInstalledPackages {
                await brewManager.loadInstalledPackages()
            }
        }
    }
}

// MARK: - Leaf Row View

struct LeavesRowView: View {
    let package: InstalledPackage
    let onInfoTapped: () -> Void
    let brewManager: HomebrewManager
    let colorScheme: ColorScheme

    @EnvironmentObject var appState: AppState
    @AppStorage("settings.general.confirmAlert") private var confirmAlert: Bool = false
    @State private var isHovered: Bool = false
    @State private var isUninstalling: Bool = false
    @State private var showUninstallAlert: Bool = false
    @State private var uninstallError: String?
    @State private var showUninstallError: Bool = false

    /// Package names that depend on this one, from the dependency graph when loaded
    private var dependents: [String] {
        GraphEngine.dependents(of: package.name, in: brewManager.dependencyGraph)
    }

    private var isOutdated: Bool {
        LeavesEngine.isOutdated(package, outdatedNames: Set(brewManager.outdatedPackagesMap.keys))
    }

    private var outdatedVersions: OutdatedVersionInfo? {
        brewManager.getOutdatedVersions(for: package.name)
    }

    private var appIcon: NSImage? {
        guard package.isCask else { return nil }
        let shortName = package.name.components(separatedBy: "/").last ?? package.name
        if let app = AppState.shared.sortedApps.first(where: { $0.cask == package.name || $0.cask == shortName }) {
            return app.appIcon
        }
        return nil
    }

    private var displayedName: String {
        LeavesEngine.displayedName(for: package, sortedApps: AppState.shared.sortedApps)
    }

    private func performUninstall() {
        Task { @MainActor in
            isUninstalling = true
            defer { isUninstalling = false }

            do {
                try await brewManager.controller.uninstallPackage(name: package.name, ignoreDependencies: package.isCask ? false : true)
                await brewManager.refreshSpecificPackages([package.name])
            } catch {
                uninstallError = error.localizedDescription
                showUninstallError = true
                printOS("Error uninstalling \(package.name): \(error)")
            }
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Package icon
            if let icon = appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)
            } else {
                ZStack {
                    Circle()
                        .fill((package.isCask ? Color.purple : Color.green).opacity(0.2))
                        .frame(width: 40, height: 40)

                    Image(systemName: package.isCask ? "macwindow" : "terminal")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(package.isCask ? .purple : .green)
                }
            }

            // Name, version, description
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(displayedName)
                        .font(.headline)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                    if isOutdated, let versions = outdatedVersions {
                        (Text(verbatim: "(")
                            .foregroundColor(ThemeColors.shared(for: colorScheme).secondaryText) +
                        Text(verbatim: versions.installed)
                            .foregroundColor(.orange) +
                        Text(verbatim: " → ")
                            .foregroundColor(ThemeColors.shared(for: colorScheme).secondaryText) +
                        Text(verbatim: versions.available)
                            .foregroundColor(.green) +
                        Text(verbatim: ")")
                            .foregroundColor(ThemeColors.shared(for: colorScheme).secondaryText))
                            .font(.footnote)
                    } else if let version = package.version {
                        Text(verbatim: "(\(version.stripBrewRevisionSuffix()))")
                            .font(.footnote)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }

                    if let tap = package.tap, tap != "homebrew/core", tap != "homebrew/cask" {
                        Image(systemName: "spigot")
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                            .help("Installed from tap: \(tap)")
                    }
                }

                if let description = package.description {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        .lineLimit(2)
                }
            }

            Spacer()

            // Install date and size
            VStack(alignment: .trailing, spacing: 2) {
                if let installedDate = package.formattedInstalledDate {
                    Label(installedDate, systemImage: "calendar")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        .help("Installed on \(installedDate)")
                }

                if let size = package.size {
                    Text(size)
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
            }

            // Actions
            if isUninstalling {
                HStack(spacing: 6) {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("Uninstalling...")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
            } else {
                Button("Uninstall") {
                    if confirmAlert {
                        showUninstallAlert = true
                    } else {
                        performUninstall()
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .accessibilityLabel("Uninstall \(displayedName)")

                Button {
                    onInfoTapped()
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                }
                .buttonStyle(.plain)
                .help("Show package details")
                .accessibilityLabel("Details for \(displayedName)")
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ?
                    ThemeColors.shared(for: colorScheme).secondaryBG.opacity(0.8) :
                    ThemeColors.shared(for: colorScheme).secondaryBG
                )
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                isHovered = hovering
            }
        }
        .alert("Uninstall \(displayedName)?", isPresented: $showUninstallAlert) {
            Button("Uninstall", role: .destructive) {
                performUninstall()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if dependents.isEmpty {
                Text("This will remove the package from your system.")
            } else {
                Text("This will remove the package from your system. \(dependents.count) installed package\(dependents.count == 1 ? "" : "s") depend\(dependents.count == 1 ? "s" : "") on it: \(dependents.joined(separator: ", ")).")
            }
        }
        .alert("Couldn't uninstall \(displayedName)", isPresented: $showUninstallError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(uninstallError ?? "An unknown error occurred.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(displayedName), installed \(package.formattedInstalledDate ?? "date unknown")")
    }
}