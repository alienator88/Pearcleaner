//
//  SystemJunkView.swift
//  Pearcleaner
//

import Foundation
import SwiftUI
import AlinFoundation

struct SystemJunkView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var consoleManager = GlobalConsoleManager.shared
    @Environment(\.colorScheme) var colorScheme
    @AppStorage("settings.general.confirmAlert") private var confirmAlert: Bool = false
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    @AppStorage("settings.interface.scrollIndicators") private var scrollIndicators: Bool = false
    @AppStorage("settings.general.selectedSortSystemJunk") private var selectedSort: SortOptionList = .name
    @AppStorage("settings.general.sortDirectionSystemJunk") private var sortDirection: SortDirection = .ascending
    @State private var junkItems: [PruneableItem] = []
    @State private var selectedItems: Set<String> = []
    @State private var deletionFailures: [String] = []
    @State private var windowController = WindowManager()
    @State private var currentSearcher: PruneableSearcher?
    @State private var lastRefreshDate: Date?
    @State private var searchZ: String = ""
    @State private var collapsedCategories: Set<PruneableCategory> = []

    private var filteredItems: [PruneableItem] {
        junkItems.filter { item in
            searchZ.isEmpty
                || item.name.localizedCaseInsensitiveContains(searchZ)
                || item.path.localizedCaseInsensitiveContains(searchZ)
        }
    }

    private func sortedForDisplay(_ items: [PruneableItem]) -> [PruneableItem] {
        switch selectedSort {
        case .size:
            return sortDirection.sorted(items) { $0.size < $1.size }
        case .age:
            let itemsWithAge = items.map { (item: $0, age: junkItemAge($0)) }
            return itemsWithAge.sorted { left, right in
                switch (left.age, right.age) {
                case let (leftDate?, rightDate?):
                    return sortDirection.applied(to: leftDate < rightDate)
                case (_?, nil): return true
                case (nil, _?): return false
                default: return false
                }
            }.map(\.item)
        default:
            return sortDirection.sorted(items) { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    /// Modification date ranks stale junk; missing dates sink in both directions.
    private func junkItemAge(_ item: PruneableItem) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: item.path)
        return attrs?[.modificationDate] as? Date
    }

    private var totalSize: Int64 {
        filteredItems.reduce(0) { $0 + $1.size }
    }

    var body: some View {

        VStack(alignment: .center) {
            VStack(spacing: 0) {

                // Search bar
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    TextField("Search...", text: $searchZ)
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
                    Text("\(filteredItems.count) item\(filteredItems.count == 1 ? "" : "s")")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    Text(formatByte(size: totalSize).human)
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

                if junkItems.isEmpty && !appState.showProgress {
                    VStack {
                        Spacer()
                        Text("No system junk found")
                            .font(.title2)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        Text("Caches, logs, app leftovers and developer junk are clean")
                            .font(.callout)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView() {
                        LazyVStack(spacing: 8) {
                            ForEach(PruneableCategory.allCases, id: \.self) { category in
                                let categoryItems = sortedForDisplay(filteredItems.filter { $0.category == category })

                                if !categoryItems.isEmpty {
                                    SystemJunkCategoryView(
                                        category: category,
                                        items: categoryItems,
                                        isExpanded: !collapsedCategories.contains(category),
                                        isSelected: binding(for: category),
                                        onToggleExpand: {
                                            withAnimation(animationEnabled ? .easeInOut(duration: 0.2) : .none) {
                                                toggleCategory(category)
                                            }
                                        }
                                    )

                                    if !collapsedCategories.contains(category) {
                                        ForEach(categoryItems) { item in
                                            SystemJunkItemRow(item: item, isSelected: binding(for: item))
                                            if item.id != categoryItems.last?.id {
                                                Divider().padding(.horizontal)
                                            }
                                        }
                                    }

                                    Divider()
                                        .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    .scrollIndicators(scrollIndicators ? .automatic : .never)
                }
                if !deletionFailures.isEmpty {
                    InfoButton(
                        text: "\(deletionFailures.count) item\(deletionFailures.count == 1 ? "" : "s")" + String(localized: " could not be moved to Trash"),
                        color: .orange,
                        label: String(localized: "View Error"),
                        warning: true,
                        extraView: AnyView(
                            Button(String(localized: "View Debug Window")) {
                                windowController.open(with: ConsoleView(), width: 600, height: 400)
                            }
                        )
                    )
                    .onDisappear {
                        deletionFailures.removeAll()
                    }
                    .padding(.bottom)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20)
            .safeAreaInset(edge: .bottom) {
                if !selectedItems.isEmpty {
                    HStack {
                        Spacer()

                        HStack(spacing: 10) {
                            Button(selectedItems.count == filteredItems.count ? "Deselect All" : "Select All") {
                                if selectedItems.count == filteredItems.count {
                                    selectedItems.removeAll()
                                } else {
                                    selectedItems = Set(filteredItems.map { $0.id })
                                }
                            }
                            .buttonStyle(ControlGroupButtonStyle(
                                foregroundColor: ThemeColors.shared(for: colorScheme).accent,
                                shape: Capsule(style: .continuous),
                                level: .primary,
                                skipControlGroup: true
                            ))

                            Divider().frame(height: 10)

                            Button {
                                handleCleanAction()
                            } label: {
                                Label {
                                    Text("Clean \(selectedItems.count) Selected")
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
        }
        .onAppear {
            if appState.systemJunkItems.isEmpty && appState.systemJunkLastRefresh == nil {
                startSearch()
            } else if appState.showProgress == false {
                junkItems = appState.systemJunkItems
                lastRefreshDate = appState.systemJunkLastRefresh
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SystemJunkViewShouldRefresh"))) { _ in
            startSearch()
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            TahoeToolbarItem(placement: .navigation) {
                VStack(alignment: .leading){
                    Text("System Junk").foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText).font(.title2).fontWeight(.bold)
                    Text("Caches, logs, developer leftovers and app remnants")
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
                    let sortOptions: [SortOptionList] = [.size, .name, .age]
                    let current = sortOptions.contains(selectedSort) ? selectedSort : .size
                    let nextIndex = (sortOptions.firstIndex(of: current)! + 1) % sortOptions.count
                    selectedSort = sortOptions[nextIndex]
                    sortDirection = selectedSort.defaultDirection
                } label: {
                    Label(selectedSort.title, systemImage: selectedSort.systemImage)
                }
                .help("Sort by \(selectedSort.title). Click to cycle through options")

                SortDirectionToggle(direction: $sortDirection)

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
            }
        }
    }

    private func startSearch() {
        currentSearcher?.stop()
        GlobalConsoleManager.shared.appendOutput("Starting system junk search...\n", source: "System Junk")
        updateOnMain {
            junkItems = []
            selectedItems.removeAll()
            appState.showProgress = true

            let searcher = PruneableSearcher(appState: appState)
            searcher.onItemFound = { item in
                guard !junkItems.contains(where: { $0.id == item.id }) else { return }
                junkItems.append(item)
            }
            currentSearcher = searcher

            searcher.pruneableSearch {
                updateOnMain {
                    // A cancelled scan still runs its completion, so a stale one would
                    // publish its partial items and clear the freshly assigned searcher.
                    guard self.currentSearcher === searcher else { return }
                    self.appState.systemJunkItems = junkItems
                    self.appState.systemJunkLastRefresh = Date()
                    self.lastRefreshDate = appState.systemJunkLastRefresh
                    self.currentSearcher = nil
                    appState.showProgress = false
                    GlobalConsoleManager.shared.appendOutput("✓ System Junk scan complete\n", source: "System Junk")
                }
            }
        }
    }

    private func stopSearch() {
        GlobalConsoleManager.shared.appendOutput("Stopping system junk search...\n", source: "System Junk")
        currentSearcher?.stop()
        updateOnMain {
            appState.showProgress = false
            currentSearcher = nil
            GlobalConsoleManager.shared.appendOutput("✓ System Junk search stopped\n", source: "System Junk")
        }
    }

    private func handleCleanAction() {
        showCustomAlert(enabled: confirmAlert, title: String(localized: "Warning"), message: String(localized: "Move selected items to Trash?"), style: .warning, onOk: {
            Task {
                let selected = junkItems.filter { selectedItems.contains($0.id) }
                let urls = selected.map { URL(fileURLWithPath: $0.path) }
                let bundleName = "System Junk (\(urls.count))"

                GlobalConsoleManager.shared.appendOutput("Moving \(urls.count) item(s) to Trash...\n", source: "System Junk")

                let report = FileManagerUndo.shared.deleteFilesWithResult(at: urls, bundleName: bundleName)
                let movedPaths = Set(report.movedURLs.map { $0.path })
                let movedIds = Set(selected.filter { movedPaths.contains($0.path) }.map { $0.id })

                if report.allSucceeded {
                    GlobalConsoleManager.shared.appendOutput("✓ Completed moving \(urls.count) item(s) to Trash\n", source: "System Junk")
                } else {
                    let failedPaths = report.failedURLs.map { $0.path }
                    GlobalConsoleManager.shared.appendOutput("✓ Moved \(report.movedURLs.count) of \(urls.count), \(failedPaths.count) failed\n", source: "System Junk")
                    appState.trashError = true
                    appState.trashErrorMessage = failedPaths.joined(separator: "\n")
                }

                updateOnMain {
                    junkItems.removeAll { movedIds.contains($0.id) }
                    appState.systemJunkItems = junkItems
                    selectedItems.subtract(movedIds)
                    if !report.allSucceeded {
                        deletionFailures = report.failedURLs.map { $0.path }
                    }
                }
            }
        })
    }

    private func binding(for item: PruneableItem) -> Binding<Bool> {
        Binding<Bool>(
            get: {
                selectedItems.contains(item.id)
            },
            set: { isSelected in
                if isSelected {
                    selectedItems.insert(item.id)
                } else {
                    selectedItems.remove(item.id)
                }
            }
        )
    }

    private func binding(for category: PruneableCategory) -> Binding<Bool> {
        let categoryItems = filteredItems.filter { $0.category == category }
        return Binding<Bool>(
            get: {
                !categoryItems.isEmpty && categoryItems.allSatisfy { selectedItems.contains($0.id) }
            },
            set: { isSelected in
                if isSelected {
                    for item in categoryItems {
                        selectedItems.insert(item.id)
                    }
                } else {
                    for item in categoryItems {
                        selectedItems.remove(item.id)
                    }
                }
            }
        )
    }

    private func toggleCategory(_ category: PruneableCategory) {
        if collapsedCategories.contains(category) {
            collapsedCategories.remove(category)
        } else {
            collapsedCategories.insert(category)
        }
    }
}


struct SystemJunkCategoryView: View {
    @Environment(\.colorScheme) var colorScheme
    @AppStorage("settings.interface.animationEnabled") private var animationEnabled: Bool = true
    let category: PruneableCategory
    let items: [PruneableItem]
    let isExpanded: Bool
    @Binding var isSelected: Bool
    let onToggleExpand: () -> Void

    private var categorySize: Int64 {
        items.reduce(0) { $0 + $1.size }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Button(action: { isSelected.toggle() }) {
                EmptyView()
            }
            .buttonStyle(CircleCheckboxButtonStyle(isSelected: isSelected))
            .accessibilityLabel(isSelected ? String(localized: "Deselect category") : String(localized: "Select category"))

            Button(action: onToggleExpand) {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    Image(systemName: category.icon)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)

                    Text(category.displayName)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                        .font(.headline)

                    Text("\(items.count)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)

                    Spacer()

                    Text(formatByte(size: categorySize).human)
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }
}


struct SystemJunkItemRow: View {
    @Environment(\.colorScheme) var colorScheme
    let item: PruneableItem
    @Binding var isSelected: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 15) {
            Button(action: { isSelected.toggle() }) {
                EmptyView()
            }
            .buttonStyle(CircleCheckboxButtonStyle(isSelected: isSelected))
            .accessibilityLabel(isSelected ? String(localized: "Deselect item") : String(localized: "Select item"))

            if let iconImage = getIconForFileOrFolderNS(atPath: URL(fileURLWithPath: item.path)).map(Image.init(nsImage:)) {
                iconImage
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                    .font(.title3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.path)

                Text(item.path)
                    .font(.footnote)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    .help(item.path)
            }
            .onTapGesture {
                NSWorkspace.shared.selectFile(item.path, inFileViewerRootedAtPath: URL(fileURLWithPath: item.path).deletingLastPathComponent().path)
            }
            .help(String(localized: "View in Finder"))

            Spacer()

            Button {
                NSWorkspace.shared.selectFile(item.path, inFileViewerRootedAtPath: URL(fileURLWithPath: item.path).deletingLastPathComponent().path)
            } label: {
                Image(systemName: "folder")
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }
            .buttonStyle(.plain)
            .help("View in Finder")

            Text(formatByte(size: item.size).human)
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 26)
        .contextMenu {
            Button(String(localized: "Copy Path")) {
                copyToClipboard(text: item.path)
            }
            Button(String(localized: "View in Finder")) {
                NSWorkspace.shared.selectFile(item.path, inFileViewerRootedAtPath: URL(fileURLWithPath: item.path).deletingLastPathComponent().path)
            }
        }
    }
}