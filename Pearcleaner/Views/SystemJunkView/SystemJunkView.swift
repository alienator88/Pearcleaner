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
    @State private var junkItems: [PruneableItem] = []
    @State private var selectedItems: Set<String> = []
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
                        Text("Your caches, logs and leftovers are clean")
                            .font(.callout)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView() {
                        LazyVStack(spacing: 8) {
                            ForEach(PruneableCategory.allCases, id: \.self) { category in
                                let categoryItems = filteredItems.filter { $0.category == category }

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
            if junkItems.isEmpty && appState.showProgress == false {
                startSearch()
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
                    self.lastRefreshDate = Date()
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
                let deletedIds = Set(selectedItems)
                let urls = Array(selectedItems.compactMap { id in junkItems.first(where: { $0.id == id })?.path }.map { URL(fileURLWithPath: $0) })
                let bundleName = "System Junk (\(urls.count))"

                GlobalConsoleManager.shared.appendOutput("Moving \(urls.count) item(s) to Trash...\n", source: "System Junk")

                let result = FileManagerUndo.shared.deleteFiles(at: urls, bundleName: bundleName)
                if result {
                    GlobalConsoleManager.shared.appendOutput("✓ Completed moving \(urls.count) item(s) to Trash\n", source: "System Junk")

                    updateOnMain {
                        junkItems.removeAll { deletedIds.contains($0.id) }
                        selectedItems.subtract(deletedIds)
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
            Button("Copy Path") {
                copyToClipboard(text: item.path)
            }
            Button("View in Finder") {
                NSWorkspace.shared.selectFile(item.path, inFileViewerRootedAtPath: URL(fileURLWithPath: item.path).deletingLastPathComponent().path)
            }
        }
    }
}