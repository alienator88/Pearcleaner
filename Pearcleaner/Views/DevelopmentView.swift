//
//  DevelopmentView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 11/15/24.
//
import SwiftUI
import AlinFoundation

struct EnvironmentCleanerView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var devEngine: DevEnvAnalysisEngine
    @Environment(\.colorScheme) var colorScheme
    @ObservedObject private var consoleManager = GlobalConsoleManager.shared
    @State private var selectedPaths: Set<String> = []
    @State private var searchText: String = ""
    @State private var collapsedCategories: Set<String> = []
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    @AppStorage("settings.development.sortOption") private var devSortOption: DevSortOption = .name
    // Development list direction. Key change resets it to the key's
    // defaultDirection (the fixed order that key showed before toggles),
    // so the direction never lies about what a fresh key selection shows.
    @AppStorage("settings.development.sortDirection") private var devSortDirection: SortDirection =
        .ascending
    // True once the user has flipped the toggle (or changed key, which also
    // writes the key's default). Until then every launch snaps the direction
    // to the key's defaultDirection, so the upgrade that installs the toggle
    // keeps the exact order each key showed before.
    @AppStorage("settings.development.sortDirectionTouched") private var directionTouched = false
    @State private var vmGroupsByTool: [String: [VMContainerGroup]] = [:]
    @State private var vmScanActive = false
    @State private var vmScanNeedsRefresh = false
    @State private var notFoundCollapsed = true

    // MARK: - Data from the engine

    /// Environment groups with measured entries.
    private var analyzedEnvironments: [DevEnvironmentAnalysis] {
        devEngine.environmentNames
            .compactMap { devEngine.results[$0] }
            .filter { env in env.entries.contains { $0.exists } }
    }

    /// Every analyzed environment, including ones whose paths are all
    /// missing from disk: feeds the merged "All" list so those sections
    /// can park under the Not Found bucket instead of vanishing.
    private var allAnalyzedEnvironments: [DevEnvironmentAnalysis] {
        devEngine.environmentNames.compactMap { devEngine.results[$0] }
    }

    /// Group-level sort: the same rule the rows use, applied to each
    /// section's aggregate. Size sorts the biggest artifacts first,
    /// name/folder sort alphabetically, age sorts the oldest first.
    private func compareSections(_ lhs: VMContainerPresentation.MergedSection, _ rhs: VMContainerPresentation.MergedSection) -> Bool {
        // Direction applies to the primary comparison only; the name
        // tiebreak keeps ascending order in both directions.
        switch devSortOption {
        case .size:
            if lhs.totalSize != rhs.totalSize { return devSortDirection.applied(to: lhs.totalSize < rhs.totalSize) }
        case .age:
            switch (lhs.newestModified, rhs.newestModified) {
            case let (leftDate?, rightDate?):
                if leftDate != rightDate { return devSortDirection.applied(to: leftDate < rightDate) }
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
        case .name, .folder:
            break
        }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    /// Path-row sort inside one section. Direction applies to the primary
    /// comparison only; ties keep their pre-toggle order.
    private func sortedEntries(_ entries: [DevPathAnalysis]) -> [DevPathAnalysis] {
        entries.sorted { left, right in
            switch devSortOption {
            case .name:
                break
            case .size:
                if left.sizeBytes != right.sizeBytes {
                    return devSortDirection.applied(to: left.sizeBytes < right.sizeBytes)
                }
            case .age:
                switch (left.modifiedDate, right.modifiedDate) {
                case let (leftDate?, rightDate?):
                    if leftDate != rightDate { return devSortDirection.applied(to: leftDate < rightDate) }
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            case .folder:
                let leftFolder = (left.rawPath as NSString).deletingLastPathComponent
                let rightFolder = (right.rawPath as NSString).deletingLastPathComponent
                if leftFolder != rightFolder {
                    return devSortDirection.applied(to:
                        leftFolder.localizedCaseInsensitiveCompare(rightFolder) == .orderedAscending)
                }
            }
            return left.rawPath.localizedCaseInsensitiveCompare(right.rawPath) == .orderedAscending
        }
    }

    private func filteredEntries(_ entries: [DevPathAnalysis]) -> [DevPathAnalysis] {
        guard !searchText.isEmpty else { return entries }
        return entries.filter { $0.rawPath.localizedCaseInsensitiveContains(searchText) }
    }

    /// Search trimmed of whitespace; blank never filters.
    private var searchIsActive: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Paths of one environment as the selection toolbar and env menu see them.
    private func availablePaths(for environment: DevEnvironmentAnalysis) -> [String] {
        filteredEntries(environment.entries).map(\.rawPath)
    }

    /// Name selected in the toolbar environment menu; "All" keeps the
    /// whole merged list.
    private var selectedName: String {
        appState.selectedEnvironment?.name ?? "All"
    }

    /// Sections the list renders for the current selection: catalog paths
    /// merged with the tool's VM/container entities by name, filtered by
    /// search and sorted by the shared rule.
    private var displayedSections: [VMContainerPresentation.MergedSection] {
        let loadingTools = vmScanActive
            ? VMContainerScanner.toolKeys.filter { vmGroupsByTool[$0] == nil }
            : []
        let environments: [DevEnvironmentAnalysis]
        var groupsByTool = vmGroupsByTool
        if selectedName == "All" {
            environments = allAnalyzedEnvironments
        } else {
            // One tool's section only: its catalog entries plus its entities.
            environments = devEngine.results[selectedName].map { [$0] } ?? []
            groupsByTool = vmGroupsByTool[selectedName].map { [selectedName: $0] } ?? [:]
        }
        let merged = VMContainerPresentation.mergedSections(
            environments: environments,
            groupsByTool: groupsByTool,
            loadingTools: selectedName == "All" ? loadingTools : []
        )
        let search = searchText.trimmingCharacters(in: .whitespaces)
        return VMContainerPresentation.filteredSections(merged, search: search)
            .sorted { compareSections($0, $1) }
    }

    /// Sections with content on disk or from the VM scanner, in sorted order.
    private var normalSections: [VMContainerPresentation.MergedSection] {
        displayedSections.filter { !$0.isNotFound }
    }

    /// Sections whose every path is missing, parked at the end of the list.
    private var notFoundSections: [VMContainerPresentation.MergedSection] {
        displayedSections.filter { $0.isNotFound }
    }

    private func refreshVMScan() {
        guard !vmScanActive else {
            vmScanNeedsRefresh = true
            return
        }
        vmScanNeedsRefresh = false
        vmScanActive = true
        VMContainerScanner.scanStreaming(
            onResult: { tool, groups in
                vmGroupsByTool[tool] = groups
            },
            onComplete: {
                vmScanActive = false
                appState.devVMGroupsByTool = vmGroupsByTool
                appState.devVMScanDone = Date()
                let detected = VMContainerPresentation.detectedToolCount(for: vmGroupsByTool)
                if detected > 0 {
                    GlobalConsoleManager.shared.appendOutput("✓ Scanned VM and container runtimes (\(detected) tool\(detected == 1 ? "" : "s") detected)\n", source: CurrentPage.development.title)
                }
                if vmScanNeedsRefresh {
                    refreshVMScan()
                }
            }
        )
    }

    /// One merged section's collapsible box: path rows first, then the
    /// tool's VM/container entity groups, one header, one aggregate size.
    private func mergedSectionBox(_ section: VMContainerPresentation.MergedSection) -> some View {
        let isCollapsed = collapsedCategories.contains(section.name)
        let sectionEntries = sortedEntries(section.entries)

        return GroupBox {
            if !isCollapsed {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(sectionEntries) { entry in
                        PathRowView(
                            entry: entry,
                            isSelected: Binding(
                                get: { selectedPaths.contains(entry.rawPath) },
                                set: { isSelected in
                                    if isSelected {
                                        selectedPaths.insert(entry.rawPath)
                                    } else {
                                        selectedPaths.remove(entry.rawPath)
                                    }
                                }
                            )
                        ) {
                            refreshPaths(force: true)
                            selectedPaths.remove(entry.rawPath)
                        }
                        .transition(.opacity.combined(with: .slide))
                    }

                    ForEach(section.groups) { group in
                        VMContainerGroupContentView(group: group, sortOption: devSortOption, sortDirection: devSortDirection) {
                            refreshVMScan()
                        }
                    }

                    if section.isVMLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                                .scaleEffect(0.7)
                            Text("Scanning VM and container runtimes...")
                                .font(.caption)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .groupBoxStyle(.collapsible(
            icon: section.icon,
            title: section.name,
            count: section.rowCount,
            isCollapsed: isCollapsed,
            isLoading: section.isVMLoading && section.rowCount == 0,
            selection: sectionSelection(section),
            onToggle: {
                if isCollapsed {
                    collapsedCategories.remove(section.name)
                } else {
                    collapsedCategories.insert(section.name)
                }
            }
        ))
        .overlay(alignment: .trailing) {
            Text(verbatim: formatBytes(section.totalSize))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                .padding(.trailing, 8)
        }
    }

    /// Header checkbox wiring for one section: checked when every
    /// selectable row is selected, indeterminate when only some are.
    private func sectionSelection(_ section: VMContainerPresentation.MergedSection) -> CollapsibleGroupBoxStyle.Selection? {
        let selectable = section.entries.filter(\.exists)
        guard !selectable.isEmpty else { return nil }
        let isSelected = selectable.allSatisfy { selectedPaths.contains($0.rawPath) }
        let isIndeterminate = !isSelected && selectable.contains { selectedPaths.contains($0.rawPath) }
        return CollapsibleGroupBoxStyle.Selection(
            isSelected: isSelected,
            isIndeterminate: isIndeterminate,
            help: isSelected ? "Deselect all paths in \(section.name)" : "Select all paths in \(section.name)",
            onToggle: {
                if isSelected {
                    selectedPaths.subtract(selectable.map(\.rawPath))
                } else {
                    selectedPaths.formUnion(selectable.map(\.rawPath))
                }
            }
        )
    }

    /// Row count across the rendered sections ("All" = every section's rows).
    private var displayedRowCount: Int {
        displayedSections.reduce(0) { $0 + $1.rowCount }
    }

    /// The environment selected in the toolbar menu, resolved against engine
    /// results. "All" is synthesized from every analyzed group.
    private var selectedEnvironmentAnalysis: DevEnvironmentAnalysis? {
        guard let selected = appState.selectedEnvironment else { return nil }
        if selected.name == "All" {
            guard !analyzedEnvironments.isEmpty else { return nil }
            return DevEnvironmentAnalysis(
                name: "All",
                entries: analyzedEnvironments.flatMap(\.entries)
            )
        }
        return devEngine.results[selected.name]
    }

    // MARK: - Refresh

    private func refreshPaths(force: Bool = false) {
        if force {
            devEngine.cancel()
        }
        devEngine.analyzeIfNeeded()
    }

    /// Drops selections whose path measurably vanished in the latest analysis,
    /// so the toolbar count never offers to delete folders that no longer
    /// exist. Only runs when the engine is idle: mid-scan results only hold
    /// finished environments, and pruning against them would wipe valid
    /// selections from environments still being measured.
    private func pruneStaleSelection() {
        guard !devEngine.isRunning, let selected = selectedEnvironmentAnalysis else { return }
        let gone = selected.entries.filter { !$0.exists }.map(\.rawPath)
        let stale = selectedPaths.intersection(gone)
        if !stale.isEmpty {
            selectedPaths.subtract(stale)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            // Search bar
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                TextField("Search...", text: $searchText)
                    .textFieldStyle(.plain)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
            .controlGroup(Capsule(style: .continuous), level: .primary)
            .padding(.top, 5)

            if appState.selectedEnvironment != nil {
                statsHeader

                let workspaceIDEs = ["VS Code", "Cursor", "Zed"]
                let packageManagers = ["Pip"]

                if workspaceIDEs.contains(selectedName) {
                    WorkspaceStorageCleanerView(ideName: selectedName)
                        .id(selectedName)
                        .padding(.bottom, 10)
                } else if packageManagers.contains(selectedName) {
                    PipPackageCleanerView()
                        .id(selectedName)
                        .padding(.bottom, 10)
                }

                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(normalSections) { section in
                            mergedSectionBox(section)
                        }

                        if !notFoundSections.isEmpty {
                            GroupBox {
                                if !notFoundCollapsed {
                                    ForEach(notFoundSections) { section in
                                        mergedSectionBox(section)
                                    }
                                }
                            } .groupBoxStyle(.collapsible(
                                icon: nil,
                                title: "Not Found",
                                count: notFoundSections.count,
                                isCollapsed: notFoundCollapsed,
                                onToggle: { notFoundCollapsed.toggle() }
                            ))
                        }

                        if devEngine.isRunning && analyzedEnvironments.isEmpty {
                            GroupBox {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("Analyzing dev environments...")
                                        .font(.callout)
                                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                            }
                        } else if displayedSections.isEmpty && searchIsActive {
                            Text("No results found for \(searchText)")
                                .font(.callout)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 20)
                        } else if displayedSections.isEmpty && vmScanActive {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .scaleEffect(0.7)
                                Text("Scanning VM and container runtimes...")
                                    .font(.caption)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                        }
                    }
                }
                .scrollIndicators(scrollIndicators ? .automatic : .never)
            } else {
                VStack(alignment: .center) {
                    Spacer()
                    Text("Select an environment to view stored cache")
                        .font(.title2)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .safeAreaInset(edge: .bottom) {
            if !selectedPaths.isEmpty {
                // Show selection toolbar only when items are selected
                if let selectedEnvironment = selectedEnvironmentAnalysis, !selectedEnvironment.entries.isEmpty {
                    HStack {
                        Spacer()

                        HStack(spacing: 10) {
                            let selectablePaths = selectedEnvironment.name == "All" ?
                                analyzedEnvironments.flatMap { availablePaths(for: $0) } :
                                availablePaths(for: selectedEnvironment)

                            Button(selectedPaths.count == selectablePaths.count ? "Deselect All" : "Select All") {
                                if selectedPaths.count == selectablePaths.count {
                                    selectedPaths.removeAll()
                                } else {
                                    selectedPaths = Set(selectablePaths)
                                }
                            }
                            .buttonStyle(ControlGroupButtonStyle(
                                foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                shape: Capsule(style: .continuous),
                                level: .primary,
                                skipControlGroup: true
                            ))

                            Divider().frame(height: 10)

                            Button("Delete \(selectedPaths.count) Selected Folders") {
                                showCustomAlert(title: "Warning", message: "This will delete \(selectedPaths.count) selected folders. Are you sure?", style: .warning, onOk: {
                                    GlobalConsoleManager.shared.appendOutput("Starting deletion of \(selectedPaths.count) development folder(s)...\n", source: CurrentPage.development.title)
                                    let urls = selectedPaths.flatMap { rawPath -> [URL] in
                                        expandForDeletion(rawPath).map { URL(fileURLWithPath: $0) }
                                    }
                                    let bundleName = "Development - Folders (\(selectedPaths.count))"
                                    let _ = FileManagerUndo.shared.deleteFiles(at: urls, bundleName: bundleName)
                                    GlobalConsoleManager.shared.appendOutput("✓ Completed deletion of \(selectedPaths.count) folder(s)\n", source: CurrentPage.development.title)
                                    selectedPaths.removeAll()
                                    refreshPaths(force: true)
                                })
                            }
                            .buttonStyle(ControlGroupButtonStyle(
                                foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                shape: Capsule(style: .continuous),
                                level: .primary,
                                skipControlGroup: true
                            ))

                            Divider().frame(height: 10)

                            Button("Delete \(selectedPaths.count) Selected Contents") {
                                showCustomAlert(title: "Warning", message: "This will delete the contents of \(selectedPaths.count) folders. Are you sure?", style: .warning, onOk: {
                                    GlobalConsoleManager.shared.appendOutput("Starting deletion of contents from \(selectedPaths.count) folder(s)...\n", source: CurrentPage.development.title)
                                    var allContentURLs: [URL] = []
                                    let fm = FileManager.default
                                    for rawPath in selectedPaths {
                                        for expanded in expandForDeletion(rawPath) {
                                            if let contents = try? fm.contentsOfDirectory(atPath: expanded) {
                                                for item in contents {
                                                    let itemPath = (expanded as NSString).appendingPathComponent(item)
                                                    allContentURLs.append(URL(fileURLWithPath: itemPath))
                                                }
                                            }
                                        }
                                    }
                                    if !allContentURLs.isEmpty {
                                        let bundleName = "Development - Contents (\(selectedPaths.count))"
                                        let _ = FileManagerUndo.shared.deleteFiles(at: allContentURLs, bundleName: bundleName)
                                        GlobalConsoleManager.shared.appendOutput("✓ Completed deletion of contents\n", source: CurrentPage.development.title)
                                    }
                                    selectedPaths.removeAll()
                                    refreshPaths(force: true)
                                })
                            }
                            .buttonStyle(ControlGroupButtonStyle(
                                foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                shape: Capsule(style: .continuous),
                                level: .primary,
                                skipControlGroup: true
                            ))
                        }
                        .controlGroup(Capsule(style: .continuous), level: .primary)

                        Spacer()
                    }
                    .padding([.horizontal, .bottom])
                }
            }
        }
        .onAppear {
            // Keep the default "All" selection; a completed or running scan
            // is shown as-is, no restart on every page visit.
            if appState.selectedEnvironment == nil {
                appState.selectedEnvironment = PathEnv(name: "All", paths: [])
            }
            if !devEngine.hasCompletedOnce {
                devEngine.analyzeIfNeeded()
            }
            if appState.devVMScanDone == nil {
                refreshVMScan()
            } else if !vmScanActive {
                vmGroupsByTool = appState.devVMGroupsByTool
            }
            // Upgrade installing the toggle must look exactly like before:
            // until the user flips anything, the persisted direction yields
            // to the key's defaultDirection. Once touched, the user's choice
            // survives relaunches.
            if !directionTouched {
                devSortDirection = devSortOption.defaultDirection
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DevelopmentViewShouldRefresh"))) { _ in
            refreshPaths(force: true)
            refreshVMScan()
        }
        .onChange(of: devEngine.isRunning) { running in
            if !running {
                pruneStaleSelection()
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            TahoeToolbarItem(placement: .navigation) {
                VStack(alignment: .leading){
                    Text("Development Environments").foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText).font(.title2).fontWeight(.bold)
                    Text("Clean stored files and cache for common IDEs")
                        .font(.callout).foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
            }

            ToolbarItem { Spacer() }

            TahoeToolbarItem(isGroup: true) {
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        consoleManager.showConsole.toggle()
                    }
                } label: {
                    Label("Console", systemImage: consoleManager.showConsole ? "terminal.fill" : "terminal")
                }
                .help("Toggle console output")

                Menu {
                    ForEach(devEngine.environmentNames, id: \.self) { name in
                        let count = devEngine.results[name]?.entries.filter(\.exists).count ?? 0
                        Group {
                            if count == 0 && (devEngine.isRunning || !devEngine.hasCompletedOnce) {
                                Text(verbatim: "\(name) (...)")
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                            } else {
                                Button {
                                    appState.selectedEnvironment = PathEnv(name: name, paths: [])
                                    selectedPaths.removeAll()
                                } label: {
                                    Text(verbatim: "\(name) (\(count))")
                                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                                }
                            }
                        }
                    }

                    // VM/container tools the catalog does not cover land here
                    // once the scan has reported content, so selecting one shows
                    // its entities like any other environment.
                    let vmOnlyTools = Array(Set(vmGroupsByTool.keys))
                        .filter {
                            !devEngine.environmentNames.contains($0)
                                && !(vmGroupsByTool[$0] ?? []).isEmpty
                        }
                        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                    ForEach(vmOnlyTools, id: \.self) { tool in
                        let count = vmGroupsByTool[tool]?.flatMap(\.items).count ?? 0
                        Button {
                            appState.selectedEnvironment = PathEnv(name: tool, paths: [])
                            selectedPaths.removeAll()
                        } label: {
                            Text(verbatim: "\(tool) (\(count))")
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                        }
                    }
                } label: {
                    Label(appState.selectedEnvironment?.name ?? "Select Environment", systemImage: "list.bullet")
                }
                .labelStyle(.titleAndIcon)
                .menuIndicator(.hidden)

                Menu {
                    ForEach(DevSortOption.allCases, id: \.self) { option in
                        Button {
                            devSortOption = option
                        } label: {
                            Label(option.title, systemImage: option.systemImage)
                        }
                    }
                } label: {
                    Label(devSortOption.title, systemImage: devSortOption.systemImage)
                }
                .labelStyle(.titleAndIcon)
                .menuIndicator(.hidden)
                .help("Sort environments and paths by name, size, age or folder")

                SortDirectionToggle(direction: $devSortDirection)
                    .onChange(of: devSortOption) { newOption in
                        // New key, new natural order: reset to the fixed direction
                        // that key showed before the toggle existed.
                        devSortDirection = newOption.defaultDirection
                    }
                    .onChange(of: devSortDirection) { _ in
                        // Direction writes count as touched: the user flipped the
                        // toggle, or a key change wrote the key's default (the
                        // onAppear snap would write it anyway).
                        directionTouched = true
                    }

                Button {
                    refreshPaths(force: true)
                    refreshVMScan()
                } label: {
                    Label("Refresh", systemImage: "arrow.counterclockwise")
                }

            }
        }
    }

    /// Concrete filesystem paths for a catalog path (wildcards expanded).
    private func expandForDeletion(_ rawPath: String) -> [String] {
        if let analysis = devEngine.results[appState.selectedEnvironment?.name ?? ""]?.entries.first(where: { $0.rawPath == rawPath }) {
            return analysis.resolvedPaths
        }
        // "All" selection or a path from another environment: look it up
        // across every analyzed environment.
        for environment in analyzedEnvironments {
            if let entry = environment.entries.first(where: { $0.rawPath == rawPath }) {
                return entry.resolvedPaths
            }
        }
        return [NSString(string: rawPath).expandingTildeInPath]
    }

    @ViewBuilder
    private var statsHeader: some View {
        HStack {
            Text("\(displayedRowCount) path\(displayedRowCount == 1 ? "" : "s")")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

            if devEngine.isRunning {
                HStack(spacing: 4) {
                    Text("Analyzing \(devEngine.completedCount)/\(devEngine.totalCount)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    ProgressView(value: devEngine.totalCount > 0 ? Double(devEngine.completedCount) / Double(devEngine.totalCount) : 0)
                        .frame(width: 60)
                        .controlSize(.mini)
                }
            }

            if let lastCompleted = devEngine.lastCompleted, !devEngine.isRunning {
                TimelineView(.periodic(from: lastCompleted, by: 1.0)) { _ in
                    Text("Updated \(formatRelativeTime(lastCompleted))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
            }

            Spacer()
        }
        .padding(.vertical)
    }
}


struct PathRowView: View {
    @EnvironmentObject var devEngine: DevEnvAnalysisEngine
    @Environment(\.colorScheme) var colorScheme
    let entry: DevPathAnalysis
    @Binding var isSelected: Bool
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !entry.resolvedPaths.isEmpty {
                ForEach(entry.resolvedPaths, id: \.self) { matchedPath in
                    HStack(spacing: 15) {
                        // Selection checkbox - OUTSIDE the background
                        Button(action: { isSelected.toggle() }) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? .blue : ThemeColors.shared(for: colorScheme).secondaryText)
                                .font(.title3)
                        }
                        .buttonStyle(.plain)

                        // Content with background
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Button {
                                    openInFinder(matchedPath)
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)

                                matchedPath.pathWithArrows()
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                                    .font(.headline)

                                Spacer()

                                Text(verbatim: formatByte(size: perPathSize(matchedPath)).human)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                                HStack(spacing: 10) {
                                    Button("Delete Folder") {
                                        deleteFolder(matchedPath)
                                    }
                                    .buttonStyle(.borderless)
                                    .controlSize(.mini)
                                    .foregroundStyle(.red)
                                    .help("Delete the folder")

                                    Divider().frame(height: 10)

                                    Button("Delete Contents") {
                                        deleteFolderContents(matchedPath)
                                    }
                                    .buttonStyle(.borderless)
                                    .controlSize(.mini)
                                    .foregroundStyle(.red)
                                    .disabled(entry.isEmptyFolder(atResolved: matchedPath))
                                    .help("Delete all files within this folder")
                                }

                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(ThemeColors.shared(for: colorScheme).secondaryBG.clipShape(RoundedRectangle(cornerRadius: 8)))
                    }
                }
            } else {
                HStack {
                    Text(expandTilde(entry.rawPath))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    Spacer()
                    Text("Not Found")
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(ThemeColors.shared(for: colorScheme).secondaryBG.clipShape(RoundedRectangle(cornerRadius: 8)))
            }
        }
    }

    /// Size of one concrete resolved path, straight from the engine's
    /// measurements. No disk walk here: the engine already sized every
    /// resolved path while scanning off the main thread.
    private func perPathSize(_ matchedPath: String) -> Int64 {
        return entry.size(ofResolved: matchedPath)
    }

    private func expandTilde(_ path: String) -> String {
        return NSString(string: path).expandingTildeInPath
    }

    private func openInFinder(_ matchedPath: String) {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: matchedPath) {
            NSWorkspace.shared.open(URL(fileURLWithPath: matchedPath))
        }
    }

    private func deleteFolderContents(_ matchedPath: String) {
        let fileManager = FileManager.default
        do {
            let contents = try fileManager.contentsOfDirectory(atPath: matchedPath)
            var contentURLs: [URL] = []
            for item in contents {
                let itemPath = (matchedPath as NSString).appendingPathComponent(item)
                contentURLs.append(URL(fileURLWithPath: itemPath))
            }
            if !contentURLs.isEmpty {
                let folderName = (matchedPath as NSString).lastPathComponent
                let bundleName = "Development - \(folderName) Contents"
                let _ = FileManagerUndo.shared.deleteFiles(at: contentURLs, bundleName: bundleName)
            }
            onDelete()
        } catch {
            printOS("Error deleting contents of folder: \(error)")
        }
    }

    private func deleteFolder(_ matchedPath: String) {
        let folderName = (matchedPath as NSString).lastPathComponent
        let bundleName = "Development - \(folderName)"
        let url = URL(fileURLWithPath: matchedPath)
        let result = FileManagerUndo.shared.deleteFiles(at: [url], bundleName: bundleName)
        if result {
            onDelete()
        }
    }
}

struct WorkspaceStorageCleanerView: View {
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @Environment(\.colorScheme) var colorScheme
    let ideName: String
    @State private var orphanedWorkspaces: [OrphanedWorkspace] = []
    @State private var isScanning = false
    @State private var lastScanDate: Date?
    
    struct OrphanedWorkspace {
        let id = UUID()
        let name: String
        let path: String
        let folderPath: String
        let size: String
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "macwindow")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Workspace Storage Cleaner")
                        .font(.headline)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                    Text("Remove workspace storage for deleted project folders")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
                
                Spacer()
                
                Button(action: scanForOrphanedWorkspaces) {
                    HStack(spacing: 6) {
                        if isScanning {
                            ProgressView()
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "magnifyingglass")
                        }
                        Text(isScanning ? "Scanning..." : "Scan")
                    }
                }
                .disabled(isScanning)
                .controlSize(.small)
                .buttonStyle(.plain)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                .padding(.vertical, 8)
                .padding(.horizontal, 14)
                .controlGroup(Capsule(style: .continuous), level: .primary)
            }
            
            if !orphanedWorkspaces.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Found \(orphanedWorkspaces.count) orphaned workspace\(orphanedWorkspaces.count == 1 ? "" : "s")")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                        
                        Spacer()
                    }

                    ScrollView {
                        ForEach(orphanedWorkspaces, id: \.id) { workspace in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(workspace.name)
                                        .font(.caption)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                                    Text(verbatim: "\(workspace.folderPath)")
                                        .font(.caption)
                                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)

                                }

                                Spacer()

                                Text(workspace.size)
                                    .font(.caption2)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                                Button("Delete") {
                                    cleanOrphanedWorkspace(workspace)
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.mini)
                                .foregroundStyle(.red)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.1))
                            .cornerRadius(6)
                        }
                    }
                    .scrollIndicators(scrollIndicators ? .automatic : .never)
                    .frame(maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Spacer()

                        Button("Delete All") {
                            cleanAllOrphanedWorkspaces()
                        }
                        .disabled(isScanning)
                        .controlSize(.small)
                        .buttonStyle(.plain)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 14)
                        .controlGroup(Capsule(style: .continuous), level: .primary)

                        Button("Cancel") {
                            cancelWorkspaceCleanup()
                        }
                        .disabled(isScanning)
                        .controlSize(.small)
                        .buttonStyle(.plain)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 14)
                        .controlGroup(Capsule(style: .continuous), level: .primary)
                    }
                }
            } else if lastScanDate != nil {
                Text("No orphaned workspaces found")
                    .font(.caption)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    .italic()
            }
        }
        .padding()
        .background(ThemeColors.shared(for: colorScheme).primaryText.opacity(0.05))
        .cornerRadius(10)
    }
    
    private func scanForOrphanedWorkspaces() {
        isScanning = true
        orphanedWorkspaces = []
        
        Task {
            let found = await findOrphanedWorkspaces()
            
            await MainActor.run {
                self.orphanedWorkspaces = found
                self.lastScanDate = Date()
                self.isScanning = false
            }
        }
    }
    
    private func findOrphanedWorkspaces() async -> [OrphanedWorkspace] {
        let configPath = ideName == "VS Code" ? 
            "~/Library/Application Support/Code" : 
            "~/Library/Application Support/Cursor"
        
        let expandedPath = NSString(string: configPath).expandingTildeInPath
        let workspaceStoragePath = "\(expandedPath)/User/workspaceStorage"
        
        let fileManager = FileManager.default
        var orphaned: [OrphanedWorkspace] = []
        
        guard let workspaceDirs = try? fileManager.contentsOfDirectory(atPath: workspaceStoragePath) else {
            return orphaned
        }
        
        for workspaceDir in workspaceDirs {
            let workspacePath = "\(workspaceStoragePath)/\(workspaceDir)"
            let workspaceJsonPath = "\(workspacePath)/workspace.json"
            
            if fileManager.fileExists(atPath: workspaceJsonPath) {
                if let folderPath = extractFolderPath(from: workspaceJsonPath),
                   !fileManager.fileExists(atPath: folderPath) {
                    
                    let size = calculateDirectorySize(at: workspacePath)
                    
                    orphaned.append(OrphanedWorkspace(
                        name: workspaceDir,
                        path: workspacePath,
                        folderPath: folderPath,
                        size: size
                    ))
                }
            }
        }
        
        return orphaned
    }
    
    private func extractFolderPath(from workspaceJsonPath: String) -> String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: workspaceJsonPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let folder = json["folder"] as? String else {
            return nil
        }
        
        // Remove file:// prefix and decode URL encoding
        var cleanPath = folder.replacingOccurrences(of: "file://", with: "")
        cleanPath = cleanPath.removingPercentEncoding ?? cleanPath
        cleanPath = cleanPath.replacingOccurrences(of: "+", with: " ")
        
        return cleanPath
    }
    
    private func calculateDirectorySize(at path: String) -> String {
        let url = URL(fileURLWithPath: path)
        
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return "0 B"
        }
        
        var totalSize: Int64 = 0
        
        for case let fileURL as URL in enumerator {
            guard let resourceValues = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]),
                  let fileSize = resourceValues.fileSize,
                  let isDirectory = resourceValues.isDirectory,
                  !isDirectory else {
                continue
            }
            
            totalSize += Int64(fileSize)
        }
        
        return ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }
    
    private func cleanOrphanedWorkspace(_ workspace: OrphanedWorkspace) {
        let bundleName = "Development - Workspace (\(workspace.name))"
        let url = URL(fileURLWithPath: workspace.path)
        let result = FileManagerUndo.shared.deleteFiles(at: [url], bundleName: bundleName)
        if result {
            orphanedWorkspaces.removeAll { $0.id == workspace.id }
        }
    }

    private func cleanAllOrphanedWorkspaces() {
        let urls = orphanedWorkspaces.map { URL(fileURLWithPath: $0.path) }
        let bundleName = "Development - Workspaces (\(orphanedWorkspaces.count))"
        let result = FileManagerUndo.shared.deleteFiles(at: urls, bundleName: bundleName)
        if result {
            orphanedWorkspaces.removeAll()
        }
    }

    private func cancelWorkspaceCleanup() {
        orphanedWorkspaces = []
        lastScanDate = nil
        isScanning = false
    }
}

// MARK: - Pip Package Cleaner View

struct PipPackageCleanerView: View {
    @Environment(\.colorScheme) var colorScheme
    @State private var packages: [PipPackage] = []
    @State private var isScanning = false
    @State private var selectedPackages = Set<UUID>()
    @State private var lastScanDate: Date? = nil
    @State private var showAlert = false
    @State private var alertMessage = ""
    @State private var pythonPath: String = "/usr/bin/python3"
    @State private var sitePackages: [String] = []
    @State private var showFileImporter: Bool = false
    @State private var sortOption: PipSortOption = .name
    // Local like the key above (Pip sort is not persisted). Key change
    // resets it to the key's defaultDirection so a fresh key shows the
    // same fixed order it had before the toggle existed.
    @State private var pipSortDirection: SortDirection = .ascending

    struct PipPackage: Identifiable {
        let id = UUID()
        let name: String
        let version: String
        var size: String?
        var sizeBytes: Int64?
    }

    enum PipSortOption: String, CaseIterable {
        case name = "Name"
        case size = "Size"

        var systemImage: String {
            switch self {
            case .name: return "list.bullet"
            case .size: return "arrow.up.arrow.down"
            }
        }

        /// Direction each key showed before the toggle existed: name was
        /// A-to-Z, size was largest-first.
        var defaultDirection: SortDirection {
            switch self {
            case .name: .ascending
            case .size: .descending
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "shippingbox")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Pip Packages")
                        .font(.headline)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                    HStack(spacing: 6) {
                        Text("Python:")
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                        Text(pythonPath)
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Button {
                            showFileImporter = true
                        } label: {
                            Text("Change")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                        .controlSize(.small)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .controlGroup(Capsule(style: .continuous), level: .secondary)
                    }
                }

                Spacer()

                Button(action: {
                    Task {
                        await scanForInstalledPackages()
                    }
                }) {
                    HStack(spacing: 6) {
                        if isScanning {
                            ProgressView()
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(isScanning ? "Scanning..." : "Scan Packages")
                    }
                }
                .disabled(isScanning)
                .controlSize(.small)
                .buttonStyle(.plain)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                .padding(.vertical, 8)
                .padding(.horizontal, 14)
                .controlGroup(Capsule(style: .continuous), level: .primary)
            }

            if !packages.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(packages.count) package\(packages.count == 1 ? "" : "s") installed")
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                        Spacer()

                        Menu {
                            ForEach(PipSortOption.allCases, id: \.self) { option in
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
                        .menuIndicator(.hidden)
                        .buttonStyle(.plain)
                        .help("Sort by \(sortOption.rawValue)")

                        SortDirectionToggle(direction: $pipSortDirection)
                            .onChange(of: sortOption) { newOption in
                                pipSortDirection = newOption.defaultDirection
                            }


                        if !selectedPackages.isEmpty {
                            Button {
                                Task {
                                    await uninstallSelectedPackages()
                                }
                            } label: {
                                Label("Uninstall Selected (\(selectedPackages.count))", systemImage: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(ControlGroupButtonStyle(
                                foregroundColor: .red,
                                shape: Capsule(style: .continuous),
                                level: .secondary,
                                skipControlGroup: true
                            ))
                        }
                    }

                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(sortedPackages()) { package in
                                HStack(spacing: 12) {
                                    Button {
                                        if selectedPackages.contains(package.id) {
                                            selectedPackages.remove(package.id)
                                        } else {
                                            selectedPackages.insert(package.id)
                                        }
                                    } label: {
                                        Image(systemName: selectedPackages.contains(package.id) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(selectedPackages.contains(package.id) ? ThemeColors.shared(for: colorScheme).accent : ThemeColors.shared(for: colorScheme).secondaryText)
                                    }
                                    .buttonStyle(.plain)

                                    HStack(spacing: 6) {
                                        Text(verbatim: package.name)
                                            .font(.system(.body, design: .monospaced))
                                            .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                                        Text(verbatim: "v\(package.version)")
                                            .font(.caption)
                                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                    }

                                    Spacer()

                                    if let size = package.size {
                                        Text(size)
                                            .font(.caption)
                                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                    } else {
                                        Text("Calculating...")
                                            .font(.caption)
                                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                    }

                                    Button {
                                        Task {
                                            await uninstallPackage(package)
                                        }
                                    } label: {
                                        Image(systemName: "trash")
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Uninstall \(package.name)")
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color.primary.opacity(0.05))
                                )
                                .task(id: package.id) {
                                    // Calculate size lazily when row appears
                                    if package.size == nil {
                                        let packageId = package.id  // Capture ID before async
                                        let packageName = package.name  // Capture name before async

                                        let (sizeBytes, sizeFormatted) = await calculatePackageSize(packageName: packageName)

                                        await MainActor.run {
                                            if let index = packages.firstIndex(where: { $0.id == packageId }) {
                                                packages[index].size = sizeFormatted
                                                packages[index].sizeBytes = sizeBytes
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)

                    HStack {
                        Spacer()

                        Button("Uninstall All") {
                            Task {
                                await uninstallAllPackages()
                            }
                        }
                        .disabled(isScanning || packages.isEmpty)
                        .controlSize(.small)
                        .buttonStyle(.plain)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 14)
                        .controlGroup(Capsule(style: .continuous), level: .primary)

                        Button("Cancel") {
                            cancelPackageScan()
                        }
                        .disabled(isScanning)
                        .controlSize(.small)
                        .buttonStyle(.plain)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 14)
                        .controlGroup(Capsule(style: .continuous), level: .primary)
                    }
                }
                .frame(minHeight: 250, maxHeight: 300)
            } else if lastScanDate != nil {
                Text("No packages found")
                    .font(.caption)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    .italic()
            }
        }
        .padding()
        .background(ThemeColors.shared(for: colorScheme).primaryText.opacity(0.05))
        .cornerRadius(10)
        .alert("Error", isPresented: $showAlert) {
            Button("Okay", role: .cancel) { }
        } message: {
            Text(alertMessage)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.executable, .unixExecutable],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    pythonPath = url.path
                }
            case .failure(let error):
                alertMessage = "Failed to select Python: \(error.localizedDescription)"
                showAlert = true
            }
        }
        .task {
            // Detect active Python and site-packages on view appear
            let detectedPath = await detectActivePython()
            pythonPath = detectedPath
            let detectedPackages = await detectSitePackages(pythonPath: pythonPath)
            sitePackages = detectedPackages
        }
        .onChange(of: pythonPath) { newPath in
            // When Python path changes, detect new site-packages
            Task {
                let detectedPackages = await detectSitePackages(pythonPath: newPath)
                sitePackages = detectedPackages
            }
        }
        .onChange(of: sortOption) { _ in
            // When sort option changes, calculate sizes for packages that haven't been calculated yet
            if sortOption == .size {
                Task {
                    // Trigger size calculation for all packages without sizes
                    for package in packages where package.size == nil {
                        let (sizeBytes, sizeFormatted) = await calculatePackageSize(packageName: package.name)

                        await MainActor.run {
                            if let index = packages.firstIndex(where: { $0.id == package.id }) {
                                packages[index].size = sizeFormatted
                                packages[index].sizeBytes = sizeBytes
                            }
                        }
                    }

                    // Sort after all sizes are calculated. Ascending form;
                    // pipSortDirection decides which end lands on top.
                    await MainActor.run {
                        packages = pipSortDirection.sorted(packages) {
                            ($0.sizeBytes ?? 0) < ($1.sizeBytes ?? 0)
                        }
                    }
                }
            } else {
                // Sort by name immediately
                packages = pipSortDirection.sorted(packages) {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
            }
        }
    }

    // MARK: - Scan for Installed Packages

    private func scanForInstalledPackages() async {
        isScanning = true
        selectedPackages.removeAll()

        let packagesFound = await findInstalledPackages()
        await MainActor.run {
            // Sort packages based on selected sort option
            switch sortOption {
            case .name:
                self.packages = packagesFound.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            case .size:
                self.packages = packagesFound.sorted { ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0) } // Largest first
            }
            self.lastScanDate = Date()
        }

        isScanning = false
    }

    private func sortedPackages() -> [PipPackage] {
        switch sortOption {
        case .name:
            return pipSortDirection.sorted(packages) {
                $0.name.lowercased() < $1.name.lowercased()
            }
        case .size:
            return pipSortDirection.sorted(packages) { ($0.sizeBytes ?? 0) < ($1.sizeBytes ?? 0) }
        }
    }

    private func findInstalledPackages() async -> [PipPackage] {
        var foundPackages: [PipPackage] = []

        do {
            // Run pip list --format=json
            let listOutput = try await runPipCommand(["list", "--format=json"])

            // Parse JSON
            guard let data = listOutput.data(using: .utf8) else { return [] }

            struct PipListItem: Codable {
                let name: String
                let version: String
            }

            let decoder = JSONDecoder()
            let items = try decoder.decode([PipListItem].self, from: data)

            // Create packages immediately without size (will be calculated lazily on row appear)
            for item in items {
                foundPackages.append(PipPackage(
                    name: item.name,
                    version: item.version,
                    size: nil,
                    sizeBytes: nil
                ))
            }

        } catch {
            // Silent error handling - return empty array
        }

        return foundPackages
    }

    private func calculatePackageSize(packageName: String) async -> (Int64, String) {
        do {
            // Use pip show (without -f) to get package location
            let showOutput = try await runPipCommand(["show", packageName])

            // Check if package not found
            if showOutput.contains("WARNING: Package(s) not found") {
                return (0, "0 KB")
            }

            // Parse Location line
            var location = ""

            for line in showOutput.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)

                if trimmed.starts(with: "Location:") {
                    location = trimmed.replacingOccurrences(of: "Location:", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    break
                }
            }

            guard !location.isEmpty else {
                return (0, "0 KB")
            }

            // Find package directories using FileManager
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: location) else {
                return (0, "0 KB")
            }

            let normalizedName = packageName.replacingOccurrences(of: "-", with: "_").lowercased()
            var packagePaths: [String] = []

            do {
                let contents = try fileManager.contentsOfDirectory(atPath: location)

                for item in contents {
                    let itemLower = item.lowercased()

                    // Match package directory and dist-info directory
                    if itemLower == normalizedName ||
                       itemLower.starts(with: normalizedName + "-") ||
                       itemLower.starts(with: packageName.lowercased() + "-") {

                        let itemPath = (location as NSString).appendingPathComponent(item)
                        packagePaths.append(itemPath)
                    }
                }
            } catch {
                return (0, "0 KB")
            }

            guard !packagePaths.isEmpty else {
                return (0, "0 KB")
            }

            // Calculate total size using totalSizeOnDisk function
            var totalSizeBytes: Int64 = 0
            for path in packagePaths {
                let url = URL(fileURLWithPath: path)
                totalSizeBytes += totalSizeOnDisk(for: url)
            }

            let formatted = ByteCountFormatter.string(fromByteCount: totalSizeBytes, countStyle: .file)
            return (totalSizeBytes, formatted)

        } catch {
            return (0, "0 KB")
        }
    }

    // MARK: - Uninstall Methods

    private func uninstallPackage(_ package: PipPackage) async {
        do {
            _ = try await runPipCommand(["uninstall", "-y", package.name])

            await MainActor.run {
                packages.removeAll { $0.id == package.id }
                selectedPackages.remove(package.id)
            }
        } catch {
            await MainActor.run {
                alertMessage = "Failed to uninstall \(package.name): \(error.localizedDescription)"
                showAlert = true
            }
        }
    }

    private func uninstallSelectedPackages() async {
        let packagesToUninstall = packages.filter { selectedPackages.contains($0.id) }

        for package in packagesToUninstall {
            await uninstallPackage(package)
        }
    }

    private func uninstallAllPackages() async {
        for package in packages {
            await uninstallPackage(package)
        }
    }

    private func cancelPackageScan() {
        packages = []
        selectedPackages = []
        lastScanDate = nil
        isScanning = false
    }

    // MARK: - Helper Methods

    private func runPipCommand(_ arguments: [String], attempt: Int = 1) async throws -> String {
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [pythonPath] in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: pythonPath)

                // Add --disable-pip-version-check flag for faster execution
                var pipArgs = ["-m", "pip"]
                pipArgs.append(contentsOf: arguments)
                if !arguments.contains("--disable-pip-version-check") {
                    pipArgs.append("--disable-pip-version-check")
                }
                process.arguments = pipArgs

                // Set environment, prioritizing the selected Python's directory
                var env = ProcessInfo.processInfo.userEnvironment

                // Extract the directory containing the Python executable
                let pythonDir = (pythonPath as NSString).deletingLastPathComponent

                // Prepend Python's directory to PATH to ensure we use the correct pip
                let oldPath = env["PATH"] ?? ""
                if !oldPath.isEmpty {
                    env["PATH"] = "\(pythonDir):\(oldPath)"
                } else {
                    env["PATH"] = pythonDir
                }

                process.environment = env

                // Close stdin to prevent any waiting
                process.standardInput = nil

                let pipe = Pipe()
                let errorPipe = Pipe()
                process.standardOutput = pipe
                process.standardError = errorPipe

                do {
                    try process.run()

                    // Read output asynchronously to prevent pipe buffer deadlock
                    // (packages with large file lists like botocore, numpy, pip can exceed pipe buffer)
                    var outputData = Data()
                    var errorData = Data()

                    let outputHandle = pipe.fileHandleForReading
                    let errorHandle = errorPipe.fileHandleForReading

                    // Set up non-blocking read handlers
                    outputHandle.readabilityHandler = { handle in
                        outputData.append(handle.availableData)
                    }
                    errorHandle.readabilityHandler = { handle in
                        errorData.append(handle.availableData)
                    }

                    // Implement timeout (5 seconds) to prevent infinite hanging
                    let timeoutTask = DispatchWorkItem {
                        if process.isRunning {
                            process.terminate()
                        }
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 5.0, execute: timeoutTask)

                    process.waitUntilExit()
                    timeoutTask.cancel() // Cancel timeout if process finished normally

                    // Clean up handlers and read any remaining data
                    outputHandle.readabilityHandler = nil
                    errorHandle.readabilityHandler = nil
                    outputData.append(outputHandle.readDataToEndOfFile())
                    errorData.append(errorHandle.readDataToEndOfFile())

                    if process.terminationStatus == 0 {
                        let output = String(data: outputData, encoding: .utf8) ?? ""
                        continuation.resume(returning: output)
                    } else if process.terminationStatus == 15 && attempt < 2 { // SIGTERM from timeout
                        // Retry once if timed out
                        Task {
                            do {
                                let result = try await self.runPipCommand(arguments, attempt: attempt + 1)
                                continuation.resume(returning: result)
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    } else {
                        let errorOutput = String(data: errorData, encoding: .utf8) ?? "Unknown error"
                        continuation.resume(throwing: NSError(domain: "PipError", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errorOutput]))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Python Detection

    private func detectActivePython() async -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["python3"]

        // Use user's environment to respect their PATH (e.g., Homebrew Python)
        process.environment = ProcessInfo.processInfo.userEnvironment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !output.isEmpty {
                    return output
                }
            }
        } catch {
            // Fallback to system Python on error
        }

        return "/usr/bin/python3" // Fallback
    }

    private func detectSitePackages(pythonPath: String) async -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: pythonPath)
        process.arguments = ["-c", "import site; print('\\n'.join(site.getsitepackages()))"]

        // Set environment, prioritizing the selected Python's directory
        var env = ProcessInfo.processInfo.userEnvironment
        let pythonDir = (pythonPath as NSString).deletingLastPathComponent
        if let currentPath = env["PATH"] {
            env["PATH"] = "\(pythonDir):\(currentPath)"
        } else {
            env["PATH"] = pythonDir
        }
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""
                let paths = output.components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return paths
            }
        } catch {
            // Silent error handling - return empty array
        }

        return []
    }
}