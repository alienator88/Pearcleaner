//
//  GitCleanupView.swift
//  Pearcleaner
//

import SwiftUI
import AlinFoundation
// NSEvent reads live modifier flags for shift+click range selection
import AppKit

struct GitCleanupView: View {
    @EnvironmentObject private var engine: GitCleanupEngine
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("settings.gitCleanup.lastFolder") private var lastFolder: String = ""
    @AppStorage("settings.gitCleanup.depth") private var depth: Int = 3

    @State private var selectedWorktreeIDs: Set<String> = []
    @State private var selectedBranchIDs: Set<String> = []
    @State private var selectedStaleRepoIDs: Set<String> = []
    @State private var collapsedRepos: Set<String> = []
    @State private var showWorktreeConfirm = false
    @State private var showBranchConfirm = false
    @State private var showPruneConfirm = false
    @State private var pendingReturnEntry: WorktreeEntry?
    @State private var forceRemove = false
    @State private var deleteWorktreeBranches = false
    @State private var allowUnmergedDelete = false
    @State private var branchFilter: BranchFilter = .all
    @State private var branchSort: BranchSort = .name
    @State private var sortDirection: SortDirection = .ascending
    @State private var pendingRepoRemoval: GitRepoInfo?
    @State private var pairedWorktreeIDs: Set<String> = []
    @State private var lastSelectedRowID: String? = nil
    @State private var showError = false
    @State private var errorMessage = ""

    var body: some View {
        VStack(spacing: 0) {
            if engine.repos.isEmpty && !engine.isScanning {
                emptyState
            } else {
                tableArea
                if engine.isOperating {
                    operationBar
                }
                if !engine.repos.isEmpty {
                    actionBar
                }
            }
        }
        .background(ThemeColors.shared(for: colorScheme).primaryBG)
        .sheet(isPresented: $showWorktreeConfirm) { worktreeConfirmSheet }
        .sheet(isPresented: $showBranchConfirm) { branchConfirmSheet }
        .sheet(isPresented: $showPruneConfirm) { pruneConfirmSheet }
        .sheet(item: $pendingReturnEntry) { returnConfirmSheet($0) }
        .sheet(item: $pendingRepoRemoval) { removeRepoConfirmSheet($0) }
        .alert(String(localized: "Error"), isPresented: $showError) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
        .onChange(of: engine.lastScanError) { _, newValue in
            if let err = newValue {
                errorMessage = err
                showError = true
                engine.clearError()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("GitCleanupViewShouldRefresh"))) { _ in
            if !lastFolder.isEmpty {
                engine.startScan(folder: URL(fileURLWithPath: lastFolder), depth: depth)
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            TahoeToolbarItem(placement: .navigation) {
                VStack(alignment: .leading) {
                    Text(String(localized: "Git Cleanup"))
                        .font(.title2)
                        .fontWeight(.bold)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                    if engine.isScanning {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            if let progress = engine.scanProgress {
                                Text(progress)
                                    .font(.callout)
                                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            ToolbarItem { Spacer() }

            TahoeToolbarItem(isGroup: true) {
                if !engine.repos.isEmpty {
                    selectButtons
                    collapseAllButton
                    filterMenu
                    sortMenu
                }
                if !engine.repos.isEmpty {
                    Toggle(isOn: $allowUnmergedDelete) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(String(localized: "Allow deleting unmerged branches"))
                            Text(String(localized: "Unlocks unmerged branches for selection"))
                                .font(.caption2)
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        }
                    }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(engine.isOperating)
                        .help(String(localized: "When enabled, unmerged branches can be selected. Deleting them may permanently lose commits that exist nowhere else. The delete confirmation lists affected branches."))
                }
                Menu {
                    ForEach(1...6, id: \.self) { level in
                        Button {
                            depth = level
                        } label: {
                            if level == depth {
                                Label(String(localized: "Depth \(String(level))"), systemImage: "checkmark")
                            } else {
                                Text(String(localized: "Depth \(String(level))"))
                            }
                        }
                    }
                } label: {
                    Label(String(localized: "Depth \(String(depth))"), systemImage: "stack")
                }
                .labelStyle(.titleAndIcon)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(String(localized: "How many folder levels deep the next scan looks for git repositories"))
                if engine.repos.isEmpty && !engine.isScanning {
                    Button {
                        scanFolder()
                    } label: {
                        Label(String(localized: "Scan"), systemImage: "magnifyingglass")
                    }
                    .buttonStyle(SimpleButtonStyle(icon: "magnifyingglass", label: String(localized: "Scan"), help: String(localized: "Scan the chosen folder for git repositories")))
                } else {
                    Button {
                        scanFolder()
                    } label: {
                        Label(String(localized: "Rescan"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SimpleButtonStyle(icon: "arrow.clockwise", label: String(localized: "Rescan"), help: String(localized: "Rescan the folder")))
                }
            }
        }
    }

    // One button, two states: the label and icon always show the action it
    // performs next. chevron shapes read as "fold/unfold", matching the
    // per-repo disclosure chevrons below.
    private var collapseAllButton: some View {
        let allCollapsed = collapsedRepos.isSuperset(of: engine.repos.map(\.id))
        let title = allCollapsed ? String(localized: "Expand all") : String(localized: "Collapse all")
        return Button {
            if allCollapsed {
                collapsedRepos.removeAll()
            } else {
                collapsedRepos.formUnion(engine.repos.map(\.id))
            }
        } label: {
            Text(title)
        }
        .buttonStyle(SimpleButtonStyle(icon: allCollapsed ? "chevron.down" : "chevron.up", label: title, help: String(localized: "Collapses every repository group, or expands them all when already collapsed")))
    }

    private var selectButtons: some View {
        HStack(spacing: 6) {
            Button {
                for repo in engine.repos {
                    for branch in engine.branches(for: repo) where isBranchSelectable(branch) {
                        selectBranchWithPair(branch)
                    }
                }
            } label: {
                Text(String(localized: "Deletable"))
            }
            .buttonStyle(SimpleButtonStyle(icon: "scissors", label: String(localized: "Deletable"), help: String(localized: "Select all branches that are safe to delete: merged into the default branch, or squash-merged. Worktrees checked out on them are selected too. Unmerged branches are only included when the unmerged toggle is on.")))
            .disabled(deletableBranchIDs.isEmpty || engine.isOperating)
            Button {
                selectedStaleRepoIDs = staleRepoIDs
            } label: {
                Text(String(localized: "Prunable"))
            }
            .buttonStyle(SimpleButtonStyle(icon: "gobackward.minus", label: String(localized: "Prunable"), help: String(localized: "Select all repositories with stale worktree entries, folders that no longer exist on disk. Pruning clears the leftover metadata only, no files are deleted.")))
            .disabled(staleRepoIDs.isEmpty || engine.isOperating)
            Button {
                selectedWorktreeIDs = []
                selectedBranchIDs = []
                selectedStaleRepoIDs = []
                pairedWorktreeIDs = []
                lastSelectedRowID = nil
            } label: {
                Text(String(localized: "Clear"))
            }
            .buttonStyle(SimpleButtonStyle(icon: "xmark.circle", label: String(localized: "Clear"), help: String(localized: "Clear selection")))
            .disabled((selectedWorktreeIDs.isEmpty && selectedBranchIDs.isEmpty && selectedStaleRepoIDs.isEmpty) || engine.isOperating)
        }
    }

    // Flat menu, not a submenu: every filter is one click from the label.
    private var filterMenu: some View {
        Menu {
            ForEach(BranchFilter.allCases) { filter in
                Button {
                    branchFilter = filter
                } label: {
                    if branchFilter == filter {
                        Label(filter.localizedName, systemImage: "checkmark")
                    } else {
                        Text(filter.localizedName)
                    }
                }
            }
        } label: {
            Label(String(localized: "Filter"), systemImage: "line.3.horizontal.decrease.circle")
        }
        .fixedSize()
        .disabled(engine.repos.isEmpty)
        .help(String(localized: "Show only branches matching the chosen state"))
    }

    private var sortMenu: some View {
        Menu {
            ForEach(BranchSort.allCases) { sort in
                Section(sort.localizedName) {
                    ForEach(SortDirection.allCases, id: \.self) { direction in
                        Button {
                            branchSort = sort
                            sortDirection = direction
                        } label: {
                            if branchSort == sort && sortDirection == direction {
                                Label(sortLabel(sort, direction), systemImage: "checkmark")
                            } else {
                                Text(sortLabel(sort, direction))
                            }
                        }
                    }
                }
            }
        } label: {
            Label(sortLabel(branchSort, sortDirection), systemImage: "arrow.up.arrow.down")
        }
        .fixedSize()
        .disabled(engine.repos.isEmpty)
        .help(String(localized: "Sort repositories, branches and worktrees by the chosen key and order"))
    }

    private func sortLabel(_ sort: BranchSort, _ direction: SortDirection) -> String {
        String(localized: "\(String(sort.localizedName)) \(String(direction.arrow))")
    }

    private func isBranchSelectable(_ entry: BranchEntry) -> Bool {
        entry.isSelectableForCleanup(unmergedUnlocked: allowUnmergedDelete)
    }

    private func pairedWorktreeID(for branch: BranchEntry) -> String? {
        guard let repo = engine.repos.first(where: { $0.id == branch.repoID }) else { return nil }
        return engine.worktrees(for: repo).first { $0.branch == branch.name && $0.isRemovable }?.id
    }

    private func selectBranchWithPair(_ branch: BranchEntry) {
        selectedBranchIDs.insert(branch.id)
        if let wtID = pairedWorktreeID(for: branch), !selectedWorktreeIDs.contains(wtID) {
            selectedWorktreeIDs.insert(wtID)
            pairedWorktreeIDs.insert(wtID)
        }
    }

    private func toggleBranch(_ entry: BranchEntry) {
        guard isBranchSelectable(entry) else { return }
        if selectedBranchIDs.contains(entry.id) {
            selectedBranchIDs.remove(entry.id)
            if let wtID = pairedWorktreeID(for: entry), pairedWorktreeIDs.contains(wtID) {
                selectedWorktreeIDs.remove(wtID)
                pairedWorktreeIDs.remove(wtID)
            }
        } else {
            selectBranchWithPair(entry)
        }
    }

    private func selectableRowIDs(repo: GitRepoInfo) -> [String] {
        // Visible row order: worktrees, then branches passing the filter.
        // Only selectable rows participate in shift ranges; grey rows inside
        // the range are skipped, not selected.
        let wt = engine.worktrees(for: repo).filter { $0.isRemovable }.map { $0.id }
        let checkoutBranch = engine.worktrees(for: repo).first { $0.isMainWorktree }?.branch
        let br = branchSort.sorted(engine.branches(for: repo).filter { branchFilter.matches($0) && isBranchSelectable($0) }, checkoutBranch: checkoutBranch, direction: sortDirection).map { $0.id }
        return wt + br
    }

    private func toggleRowRange(_ id: String, repo: GitRepoInfo) {
        let ids = selectableRowIDs(repo: repo)
        guard ids.contains(id) else { return }
        if let anchor = lastSelectedRowID, anchor != id,
           let from = ids.firstIndex(of: anchor), let to = ids.firstIndex(of: id) {
            let range = ids[min(from, to)...max(from, to)]
            for rowID in range {
                if let wt = engine.worktrees(for: repo).first(where: { $0.id == rowID }) {
                    selectedWorktreeIDs.insert(wt.id)
                } else if let branch = engine.branches(for: repo).first(where: { $0.id == rowID }) {
                    selectBranchWithPair(branch)
                }
            }
        } else {
            toggleRow(id, repo: repo)
        }
        lastSelectedRowID = id
    }

    private func handleRowTap(_ id: String, repo: GitRepoInfo) {
        if NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift) {
            toggleRowRange(id, repo: repo)
        } else {
            toggleRow(id, repo: repo)
            lastSelectedRowID = id
        }
    }

    private func toggleRow(_ id: String, repo: GitRepoInfo) {
        if let wt = engine.worktrees(for: repo).first(where: { $0.id == id }) {
            if selectedWorktreeIDs.contains(id) { selectedWorktreeIDs.remove(id) } else { selectedWorktreeIDs.insert(id) }
        } else if let branch = engine.branches(for: repo).first(where: { $0.id == id }) {
            toggleBranch(branch)
        }
    }

    private var deletableBranchIDs: Set<String> {
        Set(engine.repos.flatMap { repo in engine.branches(for: repo).filter { isBranchSelectable($0) }.map { $0.id } })
    }

    private var staleRepoIDs: Set<String> {
        Set(engine.repos.filter { repo in engine.worktrees(for: repo).contains { $0.isStale } }.map { $0.id })
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 44))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Text(String(localized: "Choose a folder to scan for git repositories."))
                .font(.title3)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
            if !lastFolder.isEmpty {
                Text(lastFolder)
                    .font(.callout)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }
            Button {
                scanFolder()
            } label: {
                Label(String(localized: "Choose Folder and Scan"), systemImage: "folder")
            }
            .buttonStyle(SimpleButtonStyle(icon: "folder", label: String(localized: "Choose Folder and Scan"), help: String(localized: "Pick a base folder and scan it for git repositories")))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Table

    private var tableArea: some View {
        ScrollView {
            VStack(spacing: 0) {
                if engine.isScanning && engine.repos.isEmpty && engine.scanProgress != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(engine.scanProgress!)
                            .font(.callout)
                            .padding(.leading, 6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                let wtByRepo = Dictionary(engine.repos.map { ($0.id, engine.worktrees(for: $0)) }, uniquingKeysWith: { a, _ in a })
                let visibleRepos = branchSort.sortedRepos(
                    engine.repos.filter { branchFilter.matchesRepo($0, mainWorktree: wtByRepo[$0.id]?.first { $0.isMainWorktree }) },
                    worktrees: wtByRepo,
                    direction: sortDirection
                )
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visibleRepos) { repo in
                        repoSection(repo)
                    }
                }
                if !engine.isScanning && engine.repos.isEmpty && engine.scanProgress == nil && engine.lastScanFolder != nil {
                    Text(String(localized: "No git repositories found in \(String(engine.lastScanFolder!.lastPathComponent)). Try another folder or increase scan depth."))
                        .font(.callout)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        .padding()
                }
                if !engine.repos.isEmpty && visibleRepos.isEmpty {
                    Text(String(localized: "No repositories match the current filter."))
                        .font(.callout)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                        .padding()
                }
            }
        }
    }

    private func repoSection(_ repo: GitRepoInfo) -> some View {
        let wts = engine.worktrees(for: repo)
        let mainBranch = wts.first { $0.isMainWorktree }?.branch
        let brs = branchSort.sorted(engine.branches(for: repo).filter { branchFilter.matches($0) }, checkoutBranch: mainBranch, direction: sortDirection)
        let collapsed = collapsedRepos.contains(repo.id)
        let removableWorktrees = wts.filter { $0.isRemovable }
        let allWorktreesSelected = !removableWorktrees.isEmpty && removableWorktrees.allSatisfy { selectedWorktreeIDs.contains($0.id) }
        let selectableBranches = engine.branches(for: repo).filter { isBranchSelectable($0) }
        let allBranchesSelected = !selectableBranches.isEmpty && selectableBranches.allSatisfy { selectedBranchIDs.contains($0.id) }
        // branch name -> paired removable worktree id, built once per section
        // instead of scanning the worktree list for every branch row render
        let pairedIDs: [String: String] = Dictionary(
            wts.filter { $0.isRemovable }.compactMap { wt in wt.branch.map { ($0, wt.id) } },
            uniquingKeysWith: { first, _ in first }
        )
        // Nested reading order: each worktree row is immediately followed by
        // the branch checked out in it, so the pairing reads parent/child
        // without scanning two separate lists. Only removable worktrees claim
        // a branch (the main checkout is the repo itself, not a pair),
        // unpaired branches keep their sorted order after the worktrees.
        let branchByName: [String: BranchEntry] = Dictionary(
            brs.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }
        )
        var nestedBranchIDs: Set<String> = []
        let wtsWithPaired: [(wt: WorktreeEntry, branch: BranchEntry?)] = wts.map { wt in
            let branch = wt.isRemovable ? wt.branch.flatMap { branchByName[$0] } : nil
            if let branch {
                nestedBranchIDs.insert(branch.id)
            }
            return (wt, branch)
        }
        let standaloneBranches = brs.filter { !nestedBranchIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                if repo.isBare {
                    Text(String(localized: "bare repository - read only"))
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.15))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
                Button {
                    if collapsed { collapsedRepos.remove(repo.id) } else { collapsedRepos.insert(repo.id) }
                } label: {
                    HStack {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.caption)
                        Text(repo.name)
                            .font(.headline)
                        Text(formatBytes(engine.totalWorktreeSize(for: repo)))
                            .font(.callout)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    if allWorktreesSelected {
                        removableWorktrees.forEach { selectedWorktreeIDs.remove($0.id) }
                    } else {
                        removableWorktrees.forEach { selectedWorktreeIDs.insert($0.id) }
                    }
                } label: {
                    Image(systemName: allWorktreesSelected ? "checkmark.square.fill" : "square.stack.3d.up")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: allWorktreesSelected ? "Deselect all worktrees in this repo" : "Select all worktrees in this repo"))
                .accessibilityValue(String(localized: allWorktreesSelected ? "All removable worktrees selected" : "Not all removable worktrees selected"))
                .help(String(localized: allWorktreesSelected ? "Deselect all worktrees in this repo" : "Select all worktrees in this repo"))
                .disabled(removableWorktrees.isEmpty || engine.isOperating)
                Button {
                    if allBranchesSelected {
                        for branch in selectableBranches where selectedBranchIDs.contains(branch.id) {
                            toggleBranch(branch)
                        }
                    } else {
                        selectableBranches.forEach { selectBranchWithPair($0) }
                    }
                } label: {
                    Image(systemName: allBranchesSelected ? "checkmark.square.fill" : "arrow.triangle.branch")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: allBranchesSelected ? "Deselect all branches in this repo" : "Select all branches in this repo"))
                .accessibilityValue(String(localized: allBranchesSelected ? "All selectable branches selected" : "Not all selectable branches selected"))
                .help(String(localized: allBranchesSelected ? "Deselect all selectable branches in this repo" : "Select all selectable branches in this repo, except main and master. Worktrees checked out on selected branches are selected too."))
                .disabled(selectableBranches.isEmpty || engine.isOperating)
            }
            .contextMenu { repoContextMenu(repo, mainWorktree: wts.first { $0.isMainWorktree }) }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            if !collapsed {
                Group {
                    ForEach(wtsWithPaired, id: \.wt.id) { pair in
                        WorktreeRow(entry: pair.wt, isSelected: pair.wt.isStale ? selectedStaleRepoIDs.contains(repo.id) : selectedWorktreeIDs.contains(pair.wt.id), hasError: engine.rowErrors[pair.wt.id], onReturn: returnClosure(for: pair.wt, repo: repo), returnDisabled: engine.isOperating) {
                            if pair.wt.isRemovable {
                                handleRowTap(pair.wt.id, repo: repo)
                            } else if pair.wt.isStale {
                                // stale rows select the repo for pruning, not the worktree
                                if selectedStaleRepoIDs.contains(repo.id) {
                                    selectedStaleRepoIDs.remove(repo.id)
                                } else {
                                    selectedStaleRepoIDs.insert(repo.id)
                                }
                            }
                        }
                        if let branch = pair.branch {
                            BranchRow(entry: branch, isSelected: selectedBranchIDs.contains(branch.id), hasError: engine.rowErrors[branch.id], selectable: isBranchSelectable(branch), paired: pairedIDs[branch.name] != nil, nested: true) {
                                if isBranchSelectable(branch) {
                                    handleRowTap(branch.id, repo: repo)
                                }
                            }
                            .padding(.leading, 20)
                        }
                    }
                    ForEach(standaloneBranches) { entry in
                        BranchRow(entry: entry, isSelected: selectedBranchIDs.contains(entry.id), hasError: engine.rowErrors[entry.id], selectable: isBranchSelectable(entry), paired: pairedIDs[entry.name] != nil) {
                            if isBranchSelectable(entry) {
                                handleRowTap(entry.id, repo: repo)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            Divider()
        }
    }

    private var operationBar: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(engine.operationProgress ?? "")
                .font(.callout)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 6)
        .background(ThemeColors.shared(for: colorScheme).primaryBG)
    }

    // MARK: - Action bar

    private var selectedRemovableWorktrees: [WorktreeEntry] {
        engine.selectedWorktrees(selectedWorktreeIDs).filter { $0.isRemovable }
    }

    private var selectedDeletableBranches: [BranchEntry] {
        engine.selectedBranches(selectedBranchIDs).filter { isBranchSelectable($0) }
    }

    private var selectedStaleRepos: [GitRepoInfo] {
        engine.repos.filter { selectedStaleRepoIDs.contains($0.id) }
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            Spacer()
            Button {
                showBranchConfirm = true
            } label: {
                Text(String(localized: "Delete \(String(selectedDeletableBranches.count)) Branches…"))
            }
            .buttonStyle(SimpleButtonStyle(icon: "scissors", label: String(localized: "Delete \(String(selectedDeletableBranches.count)) Branches…"), help: String(localized: "Delete the selected merged branches")))
            .disabled(selectedDeletableBranches.isEmpty || engine.isOperating)
            Button {
                showWorktreeConfirm = true
            } label: {
                Text(String(localized: "Remove \(String(selectedRemovableWorktrees.count)) Worktrees…"))
            }
            .buttonStyle(SimpleButtonStyle(icon: "trash", label: String(localized: "Remove \(String(selectedRemovableWorktrees.count)) Worktrees…"), help: String(localized: "Remove the selected worktree folders")))
            .disabled(selectedRemovableWorktrees.isEmpty || engine.isOperating)
            Button {
                showPruneConfirm = true
            } label: {
                Text(String(localized: "Prune"))
            }
            .buttonStyle(SimpleButtonStyle(icon: "gobackward.minus", label: String(localized: "Prune"), help: String(localized: "Prune stale worktree metadata entries")))
            .disabled(selectedStaleRepos.isEmpty || engine.isOperating)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
        .background(ThemeColors.shared(for: colorScheme).primaryBG)
    }

    // MARK: - Confirmations

    private var worktreeConfirmSheet: some View {
        let entries = selectedRemovableWorktrees
        let skippedDirty = entries.filter { $0.dirtyFileCount > 0 && !forceRemove }.count
        let included = entries.filter { $0.dirtyFileCount == 0 || forceRemove }
        let freed = included.reduce(Int64(0)) { $0 + $1.sizeBytes }
        return StandardSheetView(
            title: String(localized: "Remove \(String(entries.count)) worktrees? (keeps their branches)"),
            width: 480,
            height: 450,
            onClose: { showWorktreeConfirm = false }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "This deletes the checked-out folders from disk. Branches and commit history stay in their repositories."))
                    .font(.callout)
                Text(String(localized: "Folders to remove:"))
                    .font(.callout)
                    .fontWeight(.semibold)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(entries) { entry in
                            Text(worktreeLine(entry))
                                .font(.caption)
                        }
                    }
                }
                .frame(maxHeight: 140)
                Text(String(localized: "Frees about \(String(formatBytes(freed)).description). Commits are not lost; branches remain and can be checked out again."))
                    .font(.callout)
                if skippedDirty > 0 {
                    Text(String(localized: "Skipped: \(String(skippedDirty)) worktree(s) have uncommitted changes (enable force remove to include them - changes will be lost)."))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(String(localized: "Folders are deleted immediately, not moved to Trash."))
                    .font(.caption)
                    .foregroundStyle(.orange)
                Toggle(String(localized: "Force remove dirty worktrees"), isOn: $forceRemove)
                    .disabled(false)
                Toggle(String(localized: "Also delete their branches"), isOn: $deleteWorktreeBranches)
                    .help(String(localized: "Only merged branches are deleted. Unmerged branches stay."))
            }
        } actionButtons: {
            HStack {
                Button(String(localized: "Cancel")) { showWorktreeConfirm = false }
                Button(String(localized: "Remove \(String(included.count)) Worktrees")) {
                    let toRemove = included
                    let deleteBranches = deleteWorktreeBranches
                    showWorktreeConfirm = false
                    Task {
                        await engine.removeWorktrees(toRemove, force: forceRemove, deleteAssociatedBranches: deleteBranches)
                        selectedWorktreeIDs = []
                        forceRemove = false
                        deleteWorktreeBranches = false
                    }
                }
                .disabled(included.isEmpty || engine.isOperating)
            }
        }
    }

    private func returnClosure(for entry: WorktreeEntry, repo: GitRepoInfo) -> (() -> Void)? {
        guard entry.isMainWorktree,
              let defaultBranch = repo.defaultBranch,
              entry.branch != defaultBranch else { return nil }
        return { pendingReturnEntry = entry }
    }

    // MARK: - Repo context menu

    @ViewBuilder
    private func repoContextMenu(_ repo: GitRepoInfo, mainWorktree: WorktreeEntry?) -> some View {
        Button {
            Task { await engine.refresh(repo: repo) }
        } label: {
            Label(String(localized: "Refresh"), systemImage: "arrow.clockwise")
        }
        .disabled(engine.isOperating || engine.isScanning)
        Button {
            // repo.path is always the owning root, also for repos discovered
            // through a linked worktree; revealing it shows the .git folder's
            // parent, which is what "the repository" means on disk
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)])
        } label: {
            Label(String(localized: "Reveal in Finder"), systemImage: "folder")
        }
        Button {
            pendingRepoRemoval = repo
        } label: {
            Label(String(localized: "Remove repository completely…"), systemImage: "trash")
        }
        .disabled(engine.isOperating)
        // same guard as the row-level Return button: only offer the switch
        // when the main checkout actually sits somewhere else
        if let mainWorktree,
           let defaultBranch = repo.defaultBranch,
           mainWorktree.branch != defaultBranch {
            Button {
                pendingReturnEntry = mainWorktree
            } label: {
                Label(String(localized: "Return main checkout to default branch"), systemImage: "arrow.uturn.backward")
            }
            .disabled(engine.isOperating)
        }
    }

    private func removeRepoConfirmSheet(_ repo: GitRepoInfo) -> some View {
        StandardSheetView(
            title: String(localized: "Remove \(String(repo.name)) completely?"),
            width: 480,
            height: 360,
            onClose: { pendingRepoRemoval = nil }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "The entire repository folder moves to the Trash: the main checkout, every linked worktree, all branches, history and stashes."))
                    .font(.callout)
                Text(repo.path)
                    .font(.caption)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(String(localized: "This cannot be undone from Pearcleaner, only by restoring the folders from the Trash."))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } actionButtons: {
            HStack {
                Button(String(localized: "Cancel")) { pendingRepoRemoval = nil }
                Button(String(localized: "Move to Trash"), role: .destructive) {
                    pendingRepoRemoval = nil
                    Task {
                        await engine.removeRepository(repo)
                    }
                }
                .disabled(engine.isOperating)
            }
        }
    }

    private func returnConfirmSheet(_ entry: WorktreeEntry) -> some View {
        let defaultBranch = engine.repos.first { $0.id == entry.repoID }?.defaultBranch ?? ""
        return StandardSheetView(
            title: String(localized: "Return to \(String(defaultBranch))?"),
            width: 460,
            height: 300,
            onClose: { pendingReturnEntry = nil }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "The main checkout folder switches back to \(String(defaultBranch)). Nothing is deleted, the previous branch is untouched and stays selectable."))
                    .font(.callout)
                Text(String(localized: "Uncommitted changes would be lost, so the action refuses to run while the folder has uncommitted changes."))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } actionButtons: {
            HStack {
                Button(String(localized: "Cancel")) { pendingReturnEntry = nil }
                Button(String(localized: "Return to \(String(defaultBranch))")) {
                    let toSwitch = entry
                    pendingReturnEntry = nil
                    Task {
                        await engine.switchMainCheckout(toSwitch)
                    }
                }
                .disabled(engine.isOperating)
            }
        }
    }

    private func worktreeLine(_ entry: WorktreeEntry) -> String {
        let branchPart: String
        if let branch = entry.branch {
            branchPart = String(localized: "branch: \(String(branch))")
        } else if let sha = entry.detachedSHA {
            branchPart = String(localized: "detached at \(String(sha))")
        } else {
            branchPart = ""
        }
        return String(localized: "\(String(entry.path)) (\(String(branchPart))) - \(String(formatBytes(entry.sizeBytes)))")
    }

    private var branchConfirmSheet: some View {
        let entries = selectedDeletableBranches
        let unmergedCount = entries.filter { !$0.isMergedIntoDefault && !$0.mergedViaSquash }.count
        let pairCount = Set(entries.compactMap { pairedWorktreeID(for: $0) }).count
        return StandardSheetView(
            title: String(localized: "Delete \(String(entries.count)) branches?"),
            width: 440,
            height: (unmergedCount > 0 ? 320 : 280) + (pairCount > 0 ? 40 : 0),
            onClose: { showBranchConfirm = false }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if unmergedCount > 0 {
                    Text(String(localized: "\(String(unmergedCount)) of them are not merged anywhere. Deleting those branches loses their commits permanently."))
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else {
                    Text(String(localized: "All selected branches are fully merged, so deleting them loses no commits. Squash-merged branches are included: their patch is already in the default branch. Removing a branch deletes its ref, not the working files or the repository."))
                        .font(.callout)
                }
                if pairCount > 0 {
                    Text(String(localized: "\(String(pairCount)) of them are checked out in a worktree. The worktree folder is removed together with the branch."))
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                Text(String(localized: "Branches: \(String(entries.map(\.name).joined(separator: ", ")))"))
                    .font(.callout)
            }
        } actionButtons: {
            HStack {
                Button(String(localized: "Cancel")) { showBranchConfirm = false }
                Button(String(localized: "Delete \(String(entries.count)) Branches")) {
                    let toDelete = entries
                    let unmergedOK = unmergedCount > 0
                    let pairIDs = Set(toDelete.compactMap { pairedWorktreeID(for: $0) })
                    let pairEntries = engine.selectedWorktrees(pairIDs).filter { $0.isRemovable }
                    showBranchConfirm = false
                    Task {
                        if !pairEntries.isEmpty {
                            await engine.removeWorktrees(pairEntries, force: false)
                        }
                        await engine.deleteBranches(toDelete, allowUnmerged: unmergedOK)
                        selectedBranchIDs = []
                        pairedWorktreeIDs = []
                    }
                }
                .disabled(entries.isEmpty || engine.isOperating)
            }
        }
    }

    private var pruneConfirmSheet: some View {
        let repos = selectedStaleRepos
        let staleCounts = repos.map { repo in engine.worktrees(for: repo).filter { $0.isStale }.count }
        let totalStale = staleCounts.reduce(0, +)
        return StandardSheetView(
            title: String(localized: "Prune \(String(totalStale)) stale entries?"),
            width: 480,
            height: 320,
            onClose: { showPruneConfirm = false }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "Pruning clears worktree metadata entries whose folders no longer exist. No files are deleted."))
                    .font(.callout)
                Text(String(localized: "Repositories:"))
                    .font(.callout)
                    .fontWeight(.semibold)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(repos.enumerated()), id: \.offset) { index, repo in
                            Text(String(localized: "\(String(repo.name)) - \(String(staleCounts[index])) stale"))
                                .font(.caption)
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
        } actionButtons: {
            HStack {
                Button(String(localized: "Cancel")) { showPruneConfirm = false }
                Button(String(localized: "Prune \(String(totalStale)) Entries")) {
                    let toPrune = repos
                    showPruneConfirm = false
                    Task {
                        await engine.prune(repos: toPrune)
                        selectedStaleRepoIDs = []
                    }
                }
                .disabled(totalStale == 0 || engine.isOperating)
            }
        }
    }

    // MARK: - Folder picking

    private func scanFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a folder to scan for git repositories")
        if !lastFolder.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: lastFolder)
        }
        if panel.runModal() == .OK, let url = panel.url {
            handlePickedFolder(url, engine: engine)
        }
    }

    // engine comes in as a parameter so the post-pick body stays callable on
    // an unhosted view value; @EnvironmentObject traps outside a hierarchy
    func handlePickedFolder(_ url: URL, engine: GitCleanupEngine) {
        lastFolder = url.path
        selectedWorktreeIDs = []
        selectedBranchIDs = []
        selectedStaleRepoIDs = []
        engine.startScan(folder: url, depth: depth)
    }
}

// MARK: - Rows

struct WorktreeRow: View {
    let entry: WorktreeEntry
    let isSelected: Bool
    let hasError: String?
    var onReturn: (() -> Void)? = nil
    var returnDisabled: Bool = false
    let onToggle: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var showDetail = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(entry.isRemovable ? (isSelected ? Color.accentColor : ThemeColors.shared(for: colorScheme).secondaryText) : ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.4))
                .onTapGesture { onToggle() }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    ZStack {
                        Image(systemName: "folder")
                            .font(.caption)
                            .foregroundStyle(entry.isMainWorktree ? ThemeColors.shared(for: colorScheme).accent : ThemeColors.shared(for: colorScheme).secondaryText)
                        if !entry.isMainWorktree {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 6))
                                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                                .offset(x: 1, y: -2)
                        }
                    }
                    Text(entry.path)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if entry.isMainWorktree {
                        badge(String(localized: "main checkout"))
                    }
                    if entry.isStale {
                        badge(String(localized: "stale"), color: .orange)
                    }
                    if let sha = entry.detachedSHA {
                        badge(String(localized: "detached at \(String(sha))"))
                    }
                }
                HStack(spacing: 8) {
                    if let branch = entry.branch {
                        Text(String(localized: "branch: \(String(branch))"))
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    Text(formatBytes(entry.sizeBytes))
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    if let date = entry.lastCommitDate {
                        Text(formatRelativeTime(date))
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    if entry.dirtyFileCount > 0 {
                        badge(String(localized: "\(String(entry.dirtyFileCount)) uncommitted"), color: .orange)
                    }
                    if let err = hasError {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            if let onReturn {
                Button(action: onReturn) {
                    Label(String(localized: "Return to default branch"), systemImage: "arrow.uturn.backward")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                .help(String(localized: "Switches the main checkout folder back to the default branch. Nothing is deleted, the previous branch is untouched and stays selectable."))
                .disabled(returnDisabled)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
        .onTapGesture(count: 2) { showDetail = true }
        .contextMenu {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.path, forType: .string)
            } label: {
                Label(String(localized: "Copy Worktree Path"), systemImage: "doc.on.doc")
            }
        }
        .popover(isPresented: $showDetail) {
            worktreeDetail
        }
        // Faint folder tint separates worktree rows from branch rows at a
        // glance; 6% keeps it a background hint, not a highlight
        .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
        .padding(.vertical, 4)
    }

    private func badge(_ text: String, color: Color = .blue) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private var worktreeDetail: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let author = entry.lastCommitAuthor {
                Text(String(localized: "Author: \(String(author))")).font(.callout)
            }
            if let subject = entry.lastCommitSubject {
                Text(String(localized: "Subject: \(String(subject))")).font(.callout)
            }
            if let date = entry.lastCommitDate {
                Text(String(localized: "Last commit: \(String(date.formatted()))")).font(.callout)
            }
            if let committer = entry.lastCommitCommitter {
                Text(String(localized: "Committer: \(String(committer))")).font(.callout)
            }
            if let email = entry.lastCommitEmail {
                Text(String(localized: "Committer email: \(String(email))")).font(.callout)
            }
            if entry.commitCount > 0 {
                Text(String(localized: "Commits: \(String(entry.commitCount))")).font(.callout)
            }
            if let created = entry.createdAt {
                Text(String(localized: "Created: \(String(created.formatted()))")).font(.callout)
            }
            if entry.isStale {
                Text(String(localized: "Stale entry: the folder no longer exists. Use Prune to clear it.")).font(.callout)
            }
        }
        .frame(width: 300, alignment: .leading)
        .padding()
    }
}

struct BranchRow: View {
    let entry: BranchEntry
    let isSelected: Bool
    let hasError: String?
    let selectable: Bool
    let paired: Bool
    var nested: Bool = false
    let onToggle: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var showDetail = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selectable ? (isSelected ? Color.accentColor : ThemeColors.shared(for: colorScheme).secondaryText) : ThemeColors.shared(for: colorScheme).secondaryText.opacity(0.4))
                .onTapGesture { onToggle() }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption)
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    Text(entry.name)
                        .font(.callout)
                    if entry.isDefault {
                        badge(String(localized: "default branch"))
                    }
                    if entry.isMergedIntoDefault && !entry.isDefault {
                        badge(String(localized: "merged"), color: .green)
                    }
                    if entry.mergedViaSquash && !entry.isMergedIntoDefault && !entry.isDefault {
                        badge(String(localized: "merged (squash)"), color: .green)
                    }
                    if entry.checkedOutInWorktree {
                        badge(String(localized: "checked out"), color: .orange)
                    }
                    if paired {
                        badge(String(localized: "has worktree"), color: .blue)
                    }
                    if !entry.isDefault && !entry.isMergedIntoDefault && !entry.mergedViaSquash {
                        badge(String(localized: "unmerged"), color: .orange)
                    }
                }
                HStack(spacing: 8) {
                    if let date = entry.lastCommitDate {
                        Text(formatRelativeTime(date))
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    if !entry.isDefault && !entry.mergedViaSquash && (entry.aheadOfDefault > 0 || entry.behindDefault > 0) {
                        Text(String(localized: "ahead \(String(entry.aheadOfDefault)) / behind \(String(entry.behindDefault))"))
                            .font(.caption)
                            .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                    }
                    if let err = hasError {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture { onToggle() }
        .onTapGesture(count: 2) { showDetail = true }
        .contextMenu {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.name, forType: .string)
            } label: {
                Label(String(localized: "Copy Branch Name"), systemImage: "doc.on.doc")
            }
        }
        .popover(isPresented: $showDetail) {
            branchDetail
        }
        .background(
            // nested branch rows repeat the worktree tint slightly stronger,
            // so the pair reads as one group at a glance
            nested ? Color.blue.opacity(0.10) : Color.blue.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 4)
        )
        .padding(.vertical, 4)
    }

    private func badge(_ text: String, color: Color = .blue) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private var branchDetail: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let author = entry.lastCommitAuthor {
                Text(String(localized: "Author: \(String(author))")).font(.callout)
            }
            if let subject = entry.lastCommitSubject {
                Text(String(localized: "Subject: \(String(subject))")).font(.callout)
            }
            if let date = entry.lastCommitDate {
                Text(String(localized: "Last commit: \(String(date.formatted()))")).font(.callout)
            }
            if let committer = entry.committer {
                Text(String(localized: "Committer: \(String(committer))")).font(.callout)
            }
            if let email = entry.committerEmail {
                Text(String(localized: "Committer email: \(String(email))")).font(.callout)
            }
            if entry.commitCount > 0 {
                Text(String(localized: "Commits: \(String(entry.commitCount))")).font(.callout)
            }
            if let created = entry.creationDate {
                Text(String(localized: "Created: \(String(created.formatted()))")).font(.callout)
            }
            if !entry.isDefault {
                Text(String(localized: "Ahead \(String(entry.aheadOfDefault)) / behind \(String(entry.behindDefault)) relative to the default branch.")).font(.callout)
            }
        }
        .frame(width: 300, alignment: .leading)
        .padding()
    }
}
