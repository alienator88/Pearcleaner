//
//  SpaceLensView.swift
//  Pearcleaner
//

import SwiftUI
import AlinFoundation

@MainActor
final class SpaceLensViewModel: ObservableObject {
    @Published var rootNode: SpaceLensNode?
    @Published var focusedNodeID: UUID?
    @Published var phase: SpaceLensScanPhase = .idle
    @Published var lastTarget: URL?
    @Published var lastTargetWasFullDisk = false
    @Published var trashError: String?
    // Live child scans (lazy drill-down, post-trash rescans). The indicator stays
    // on while any of them runs even though the main scan phase is already complete
    @Published private(set) var runningChildScanCount = 0
    // Level the active scan is currently measuring (BFS depth); nil when idle
    @Published private(set) var scanningLevel: Int?

    private let scanner = SpaceLensScanner()
    // Serial queue of scan requests: user-added folders wait here while another
    // target measures, each running breadth-first when its turn comes
    let scanQueue = ScanQueue()
    private var scanTask: Task<Void, Never>?

    init() {
        // The pump hands each dequeued item back to startScan; finishCurrent
        // re-pumps after every scan lands, which is what makes the queue drain
        scanQueue.starter = { [weak self] item in
            self?.startScan(target: item.target, isFullDisk: item.isFullDisk,
                            withPrivilege: item.withPrivilege, maxDepth: item.maxDepth)
        }
    }

    // Bumps on every startScan; a completion handler that lands after a restart
    // must not publish its stale tree or touch the new scan's phase. UUID() is
    // fine here, it only needs to differ across restarts of the same session.
    private var scanGeneration = UUID()
    private var childScanTasks: [UUID: Task<Void, Never>] = [:]
    private var permissionRetryTask: Task<Void, Never>?
    private(set) var lastTargetUsedPrivilege = false
    private(set) var scanDepth = 1

    var focusedNode: SpaceLensNode? {
        guard let root = rootNode else { return nil }
        guard let id = focusedNodeID else { return root }
        return root.child(withID: id) ?? root
    }

    var hasAccessErrors: Bool {
        rootNode?.hasAccessErrors() ?? false
    }

    var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    var scanningPath: String? {
        if case .scanning(let path) = phase { return path }
        return nil
    }

    // Queue-driven scan entry. A free queue starts the scan immediately; a busy
    // one parks the request as a pending row (deduped by target, privilege and
    // depth) and starts it when the current scan lands.
    func enqueueScan(target: URL, isFullDisk: Bool, withPrivilege: Bool = false, maxDepth: Int = 1) {
        if isScanning || phase.isWaitingForPermissions {
            scanQueue.enqueue(target: target, isFullDisk: isFullDisk, withPrivilege: withPrivilege, maxDepth: maxDepth)
        } else {
            startScan(target: target, isFullDisk: isFullDisk, withPrivilege: withPrivilege, maxDepth: maxDepth)
        }
    }

    func startScan(target: URL, isFullDisk: Bool, withPrivilege: Bool = false, maxDepth: Int = 1) {
        cancelRunningWork()
        let generation = UUID()
        scanGeneration = generation
        scanningLevel = nil
        // Every scan owns the queue slot: a direct restart (Resume, level
        // change) replaces whatever ran before it, and its completion frees
        // the slot so the queue pumps the next pending folder
        scanQueue.claim(ScanQueueItem(id: UUID(), target: target, isFullDisk: isFullDisk,
                                      withPrivilege: withPrivilege, maxDepth: maxDepth))
        lastTarget = target
        lastTargetWasFullDisk = isFullDisk
        lastTargetUsedPrivilege = withPrivilege
        scanDepth = maxDepth
        focusedNodeID = nil

        // A TCC-protected target without Full Disk Access parks the walker on the
        // OS consent dialog with nothing to show for it; gate the scan behind the
        // grant and surface the wait instead. Targets that can never reach a
        // protected folder scan normally without FDA
        if withPrivilege || !FullDiskAccessProbe.targetMayHitTCC(target.path)
            || FullDiskAccessProbe.isGranted() {
            phase = .scanning(target.path)
            ViewActivityManager.shared.begin(.spaceLens, label: String(localized: "Scanning disk usage"))
        } else {
            phase = .waitingForPermissions(target.path)
            // No activity entry while parked on the permission wait: there is
            // no work running, and a spinner would claim otherwise.
            return
        }

        scanTask = Task { [weak self] in
            guard let self else { return }

            let partial: (SpaceLensNode) async -> Void = { tree in
                await MainActor.run {
                    // Partial publishes of an aborted scan must not overwrite the
                    // newer scan's tree, and must never flip the new scan's phase
                    guard self.scanGeneration == generation else { return }
                    self.rootNode = tree
                }
            }

            let levelFinished: (Int) async -> Void = { level in
                await MainActor.run {
                    guard self.scanGeneration == generation else { return }
                    self.scanningLevel = level
                }
            }

            var tree: SpaceLensNode?
            if withPrivilege {
                tree = await self.scanner.privilegedScan(duPath: target.path, rootName: target.lastPathComponent, onPartialTree: partial)
            } else {
                tree = await self.scanner.breadthFirstScan(target: target, isFullDisk: isFullDisk, maxDepth: maxDepth, onPartialTree: partial, onLevelFinished: levelFinished)
            }

            await MainActor.run {
                guard self.scanGeneration == generation else { return }
                self.scanningLevel = nil
                if let tree {
                    self.rootNode = tree
                    if case .scanning = self.phase {
                        self.phase = .complete
                    }
                } else if case .scanning = self.phase {
                    self.phase = .cancelled
                }
                // This run owned the scanning activity only when it started
                // one (startScan skips it while parked on the permission
                // wait). Match on the phase this run left behind, not on a
                // post-transition re-read that can never match.
                if self.phase == .complete || self.phase == .cancelled {
                    ViewActivityManager.shared.end(.spaceLens)
                }
                if self.focusedNodeID != nil && self.rootNode?.child(withID: self.focusedNodeID!) == nil {
                    self.focusedNodeID = nil
                }
                // Free the queue slot so the next pending target starts; no-op
                // for scans started outside the queue
                self.scanQueue.finishCurrent()
            }
        }
    }

    // Re-arms the scan parked in waitingForPermissions: opens the FDA pane, then
    // polls the probe and restarts the scan with the remembered settings once the
    // grant lands. A repeated press replaces the pending poll.
    func retryAfterPermissions() {
        guard case .waitingForPermissions = phase, let target = lastTarget else { return }
        permissionRetryTask?.cancel()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        permissionRetryTask = Task { [weak self] in
            // Short bursts: TCC grants only register system-wide on a fresh read,
            // and polling forever after a refusal would spin the CPU for nothing
            for _ in 0..<600 {
                guard let self, !Task.isCancelled else { return }
                if FullDiskAccessProbe.isGranted() {
                    await MainActor.run {
                        guard case .waitingForPermissions = self.phase else { return }
                        self.startScan(target: target,
                                       isFullDisk: self.lastTargetWasFullDisk,
                                       withPrivilege: self.lastTargetUsedPrivilege,
                                       maxDepth: self.scanDepth)
                    }
                    return
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // Cancels the active scan only; pending queue rows survive, the queue
    // pumps the next folder when the cancelled scan's task lands. A parked
    // scan (permission wait) owns the slot without a task, so its cancel
    // frees the slot directly.
    func cancelScan() {
        let wasParked = phase.isWaitingForPermissions
        cancelRunningWork()
        if wasParked {
            scanQueue.abandonCurrent()
        }
    }

    // Stop the running scan and the permission poll without touching queue
    // state: startScan's claim overwrites the slot anyway, and pumping here
    // would stomp the scan the restart is about to begin.
    private func cancelRunningWork() {
        scanTask?.cancel()
        permissionRetryTask?.cancel()
        permissionRetryTask = nil
        Task { [scanner] in
            await scanner.cancel()
        }
        if case .scanning = phase {
            phase = .cancelled
            ViewActivityManager.shared.end(.spaceLens)
        } else if case .waitingForPermissions = phase {
            phase = .cancelled
        }
        scanTask = nil
    }

    // Cancels the main scan, every running child scan, and drops every pending
    // queue row; the cancel button must mean "stop everything this view is
    // measuring", including what has not started yet. Pending rows clear
    // first: a parked scan's abandon would otherwise pump the next row and
    // restart it right before the clear.
    func cancelAllScans() {
        scanQueue.clearPending()
        cancelScan()
        for task in childScanTasks.values {
            task.cancel()
        }
    }

    func drill(to node: SpaceLensNode) {
        if node.children.isEmpty && node.accessError == nil && !node.isAggregated {
            expandAndFocus(node: node)
            return
        }
        guard !node.isAggregated else { return }
        focusedNodeID = node.id
    }

    func drillUp(to node: SpaceLensNode) {
        focusedNodeID = node.id == rootNode?.id ? nil : node.id
    }

    // Lazy drill-down: childless folders load their subtree on first click, then focus
    private func expandAndFocus(node: SpaceLensNode) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: node.url.path, isDirectory: &isDir), isDir.boolValue else { return }
        focusedNodeID = node.id
        let skipFirmlinks = node.url.path == "/" || node.url.path == "/System"
        runChildScan {
            try? await self.scanner.rescanSubtree(at: node.url, skipFirmlinks: skipFirmlinks, maxDepth: self.scanDepth)
        } onSuccess: { [weak self] replacement in
            guard let self else { return }
            let root = self.rootNode?.replacing(nodeID: node.id, with: replacement) ?? replacement
            self.rootNode = root.sortedBySize()
            self.focusedNodeID = replacement.id
            self.clearStaleFocus()
        }
    }

    func breadcrumbPath() -> [SpaceLensNode] {
        guard let root = rootNode else { return [] }
        guard let id = focusedNodeID else { return [root] }
        return root.path(toID: id)
    }

    func trash(node: SpaceLensNode) {
        do {
            try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
            playTrashSound()
            rescanSubtree(node: node)
        } catch {
            trashError = error.localizedDescription
        }
    }

    // Child scans must not clobber the main scan task slot: a lazy drill-down
    // starting mid-main-scan used to overwrite scanTask, leaving the original
    // scan running with no handle to cancel it.
    private func runChildScan(operation: @escaping () async throws -> SpaceLensNode?,
                              onSuccess: @escaping (SpaceLensNode) -> Void,
                              onMissingPath: (() -> Void)? = nil) {
        let key = UUID()
        let task = Task { [weak self, key] in
            guard let self else { return }
            await MainActor.run {
                self.runningChildScanCount += 1
                // Lazy drill-downs and post-trash rescans count as background
                // work too; they reuse the same page activity slot.
                if self.runningChildScanCount == 1 {
                    ViewActivityManager.shared.begin(.spaceLens, label: String(localized: "Scanning folders"))
                }
            }
            let replacement = try? await operation()
            await MainActor.run {
                self.runningChildScanCount = max(0, self.runningChildScanCount - 1)
                self.childScanTasks.removeValue(forKey: key)
                if self.runningChildScanCount == 0 {
                    ViewActivityManager.shared.end(.spaceLens)
                }
                // A cancelled child scan leaves half-walked results behind; applying
                // them would clobber the tree with wrong sizes right after Cancel
                guard !Task.isCancelled else { return }
                if let replacement {
                    onSuccess(replacement)
                } else {
                    onMissingPath?()
                }
            }
        }
        childScanTasks[key] = task
    }

    private func clearStaleFocus() {
        if let id = focusedNodeID, rootNode?.child(withID: id) == nil {
            focusedNodeID = nil
        }
    }

    func rescanSubtree(node: SpaceLensNode) {
        guard let parent = rootNode?.parent(ofID: node.id) ?? rootNode else { return }
        // Full-disk trees must prune the firmlink mirror below /System, or the
        // refresh walks the Data volume a second time
        let skipFirmlinks = lastTargetUsedPrivilege || lastTargetWasFullDisk
            || node.url.path == "/" || node.url.path == "/System"
        runChildScan {
            try? await self.scanner.rescanSubtree(at: node.url, skipFirmlinks: skipFirmlinks, maxDepth: self.scanDepth)
        } onSuccess: { [weak self] replacement in
            guard let self else { return }
            let root = self.rootNode?.replacing(nodeID: node.id, with: replacement) ?? replacement
            self.rootNode = root.sortedBySize()
            self.clearStaleFocus()
        } onMissingPath: { [weak self] in
            // Path is gone: drop the stale child and recompute the parent so
            // ancestors rebalance through the replacing() delta
            guard let self else { return }
            var parentCopy = parent
            parentCopy.children.removeAll { $0.id == node.id }
            parentCopy.size = parentCopy.children.reduce(Int64(0)) { $0 + $1.size }
            let root = self.rootNode?.replacing(nodeID: parent.id, with: parentCopy) ?? parentCopy
            self.rootNode = root.sortedBySize()
            self.clearStaleFocus()
        }
    }
}

struct SpaceLensView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject private var viewModel: SpaceLensViewModel
    @Environment(\.colorScheme) var colorScheme
    // First launch or whenever the user has never switched modes: open with the
    // style picked in Settings. After a manual switch the per-session choice wins.
    @AppStorage("settings.spacelens.displayMode") private var displayModeRaw = UserDefaults.standard.object(forKey: "settings.spacelens.displayMode") as? String ?? UserDefaults.standard.string(forKey: "settings.spacelens.defaultMode") ?? SpaceLensDisplayMode.treemap.rawValue
    @AppStorage("settings.spacelens.lastPath") private var lastPath = ""
    // First open or whenever the user has never changed levels in-session: start
    // from the Settings default. After a manual change the per-session choice wins.
    @AppStorage("settings.spacelens.levels") private var levels = UserDefaults.standard.object(forKey: "settings.spacelens.levels") as? Int ?? UserDefaults.standard.object(forKey: "settings.spacelens.defaultLevels") as? Int ?? 3
    @State private var pendingTrashNode: SpaceLensNode?
    @State private var pendingLevels: Int?
    @State private var keyMonitor: Any?

    private var displayMode: SpaceLensDisplayMode {
        get { SpaceLensDisplayMode(rawValue: displayModeRaw) ?? .treemap }
        set { displayModeRaw = newValue.rawValue }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if case .waitingForPermissions(let path) = viewModel.phase {
                    waitingForPermissions(path: path)
                } else if viewModel.rootNode != nil || viewModel.isScanning {
                    chartArea
                } else {
                    emptyState
                }
            }
            .frame(minWidth: 680, minHeight: 380)
        }
        .onAppear {
            if viewModel.phase == .idle, viewModel.rootNode == nil, !lastPath.isEmpty {
                viewModel.startScan(target: URL(fileURLWithPath: lastPath), isFullDisk: false, maxDepth: levels)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SpaceLensViewShouldRefresh"))) { _ in
            if let target = viewModel.lastTarget {
                viewModel.startScan(target: target, isFullDisk: viewModel.lastTargetWasFullDisk,
                                     withPrivilege: viewModel.lastTargetUsedPrivilege, maxDepth: levels)
            }
        }
        // Delete (backspace) goes up one focus level, like Finder's cmd+up in
        // column view. The chart is Canvas-based and never becomes first
        // responder, so onKeyPress would silently swallow nothing; a local
        // NSEvent monitor handles the key while the window is key
        .onAppear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 51, // delete/backspace
                      event.charactersIgnoringModifiers == "\u{7F}",
                      viewModel.focusedNode != nil else { return event }
                goUpOneLevel()
                return nil
            }
        }
        .onDisappear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            keyMonitor = nil
        }
        .confirmationDialog(
            String(localized: "Move “\(pendingTrashNode?.name ?? "")” to Trash?"),
            isPresented: Binding(
                get: { pendingTrashNode != nil },
                set: { if !$0 { pendingTrashNode = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Move to Trash"), role: .destructive) {
                if let node = pendingTrashNode {
                    viewModel.trash(node: node)
                }
                pendingTrashNode = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) { pendingTrashNode = nil }
        } message: {
            Text(String(localized: "It stays in Trash until you empty it."))
        }
        .confirmationDialog(
            String(localized: "Change levels to \(pendingLevels ?? levels) and rescan?"),
            isPresented: Binding(
                get: { pendingLevels != nil },
                set: { if !$0 { pendingLevels = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Rescan with \(pendingLevels ?? levels) Levels")) {
                if let value = pendingLevels {
                    applyLevels(value)
                }
                pendingLevels = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) { pendingLevels = nil }
        } message: {
            Text(String(localized: "The depth of folders scanned and shown needs a fresh scan to be accurate."))
        }
        .alert(
            String(localized: "Could not move to Trash"),
            isPresented: Binding(
                get: { viewModel.trashError != nil },
                set: { if !$0 { viewModel.trashError = nil } }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(viewModel.trashError ?? String(localized: "Finder could not move the item."))
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            TahoeToolbarItem(placement: .navigation) {
                HStack(spacing: 12) {
                    Image(systemName: "chart.pie.fill")
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                        .imageScale(.large)
                    (Text(String(localized: "Space Lens"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                     + Text(viewModel.rootNode.map { "  \(formatBytes($0.size))" } ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                     + Text(viewModel.rootNode.map { "  \($0.url.path == "/" ? String(localized: "Full Disk") : $0.url.path)" } ?? "")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText))
                        .lineLimit(1)
                }
            }

            ToolbarItem { Spacer() }

            TahoeToolbarItem(isGroup: true) {
                Menu {
                    ForEach(2...6, id: \.self) { level in
                        Button {
                            if level != levels {
                                pendingLevels = level
                            }
                        } label: {
                            if level == levels {
                                Label("\(level)", systemImage: "checkmark")
                            } else {
                                Text("\(level)")
                            }
                        }
                    }
                } label: {
                    Label(String(localized: "Levels: \(levels)"), systemImage: "stack")
                }
                .labelStyle(.titleAndIcon)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(width: 100)
                .help(String(localized: "How many folder levels deep Space Lens measures. Changing it asks to rescan."))

                queueIndicator

                Picker(String(localized: "Mode"), selection: Binding(
                    get: { displayMode },
                    set: { displayModeRaw = $0.rawValue }
                )) {
                    ForEach(SpaceLensDisplayMode.allCases, id: \.self) { mode in
                        Text(mode == .treemap ? String(localized: "Treemap") : String(localized: "Sunburst"))
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)

                Button {
                    pickFolder()
                } label: {
                    Label(String(localized: "Choose Folder"), systemImage: "folder.badge.plus")
                }
                .help(String(localized: "Pick a folder and scan its disk usage"))

                Button {
                    startFullDiskScan()
                } label: {
                    Label(String(localized: "Full Disk"), systemImage: "internaldrive")
                }
                .help(String(localized: "Scan the entire startup disk"))

                if viewModel.scanningPath != nil {
                    Button {
                        viewModel.cancelAllScans()
                    } label: {
                        Label(String(localized: "Stop"), systemImage: "stop.fill")
                    }
                    .help(String(localized: "Stop the running scan and keep partial results"))
                }

                if viewModel.hasAccessErrors, case .complete = viewModel.phase {
                    rescanWithPrivilegeButton
                }
            }
        }
    }

    // MARK: Scan queue

    // Queue status in the header: shows what is measuring, what waits, and
    // lets any pending folder leave the queue without stopping the scan.
    // Only pending rows surface it; a single plain scan has nothing waiting,
    // and the banner already tells that story.
    @ViewBuilder
    private var queueIndicator: some View {
        if !viewModel.scanQueue.items.isEmpty {
            Menu {
                if let current = viewModel.scanQueue.current {
                    Section(String(localized: "Measuring")) {
                        // NSMenu rows cannot host a live spinner; the ellipsis
                        // is the established quiet "working" marker
                        Label(current.displayName, systemImage: "ellipsis")
                    }
                }
                Section(String(localized: "Pending")) {
                    if viewModel.scanQueue.items.isEmpty {
                        Text(String(localized: "No folders waiting"))
                    }
                    ForEach(viewModel.scanQueue.items) { item in
                        // Menu rows are NSMenu items: the whole row is one
                        // button, so the minus icon carries the remove meaning
                        Button {
                            viewModel.scanQueue.remove(item)
                        } label: {
                            HStack {
                                Label(item.displayName, systemImage: "minus.circle")
                                Spacer()
                                Text(String(localized: "\(item.maxDepth) levels"))
                            }
                        }
                        .help(String(localized: "Remove from queue"))
                    }
                    if !viewModel.scanQueue.items.isEmpty {
                        Button(role: .destructive) {
                            viewModel.scanQueue.clearPending()
                        } label: {
                            Label(String(localized: "Remove all"), systemImage: "trash")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "list.number")
                        .imageScale(.medium)
                    Text("\(viewModel.scanQueue.items.count)")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(String(localized: "Scan queue"))
        }
    }

    private var rescanWithPrivilegeButton: some View {
        VStack(spacing: 2) {
            Button {
                startPrivilegedScan()
            } label: {
                Label(String(localized: "Rescan with admin authorization"), systemImage: "lock.open")
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
            .help(String(localized: "Asks for your administrator password once per session, then rescans with full read access."))
        }
    }

    // MARK: Scan progress

    // Scan banner row shown above a live chart; the chart itself lives in
    // chartArea and stays mounted through the whole scan
    @ViewBuilder
    private func scanBanner(path: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Scanning \(path)"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                if let level = viewModel.scanningLevel {
                    Text(String(localized: "Level \(level) of \(levels)"))
                        .font(.system(size: 11))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                } else if let size = viewModel.rootNode?.size {
                    Text(String(localized: "Found \(formatBytes(size)) so far"))
                        .font(.system(size: 11))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
            }
            Spacer()
            if !viewModel.scanQueue.items.isEmpty {
                Text(String(localized: "\(viewModel.scanQueue.items.count) queued"))
                    .font(.system(size: 11))
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }
            Button {
                viewModel.cancelAllScans()
            } label: {
                Text(String(localized: "Cancel"))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
        }
        .padding()
    }

    // MARK: Waiting for permission

    // Shown when the scan target needs Full Disk Access the app does not hold: the
    // walker would block on the OS consent dialog. Ask Again reopens the pane and
    // auto-restarts the scan on grant.
    @ViewBuilder
    private func waitingForPermissions(path: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Waiting for permission to scan \(path)"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                Text(String(localized: "Grant Full Disk Access to Pearcleaner to continue. Ask Again rechecks and resumes the scan."))
                    .font(.system(size: 11))
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }
            Spacer()
            Button {
                viewModel.retryAfterPermissions()
            } label: {
                Label(String(localized: "Ask Again"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
            .help(String(localized: "Open System Settings > Privacy & Security > Full Disk Access, then recheck"))
            Button {
                viewModel.cancelScan()
            } label: {
                Text(String(localized: "Cancel"))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
        }
        .padding()
        Divider()
        Spacer()
    }

    // Child scans (lazy drill-down, post-trash rescans) run with the main phase
    // already complete; without this banner the chart silently updates and the
    // user has no signal anything is still being measured
    private var childScanBanner: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(String(localized: "Scanning subfolders (\(viewModel.runningChildScanCount))"))
                .font(.system(size: 11))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Spacer()
            Button {
                viewModel.cancelAllScans()
            } label: {
                Text(String(localized: "Cancel"))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: Chart

    // One stable home for the chart across every phase change: banners and
    // breadcrumbs come and go above it, the chart itself never remounts, so a
    // completing scan cannot dismiss an open context menu
    private var chartArea: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let path = viewModel.scanningPath {
                scanBanner(path: path)
                Divider()
            } else {
                if viewModel.focusedNodeID != nil {
                    breadcrumb
                    Divider()
                }
                if viewModel.runningChildScanCount > 0 {
                    childScanBanner
                    Divider()
                }
                if case .cancelled = viewModel.phase {
                    cancelledBanner
                    Divider()
                }
            }
            if let node = viewModel.focusedNode {
                chartBody(for: node)
            } else {
                EmptyView()
            }
        }
    }

    private var cancelledBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.yellow)
            Text(String(localized: "Scan cancelled. Showing partial results."))
                .font(.system(size: 11))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Spacer()
            Button {
                if let target = viewModel.lastTarget {
                    viewModel.startScan(target: target, isFullDisk: viewModel.lastTargetWasFullDisk,
                                         withPrivilege: viewModel.lastTargetUsedPrivilege, maxDepth: levels)
                }
            } label: {
                Label(String(localized: "Rescan"), systemImage: "arrow.clockwise")
            }
            .help(String(localized: "Scan the last target again from scratch"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func goUpOneLevel() {
        guard let focused = viewModel.focusedNode,
              let parent = viewModel.rootNode?.parent(ofID: focused.id) else { return }
        viewModel.drillUp(to: parent)
    }

    private func chartBody(for node: SpaceLensNode) -> some View {
        Group {
            if displayMode == .treemap {
                SpaceLensTreemapView(focusedNode: node,
                                     maxDepth: levels,
                                     onDrill: { viewModel.drill(to: $0) },
                                     onTrash: { pendingTrashNode = $0 },
                                     onRefresh: { viewModel.rescanSubtree(node: $0) })
            } else {
                SpaceLensSunburstView(focusedNode: node,
                                      maxRings: levels,
                                      onDrill: { viewModel.drill(to: $0) },
                                      onTrash: { pendingTrashNode = $0 },
                                      onRefresh: { viewModel.rescanSubtree(node: $0) })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeColors.shared(for: colorScheme).primaryBG)
    }

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            if viewModel.focusedNode != nil {
                Button {
                    goUpOneLevel()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                .help(String(localized: "Go back (Backspace)"))
            }
            ForEach(Array(viewModel.breadcrumbPath().enumerated()), id: \.element.id) { index, node in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
                }
                Button {
                    viewModel.drillUp(to: node)
                } label: {
                    Text(node.name)
                        .font(.system(size: 11, weight: index == viewModel.breadcrumbPath().count - 1 ? .semibold : .regular))
                        .foregroundStyle(ThemeColors.shared(for: colorScheme).primaryText)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if let focused = viewModel.focusedNode {
                Text(focused.url.path)
                    .font(.system(size: 10, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.pie")
                .font(.system(size: 42))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            Text(String(localized: "Pick a folder to see what fills your disk."))
                .font(.system(size: 13))
                .foregroundStyle(ThemeColors.shared(for: colorScheme).secondaryText)
            HStack {
                Button {
                    pickFolder()
                } label: {
                    Label(String(localized: "Choose Folder"), systemImage: "folder.badge.plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
                Button {
                    startFullDiskScan()
                } label: {
                    Label(String(localized: "Full Disk"), systemImage: "internaldrive")
                }
                .buttonStyle(.plain)
                .foregroundStyle(ThemeColors.shared(for: colorScheme).accent)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: Actions

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a folder to measure")
        if panel.runModal() == .OK, let url = panel.url {
            lastPath = url.path
            viewModel.enqueueScan(target: url, isFullDisk: false, maxDepth: levels)
        }
    }

    private func startFullDiskScan() {
        viewModel.enqueueScan(target: URL(fileURLWithPath: "/"), isFullDisk: true, maxDepth: levels)
    }

    private func startPrivilegedScan() {
        guard let target = viewModel.lastTarget else { return }
        viewModel.startScan(target: target, isFullDisk: viewModel.lastTargetWasFullDisk,
                             withPrivilege: true, maxDepth: levels)
    }

    private func applyLevels(_ value: Int) {
        levels = value
        guard let target = viewModel.lastTarget else { return }
        viewModel.startScan(target: target, isFullDisk: viewModel.lastTargetWasFullDisk,
                             withPrivilege: viewModel.lastTargetUsedPrivilege, maxDepth: value)
    }
}
