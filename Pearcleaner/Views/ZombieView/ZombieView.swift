//
//  ZombieView.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 2/26/24.
//

import Foundation
import SwiftUI
import AlinFoundation

struct ZombieView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var locations: Locations
    @EnvironmentObject var fsm: FolderSettingsManager
    @ObservedObject private var consoleManager = GlobalConsoleManager.shared
    @State private var showPop: Bool = false
    @State private var windowController = WindowManager()
    @AppStorage("settings.general.leftoverWarning") private var warning: Bool = false
    @State private var showAlert = false
    @AppStorage("settings.general.glass") private var glass: Bool = false
    @AppStorage("settings.sentinel.enable") private var sentinel: Bool = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    @AppStorage("settings.general.selectedSort") var selectedSort: SortOptionList = .name
    // Own direction key (FilesView shares the sort KEY above but keeps its
    // own direction, the two lists are different surfaces). Same snap-to-
    // default pattern as the files list: key change resets direction.
    @AppStorage("settings.general.sortDirectionZombie") var sortDirection: SortDirection =
        .ascending
    // True once the user has flipped the toggle (or changed key, which also
    // writes the key's default). Until then every launch snaps the direction
    // to the key's defaultDirection, so the upgrade that installs the toggle
    // keeps the exact order each key showed before.
    @AppStorage("settings.general.sortDirectionZombieTouched") private var directionTouched = false
    @State private var lastDirectionUsed: SortDirection? = nil
    @AppStorage("settings.interface.zombieListViewMode") private var viewMode: FileListViewMode = .simple
    @AppStorage("settings.general.confirmAlert") private var confirmAlert: Bool = false
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @Environment(\.colorScheme) var colorScheme
    @State private var searchZ: String = ""
    @State private var selectedZombieItemsLocal: Set<URL> = []
    @State private var memoizedFiles: [URL] = []
    @State private var collapsedCategories: Set<FileCategory> = []
    @State private var lastSearchTermUsed: String? = nil
    @State private var totalSize: Int64 = 0
    @State private var totalSizeUninstallBtn: String = ""
    @State private var infoSidebar: Bool = false
    @State private var lastRefreshDate: Date?
    @State private var isRefreshing: Bool = false
    @State private var currentSearcher: ReversePathsSearcher?

    // Categorized files grouped by category
    var categorizedZombieFiles: [GroupedFiles] {
        // Group files by category
        var grouped: [FileCategory: [URL]] = [:]
        for file in memoizedFiles {
            let category = categorizeFile(file)
            grouped[category, default: []].append(file)
        }

        // Convert to GroupedFiles array
        return grouped.map { category, files in
            let totalSize = files.reduce(0) { sum, url in
                sum + (appState.zombieFile.fileSize[url] ?? 0)
            }

            let selectedCount = files.filter { selectedZombieItemsLocal.contains($0) }.count

            return GroupedFiles(
                category: category,
                files: files,
                totalSize: totalSize,
                isExpanded: !collapsedCategories.contains(category),
                allSelected: selectedCount == files.count && files.count > 0,
                someSelected: selectedCount > 0 && selectedCount < files.count
            )
        }
        .sorted { $0.category.sortOrder < $1.category.sortOrder }
    }

    var body: some View {

        VStack(alignment: .center) {
            ZStack {
                    VStack(spacing: 0) {

                        // Search bar
                        HStack {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                            TextField("Search...", text: $searchZ)
                                .onChange(of: searchZ) { newValue in
                                    updateMemoizedFiles(for: newValue, selectedSort: selectedSort)
                                }
                                .textFieldStyle(.plain)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)

                            if !searchZ.isEmpty {
                                Button {
                                    searchZ = ""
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

                        // Stats header
                        HStack {
                            Text("\(memoizedFiles.count) file\(memoizedFiles.count == 1 ? "" : "s")")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                            if appState.showProgress {
                                Text("Scanning...")
                                    .font(.caption)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                ProgressView().controlSize(.mini)
                            }

                            Spacer()

                            if let lastRefresh = lastRefreshDate {
                                TimelineView(.periodic(from: lastRefresh, by: 1.0)) { _ in
                                    Text("Updated \(formatRelativeTime(lastRefresh))")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                }
                            }
                        }
                        .padding(.vertical)

                        if memoizedFiles.isEmpty && !appState.showProgress {
                            VStack {
                                Spacer()
                                Text("No orphaned files found")
                                    .font(.title2)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                Text("Sentinel Monitor found no orphaned files")
                                    .font(.callout)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                Spacer()
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView() {
                                if viewMode == .simple {
                                    // Simple flat list view
                                    LazyVStack(spacing: 0) {
                                        ForEach(Array(memoizedFiles.enumerated()), id: \.element) { index, file in
                                            if let fileSize = appState.zombieFile.fileSize[file], let fileIcon = appState.zombieFile.fileIcon[file], let iconImage = fileIcon.map(Image.init(nsImage:)) {
                                                VStack(spacing: 0) {
                                                    ZombieFileDetailsItem(size: fileSize, icon: iconImage, path: file, score: appState.zombieFile.fileScore[file] ?? 50, memoizedFiles: $memoizedFiles, isSelected: self.binding(for: file))

                                                    if index < memoizedFiles.count - 1 {
                                                        Divider()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                } else {
                                    // Categorized view
                                    LazyVStack(spacing: 8) {
                                        ForEach(categorizedZombieFiles, id: \.category) { group in
                                            ZombieFileCategoryView(
                                                group: group,
                                                onToggleExpand: {
                                                    withAnimation(.easeInOut(duration: animationEnabled ? 0.2 : 0)) {
                                                        toggleZombieCategory(group.category)
                                                    }
                                                },
                                                onToggleSelection: {
                                                    toggleZombieCategorySelection(group)
                                                },
                                                fileItemBinding: binding(for:),
                                                memoizedFiles: $memoizedFiles
                                            )

                                            if group.category != categorizedZombieFiles.last?.category {
                                                Divider()
                                                    .padding(.vertical, 4)
                                            }
                                        }
                                    }
                                }
                            }
                            .scrollIndicators(scrollIndicators ? .automatic : .never)
                        }

                        if appState.trashError {
                            InfoButton(text: appState.trashErrorMessage ?? "A trash error has occurred, please open the debug window(⌘+D) to see what went wrong or try again", color: .orange, label: "View Error", warning: true, extraView: {
                                Button("View Debug Window") {
                                    windowController.open(with: ConsoleView(), width: 600, height: 400)
                                }
                            })
                            .onDisappear {
                                appState.trashError = false
                                appState.trashErrorMessage = nil
                            }
                            .padding(.bottom)
                        }
                    }
                    .opacity(infoSidebar ? 0.5 : 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 20)
                    .safeAreaInset(edge: .bottom) {
                        if !selectedZombieItemsLocal.isEmpty {
                            HStack {
                                Spacer()

                                HStack(spacing: 10) {
                                    Button(selectedZombieItemsLocal.count == memoizedFiles.count ? "Deselect All" : "Select All") {
                                        if selectedZombieItemsLocal.count == memoizedFiles.count {
                                            selectedZombieItemsLocal.removeAll()
                                        } else {
                                            selectedZombieItemsLocal = Set(memoizedFiles)
                                        }
                                        updateTotalSizes()
                                    }
                                    .buttonStyle(ControlGroupButtonStyle(
                                        foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                        shape: Capsule(style: .continuous),
                                        level: .primary,
                                        skipControlGroup: true
                                    ))

                                    Divider().frame(height: 10)

                                    Menu {
                                        Button("Exclude \(selectedZombieItemsLocal.count) Selected") {
                                            excludeAllSelectedItems()
                                        }
                                        .help("This will exclude selected items from future scans. Exclusion list can be edited from Settings > Folders tab or the sidebar in this view.")

                                        Menu("Link Selected to App") {
                                            ForEach(appState.sortedApps, id: \.id) { app in
                                                Button(app.appName) {
                                                    linkSelectedItemsToApp(app.path)
                                                }
                                            }
                                        }
                                        .help("Link all selected items to the chosen app and remove from orphan scans.")
                                    } label: {
                                        Text("Actions")
                                    }
                                    .buttonStyle(ControlGroupButtonStyle(
                                        foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                        shape: Capsule(style: .continuous),
                                        level: .primary,
                                        skipControlGroup: true
                                    ))

                                    Divider().frame(height: 10)

                                    Button {
                                        handleUninstallAction()
                                    } label: {
                                        Label {
                                            Text("Delete \(selectedZombieItemsLocal.count) Selected")
                                        } icon: {
                                            Image(systemName: "trash")
                                        }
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

                    ZombieSidebarView(
                        infoSidebar: $infoSidebar,
                        displaySizeTotal: displaySizeTotal,
                        selectedCount: selectedZombieItemsLocal.count,
                        totalCount: memoizedFiles.count,
                        fsm: fsm,
                        memoizedFiles: $memoizedFiles,
                        onRestoreFile: restoreFileToZombieList
                    )
            }
            .animation(animationEnabled ? .spring(response: 0.35, dampingFraction: 0.8) : .none, value: infoSidebar)
            .transition(.opacity)
            .onAppear {
                if lastRefreshDate == nil {
                    lastRefreshDate = appState.zombieLastRefresh
                }
            }
            .onChange(of: appState.zombieFile.fileSize) { _ in
                // Update memoized files whenever new files are added
                updateMemoizedFiles(for: searchZ, selectedSort: selectedSort, force: true)
            }
            .sheet(isPresented: $showAlert, content: {
                    VStack(spacing: 10) {
                        Text("Important")
                            .font(.headline)
                        Divider()
                        Spacer()
                        Text("Orphaned file search is not 100% accurate as it doesn't have any uninstalled app bundles to check against for file exclusion. This does a best guess search for files/folders and excludes the ones that have overlap with your currently installed applications. Please confirm files marked for deletion really do belong to uninstalled applications.")
                            .font(.subheadline)
                        Spacer()
                        Button("Close") {
                            warning = true
                            showAlert = false
                            // Start the file scan after user acknowledges the warning
                            startFileScan()
                        }
                        .buttonStyle(SimpleButtonStyle(icon: "x.circle.fill", label: String(localized: "Close"), help: String(localized: "Dismiss")))
                        Spacer()
                    }
                    .padding(15)
                    .frame(width: 400, height: 250)
                    .background(GlassEffect(material: .hudWindow, blendingMode: .behindWindow))
                })
        }
        .onAppear {
            if !warning {
                showAlert = true
            } else {
                // Only trigger scan if warning has been acknowledged
                // and no cached scan exists yet
                if appState.zombieLastRefresh == nil {
                    startFileScan()
                } else {
                    lastRefreshDate = appState.zombieLastRefresh
                }
            }
            // Upgrade installing the toggle must look exactly like before:
            // until the user flips anything, the persisted direction yields
            // to the key's defaultDirection. Once touched, the user's choice
            // survives relaunches.
            if !directionTouched {
                sortDirection = selectedSort.defaultDirection
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ZombieViewShouldRefresh"))) { _ in
            // Refresh orphaned files search
            startSearch()
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            TahoeToolbarItem(placement: .navigation) {
                VStack(alignment: .leading){
                    Text("Orphaned Files").foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText).font(.title2).fontWeight(.bold)
                    Text("Remaining files and folders from previous applications")
                        .font(.callout)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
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

                Button {
                    viewMode = viewMode == .simple ? .categorized : .simple
                } label: {
                    Label("View", systemImage: viewMode == .simple ? "list.bullet" : "checklist")
                }
                .help(viewMode == .simple ? "Switch to categorized view" : "Switch to simple view")

                Button {
                    // Cycle through sort options
                    let allOptions = SortOptionList.allCases
                    if let currentIndex = allOptions.firstIndex(of: selectedSort) {
                        let nextIndex = (currentIndex + 1) % allOptions.count
                        selectedSort = allOptions[nextIndex]
                        updateMemoizedFiles(for: searchZ, selectedSort: selectedSort, force: true)
                    }
                } label: {
                    Label(selectedSort.title, systemImage: selectedSort.systemImage)
                }
                .help("Sort by \(selectedSort.title). Click to cycle through options")

                SortDirectionToggle(direction: $sortDirection)
                    .onChange(of: sortDirection) { _ in
                        updateMemoizedFiles(
                            for: searchZ, selectedSort: selectedSort, force: true)
                    }
                    .onChange(of: selectedSort) { newSort in
                        // New key, new natural order: reset to the fixed
                        // direction that key showed before toggles existed.
                        sortDirection = newSort.defaultDirection
                    }
                    .onChange(of: sortDirection) { _ in
                        // Any direction write counts as touched: the user
                        // flipped the toggle, or the key-change reset above
                        // wrote the key's default anyway.
                        directionTouched = true
                    }


                if appState.showProgress {
                    Button {
                        stopSearch()
                    } label: {
                        Label("Stop", systemImage: "stop.circle")
                    }
                } else {
                    Button {
                        startSearch()
                    } label: {
                        Label("Refresh", systemImage: "arrow.counterclockwise")
                    }
                }

                Button {
                    if GlobalConsoleManager.shared.showConsole {
                        GlobalConsoleManager.shared.showConsole.toggle()
                    }
                    infoSidebar.toggle()
                } label: {
                    Label("Info", systemImage: "sidebar.trailing")
                }
                .help("See details")


            }


        }

    }

    private func startSearch() {
        GlobalConsoleManager.shared.appendOutput("Starting orphan file search...\n", source: CurrentPage.orphans.title)
        updateOnMain {
            appState.zombieFile = .empty
            appState.showProgress = true
            selectedZombieItemsLocal.removeAll()

            let searcher = ReversePathsSearcher(appState: appState, locations: locations, fsm: fsm, sortedApps: appState.sortedApps, streamingMode: true)
            currentSearcher = searcher

            searcher.reversePathsSearch {
                updateOnMain {
                    self.lastRefreshDate = Date()
                    appState.zombieLastRefresh = self.lastRefreshDate
                    self.currentSearcher = nil
                    GlobalConsoleManager.shared.appendOutput("✓ Completed orphan file search\n", source: CurrentPage.orphans.title)
                }
            }
        }
    }

    private func stopSearch() {
        GlobalConsoleManager.shared.appendOutput("Stopping orphan search...\n", source: CurrentPage.orphans.title)
        currentSearcher?.stop()
        updateOnMain {
            appState.showProgress = false
            currentSearcher = nil
            GlobalConsoleManager.shared.appendOutput("✓ Orphan search stopped\n", source: CurrentPage.orphans.title)
        }
    }

    private func startFileScan() {
        startSearch()
    }

    private func handleUninstallAction() {
        showCustomAlert(enabled: confirmAlert, title: String(localized: "Warning"), message: String(localized: "Are you sure you want to remove these files?"), style: .warning, onOk: {
            Task {
                GlobalConsoleManager.shared.appendOutput("Starting deletion of \(selectedZombieItemsLocal.count) orphaned file(s)...\n", source: CurrentPage.orphans.title)

                let selectedItemsArray = Array(selectedZombieItemsLocal)
                let bundleName = "Orphaned Files (\(selectedItemsArray.count))"

                let result = FileManagerUndo.shared.deleteFiles(at: selectedItemsArray, bundleName: bundleName)
                if result {
                    GlobalConsoleManager.shared.appendOutput("✓ Completed deletion of \(selectedItemsArray.count) orphaned file(s)\n", source: CurrentPage.orphans.title)

                    if selectedZombieItemsLocal.count == appState.zombieFile.fileSize.keys.count {
                        updateOnMain {
                            appState.zombieFile = .empty
                            appState.zombieLastRefresh = nil
                            searchZ = ""
                            withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                                appState.currentView = .empty
                            }

                        }
                    } else {
                        // Remove items from the list
                        appState.zombieFile.fileSize = appState.zombieFile.fileSize.filter { !selectedZombieItemsLocal.contains($0.key) }
                        appState.zombieFile.fileIcon = appState.zombieFile.fileIcon.filter { !selectedZombieItemsLocal.contains($0.key) }

                        // Clear the selection
                        selectedZombieItemsLocal.removeAll()

                        // Update memoized files and total sizes
                        updateMemoizedFiles(for: searchZ, selectedSort: selectedSort, force: true)
                    }
                }

            }

        })
    }

    private func binding(for file: URL) -> Binding<Bool> {
        Binding<Bool>(
            get: {
                // Only return true if the file is both selected AND still in memoizedFiles
                self.selectedZombieItemsLocal.contains(file) && memoizedFiles.contains(file)
            },
            set: { isSelected in
                if isSelected {
                    // Only allow selection if the file is in memoizedFiles
                    if memoizedFiles.contains(file) {
                        self.selectedZombieItemsLocal.insert(file)
                    }
                } else {
                    self.selectedZombieItemsLocal.remove(file)
                }
                updateTotalSizes()
            }
        )
    }

    // The "Select All" toggle binding
    private var selectAllBinding: Binding<Bool> {
        Binding(
            get: {
                if searchZ.isEmpty {
                    return selectedZombieItemsLocal.count == appState.zombieFile.fileSize.count
                } else {
                    // Only consider files that are currently in memoizedFiles
                    let currentlyVisibleFiles = Set(memoizedFiles)
                    let selectedVisibleFiles = selectedZombieItemsLocal.intersection(currentlyVisibleFiles)
                    return !currentlyVisibleFiles.isEmpty && selectedVisibleFiles.count == currentlyVisibleFiles.count
                }
            },
            set: { newValue in
                if newValue {
                    // Only select files that are currently in memoizedFiles
                    selectedZombieItemsLocal = Set(memoizedFiles)
                } else {
                    // Only deselect files that are currently in memoizedFiles
                    let filesToDeselect = Set(memoizedFiles)
                    selectedZombieItemsLocal.subtract(filesToDeselect)
                }
                updateTotalSizes()
            }
        )
    }


    private func updateMemoizedFiles(for searchTerm: String, selectedSort: SortOptionList, force: Bool = false) {
        // Direction is part of the memo key: flipping the toggle reuses this
        // path with force, while any silent direction drift still recomputes.
        if !force && searchTerm == lastSearchTermUsed && self.selectedSort == selectedSort
            && sortDirection == lastDirectionUsed
        {
            return
        }

        let results = filterAndSortFiles(for: searchTerm, selectedSort: selectedSort)
        memoizedFiles = results.files
        totalSize = results.totalSize
        lastSearchTermUsed = searchTerm
        self.selectedSort = selectedSort
        lastDirectionUsed = sortDirection
        updateTotalSizes()
    }

    private func filterAndSortFiles(for searchTerm: String, selectedSort: SortOptionList) -> (files: [URL], totalSize: Int64) {
        let fileSize = appState.zombieFile.fileSize

        let filteredFiles = fileSize.filter { url, _ in searchTerm.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(searchTerm) }

        // Direction applies to the primary comparison only; pins and
        // tiebreaks keep their order in both directions.
        let sortedFilteredFiles = Array(filteredFiles).sorted { left, right -> Bool in
            switch selectedSort {
            case .name:
                return left.key.lastPathComponent.pearFormat() < right.key.lastPathComponent.pearFormat()
            case .size:
                return sortDirection.applied(to: left.value < right.value)
            case .path:
                return left.key.path.localizedCaseInsensitiveCompare(right.key.path) == .orderedAscending
            case .score:
                // Highest orphan confidence first; size breaks ties so the
                // top of the list is the most certain and biggest wins.
                let leftScore = appState.zombieFile.fileScore[left.key] ?? 0
                let rightScore = appState.zombieFile.fileScore[right.key] ?? 0
                if leftScore != rightScore { return sortDirection.applied(to: leftScore < rightScore) }
                return left.value > right.value
            case .age:
                // Oldest leftovers first; missing dates sink in both
                // directions.
                switch (zombieFileAge(left.key), zombieFileAge(right.key)) {
                case let (leftDate?, rightDate?):
                    if leftDate != rightDate { return sortDirection.applied(to: leftDate < rightDate) }
                    return left.value > right.value
                case (_?, nil): return true
                case (nil, _?): return false
                default: return left.value > right.value
                }
            }
        }.map(\.key)

        let totalSize = filteredFiles.values.reduce(0, +)

        return (sortedFilteredFiles, totalSize)
    }

    /// Modification date ranks stale leftovers; falls back to creation date.
    private func zombieFileAge(_ url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        return values?.contentModificationDate ?? values?.creationDate
    }

    func calculateTotalSelectedZombieSize() -> String {
        var total: Int64 = 0

        for url in selectedZombieItemsLocal {
            let size = appState.zombieFile.fileSize[url] ?? 0
            total += size
        }

        return formatByte(size: total).human
    }

    private func updateTotalSizes() {
        totalSizeUninstallBtn = calculateTotalSelectedZombieSize()
    }

    private var displaySizeText: String {
        return totalSizeUninstallBtn
    }


    private var displaySizeTotal: String {
        return formatByte(size: totalSize).human
    }

    private func excludeAllSelectedItems() {
        for path in selectedZombieItemsLocal {
            // Add to fsm path
            fsm.addPathZ(path.path)

            // Remove from memoizedFiles
            memoizedFiles.removeAll { $0 == path }

            // Remove from appState zombie file details
            appState.zombieFile.fileSize.removeValue(forKey: path)
            appState.zombieFile.fileIcon.removeValue(forKey: path)
        }

        // Clear all selected items
        selectedZombieItemsLocal.removeAll()
    }
    
    private func linkSelectedItemsToApp(_ appPath: URL) {
        for path in selectedZombieItemsLocal {
            // Add association (same logic as individual file linking)
            ZombieFileStorage.shared.addAssociation(appPath: appPath, zombieFilePath: path)
            
            // Exclude from future scans (same as exclude button)
            fsm.addPathZ(path.path)
            
            // Remove from memoizedFiles
            memoizedFiles.removeAll { $0 == path }
            
            // Remove from appState zombie file details
            appState.zombieFile.fileSize.removeValue(forKey: path)
            appState.zombieFile.fileIcon.removeValue(forKey: path)
        }
        
        // Clear all selected items
        selectedZombieItemsLocal.removeAll()
    }

    private func restoreFileToZombieList(_ fileURL: URL) {
        // Add back to zombie file data if it exists
        if FileManager.default.fileExists(atPath: fileURL.path) {
            if let fileSize = getFileSize(path: fileURL) {
                appState.zombieFile.fileSize[fileURL] = fileSize
                appState.zombieFile.fileIcon[fileURL] = getFileIcon(for: fileURL)
            }

            // Add back to memoized files if it matches current search
            if (searchZ.isEmpty || fileURL.lastPathComponent.localizedCaseInsensitiveContains(searchZ)) &&
               !memoizedFiles.contains(fileURL) {
                memoizedFiles.append(fileURL)
                // Re-sort to maintain proper order
                updateMemoizedFiles(for: searchZ, selectedSort: selectedSort, force: true)
            }
        }
    }

    private func getFileSize(path: URL) -> Int64? {
        do {
            let resourceValues = try path.resourceValues(forKeys: [.fileSizeKey])
            return Int64(resourceValues.fileSize ?? 0)
        } catch {
            return nil
        }
    }

    private func getFileIcon(for url: URL) -> NSImage? {
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // Helper function to toggle category expansion
    private func toggleZombieCategory(_ category: FileCategory) {
        if collapsedCategories.contains(category) {
            collapsedCategories.remove(category)
        } else {
            collapsedCategories.insert(category)
        }
    }

    // Helper function to toggle category selection
    private func toggleZombieCategorySelection(_ group: GroupedFiles) {
        if group.allSelected {
            // Deselect all files in this category
            for file in group.files {
                selectedZombieItemsLocal.remove(file)
            }
        } else {
            // Select all files in this category (that are in memoizedFiles)
            let filesToSelect = group.files.filter { memoizedFiles.contains($0) }
            for file in filesToSelect {
                selectedZombieItemsLocal.insert(file)
            }
        }
        updateTotalSizes()
    }

}



struct ZombieFileDetailsItem: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var fsm: FolderSettingsManager
    @Environment(\.colorScheme) var colorScheme
    @State private var isHovered = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    let size: Int64?
    let icon: Image?
    let path: URL
    var score: Int = 50
    @Binding var memoizedFiles: [URL]

    @Binding var isSelected: Bool

    private var scoreText: String {
        String(localized: "\(score)% orphan")
    }

    private var scoreHelp: String {
        switch score {
        case 90...:
            return String(localized: "High confidence: the app that created this file is no longer installed")
        case 60..<90:
            return String(localized: "Good confidence: file looks stale and no installed app claims it")
        default:
            return String(localized: "Uncertain: only staleness signals matched. Review before removing")
        }
    }

    private var badgeColor: Color {
        switch score {
        case 90...: return .red
        case 60..<90: return .orange
        default: return .yellow
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 15) {
            // Selection checkbox
            Button(action: { isSelected.toggle() }) {
                EmptyView()
            }
            .buttonStyle(CircleCheckboxButtonStyle(isSelected: isSelected))

            if let appIcon = icon {
                appIcon
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center) {
                    Text(showLocalized(url: path))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                        .font(.title3)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(path.lastPathComponent)
                        .overlay {
                            if isHovered {
                                VStack {
                                    Spacer()
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(ThemeColors.shared(for: colorScheme).primaryText.opacity(0.5))
                                        .frame(height: 1.5)
                                        .offset(y: 3)
                                }
                            }
                        }

                    if let imageView = folderImages(for: path.path) {
                        imageView
                    }
                }

                path.path.pathWithArrows(separatorColor: ThemeColors.shared(for: colorScheme).primaryText)
                    .font(.footnote)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    .help(path.path)
            }
            .onTapGesture {
                NSWorkspace.shared.selectFile(path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
            }
            .onHover { hovering in
                withAnimation(Animation.easeInOut(duration: animationEnabled ? 0.35 : 0)) {
                    self.isHovered = hovering
                }
            }

            Spacer()

            // Orphan confidence badge: 0-100 from provenance + usage signals
            if score >= 50 {
                Text(verbatim: scoreText)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(badgeColor.opacity(0.2)))
                    .foregroundStyle(badgeColor)
                    .help(scoreHelp)
            }

            Text(verbatim: "\(formatByte(size: size!).human)")
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
        }
        .padding(.vertical, 8)
        .contextMenu {
            if path.pathExtension == "app" {
                Button("Open \(path.deletingPathExtension().lastPathComponent)") {
                    NSWorkspace.shared.open(path)
                }
                Divider()
            }
            Button("Copy Path") {
                copyToClipboard(text: path.path)
            }
            Button("View in Finder") {
                NSWorkspace.shared.selectFile(path.path, inFileViewerRootedAtPath: path.deletingLastPathComponent().path)
            }
            Divider()
            Menu("Link To") {
                ForEach(appState.sortedApps, id: \.id) { app in
                    let isAssociated = ZombieFileStorage.shared.getAssociatedFiles(for: app.path).contains(path)

                    Button {
                        if isAssociated {
                            // Unlinking - remove association and unexclude
                            ZombieFileStorage.shared.removeAssociation(appPath: app.path, zombieFilePath: path)
                            fsm.removePathZ(path.path)
                        } else {
                            // Linking - add association and exclude (same as exclude button)
                            ZombieFileStorage.shared.addAssociation(appPath: app.path, zombieFilePath: path)
                            
                            // Run the same exclude code
                            fsm.addPathZ(path.path)
                            memoizedFiles.removeAll { $0 == path }
                            appState.zombieFile.fileSize.removeValue(forKey: path)
                            appState.zombieFile.fileIcon.removeValue(forKey: path)
                            
                            if isSelected {
                                isSelected = false
                            }
                        }
                    } label: {
                        HStack {
                            Text(app.appName)
                            if isAssociated {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            Button("Exclude") {
                fsm.addPathZ(path.path)
                // Remove from memoizedFiles
                memoizedFiles.removeAll { $0 == path }
                // Also remove from selectedZombieItemsLocal if it exists
                appState.zombieFile.fileSize.removeValue(forKey: path)
                appState.zombieFile.fileIcon.removeValue(forKey: path)
                // Use @EnvironmentObject to access the parent's selectedZombieItemsLocal
                if isSelected {
                    isSelected = false
                }
            }
            .help("This adds the file/folder to the Exclusions list. Edit the exclusions list from Settings > Folders tab")
        }
    }
}

