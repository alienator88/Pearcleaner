//
//  PruneableSearcher.swift
//  Pearcleaner
//

import Foundation
import AppKit
import AlinFoundation

// Two views need deletion-failure details without owning AppState: the
// searcher records what FileManagerUndo reported, the view renders it.
struct PruneableDeletionReport: Equatable {
    let requested: Int
    let moved: Int
    var failedPaths: [String] = []

    var hasFailures: Bool { moved < requested }
}

enum PruneableCategory: String, CaseIterable {
    case caches
    case logs
    case appLeftovers
    case developerJunk

    var displayName: String
    {
        switch self {
        case .caches: return String(localized: "Caches")
        case .logs: return String(localized: "Logs")
        case .appLeftovers: return String(localized: "App Leftovers")
        case .developerJunk: return String(localized: "Developer Junk")
        }
    }

    var icon: String
    {
        switch self {
        case .caches: return "tray.fill"
        case .logs: return "doc.text"
        case .appLeftovers: return "app.dashed"
        case .developerJunk: return "wrench.and.screwdriver"
        }
    }
}

struct PruneableItem: Identifiable, Hashable {
    let id: String
    let path: String
    let category: PruneableCategory
    let size: Int64
    let name: String

    init(path: String, category: PruneableCategory, size: Int64)
    {
        self.id = path
        self.path = path
        self.category = category
        self.size = size
        self.name = URL(fileURLWithPath: path).lastPathComponent
    }
}

class PruneableSearcher {
    private let appState: AppState?
    private let fileManager = FileManager.default
    private var shouldStop = false
    private var searchTask: Task<Void, Never>?

    var onItemFound: ((PruneableItem) -> Void)?
    var onDeletionReport: ((PruneableDeletionReport) -> Void)?
    private(set) var items: [PruneableItem] = []

    private let bundleIdRegex = try? NSRegularExpression(pattern: "^[a-zA-Z][a-zA-Z0-9]*\\.[a-zA-Z0-9.-]+$")

    // CMM5 KB ItemType 6/9 protected folders, never scanned or surfaced
    private static let neverScan = [
        "Preferences",
        "Mail",
        "Keychains",
        "Safari",
        "IdentityServices",
        "Messages",
        "Metadata",
        "Accounts",
        "Autosave Information",
        "Cookies",
        "Compose",
        "SyncServices",
        "wallpapers"
    ]

    // KB ScannerID 9 allowlist: only these Apple cache names under the user
    // temp tree (var/folders) are ever surfaced, matching CMM's own rules
    private static let tempCacheNames = [
        "com.apple.QuickLook.thumbnailcache",
        "com.apple.appstore",
        "com.apple.dock.iconcache",
        "com.apple.Safari/SafeBrowsing.db",
        "TemporaryItems"
    ]

    private static let developerJunkPaths = [
        "~/Library/Developer/Xcode/DerivedData",
        "~/Library/Developer/Xcode/Archives",
        "~/Library/Developer/Xcode/iOS DeviceSupport",
        "~/Library/Developer/Xcode/tvOS DeviceSupport",
        "~/Library/Developer/Xcode/watchOS DeviceSupport",
        "~/Library/Developer/Xcode/macOS DeviceSupport",
        "~/Library/Developer/Xcode/Products",
        "~/Library/Developer/Xcode/DocumentationCache",
        "~/Library/Developer/CoreSimulator/Devices",
        "~/Library/Developer/DeveloperDiskImages",
        "~/Library/Developer/Toolchains"
    ]

    init(appState: AppState? = nil)
    {
        self.appState = appState
    }

    /// Moves the given items to Trash via FileManagerUndo and reports the
    /// outcome (moved vs requested counts plus failed paths) instead of a
    /// bare Bool, so callers can surface partial failures.
    func clean(items: [PruneableItem], bundleName: String) -> PruneableDeletionReport
    {
        let urls = items.map { URL(fileURLWithPath: $0.path) }
        let result = FileManagerUndo.shared.deleteFilesWithResult(at: urls, bundleName: bundleName)
        let report = PruneableDeletionReport(
            requested: urls.count,
            moved: result.movedURLs.count,
            failedPaths: result.failedURLs.map { $0.path }
        )
        let reportHandler = onDeletionReport
        if !report.hasFailures { return report }
        updateOnMain {
            reportHandler?(report)
        }
        return report
    }

    func stop()
    {
        shouldStop = true
        searchTask?.cancel()
    }

    func pruneableSearch(completion: @escaping () -> Void = {})
    {
        shouldStop = false
        items.removeAll()

        searchTask = Task(priority: .high) {
            await self.runScan()
            completion()
        }
    }

    private func runScan() async
    {
        let installedBundleIds = await collectInstalledBundleIds()
        let runningBundleIds = collectRunningBundleIds()

        await scanCachesRoot()
        if Task.isCancelled || shouldStop { return }

        await scanLogsRoot()
        if Task.isCancelled || shouldStop { return }

        await scanApplicationSupport(installedBundleIds: installedBundleIds, runningBundleIds: runningBundleIds)
        if Task.isCancelled || shouldStop { return }

        await scanContainers(root: "\(home)/Library/Containers", installedBundleIds: installedBundleIds, runningBundleIds: runningBundleIds)
        if Task.isCancelled || shouldStop { return }

        await scanContainers(root: "\(home)/Library/Group Containers", installedBundleIds: installedBundleIds, runningBundleIds: runningBundleIds)
        if Task.isCancelled || shouldStop { return }

        scanTempCaches()

        await scanDeveloperJunk()

        await MainActor.run {
            self.appState?.showProgress = false
        }
    }

    private func collectInstalledBundleIds() async -> Set<String>
    {
        var bundleIds = Set<String>()
        let roots = [
            "/Applications",
            "/Applications/Utilities",
            "\(home)/Applications"
        ]

        for root in roots {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: root) else { continue }
            for entry in contents where entry.hasSuffix(".app") {
                let url = URL(fileURLWithPath: root).appendingPathComponent(entry, isDirectory: true)
                if let bundleId = Bundle(url: url)?.bundleIdentifier {
                    bundleIds.insert(bundleId)
                }
            }
        }

        return bundleIds
    }

    private func collectRunningBundleIds() -> Set<String>
    {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
    }

    private func scanCachesRoot() async
    {
        let root = "\(home)/Library/Caches"
        guard let contents = try? fileManager.contentsOfDirectory(atPath: root) else { return }

        for entry in contents {
            if Task.isCancelled || shouldStop { return }
            let path = root + "/" + entry
            guard !isProtected(path: path) else { continue }
            publish(PruneableItem(path: path, category: .caches, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
        }
    }

    private func scanLogsRoot() async
    {
        let root = "\(home)/Library/Logs"
        guard let contents = try? fileManager.contentsOfDirectory(atPath: root) else { return }

        for entry in contents {
            if Task.isCancelled || shouldStop { return }
            let path = root + "/" + entry
            guard !isProtected(path: path) else { continue }
            publish(PruneableItem(path: path, category: .logs, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
        }
    }

    private func scanApplicationSupport(installedBundleIds: Set<String>, runningBundleIds: Set<String>) async
    {
        let root = "\(home)/Library/Application Support"
        guard let contents = try? fileManager.contentsOfDirectory(atPath: root) else { return }

        for entry in contents {
            if Task.isCancelled || shouldStop { return }
            let path = root + "/" + entry
            guard !isProtected(path: path) else { continue }

            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }

            if isCacheLikeName(entry) {
                publish(PruneableItem(path: path, category: .caches, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
                continue
            }

            if isLogLikeName(entry) {
                publish(PruneableItem(path: path, category: .logs, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
                continue
            }

            if isBundleIdLike(entry), isOrphan(candidate: entry, installedBundleIds: installedBundleIds, runningBundleIds: runningBundleIds, path: path) {
                publish(PruneableItem(path: path, category: .appLeftovers, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
                continue
            }

            await scanCacheNamedSubfolders(root: path)
        }
    }

    // Electron-style apps bury their caches one level deep (App Support/Name/Cache)
    private func scanCacheNamedSubfolders(root: String) async
    {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: root) else { return }

        for entry in contents {
            if Task.isCancelled || shouldStop { return }
            let path = root + "/" + entry
            guard !isProtected(path: path) else { continue }

            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }

            if isCacheLikeName(entry) || isLogLikeName(entry) {
                let category: PruneableCategory = isCacheLikeName(entry) ? .caches : .logs
                publish(PruneableItem(path: path, category: category, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
            }
        }
    }

    private func scanContainers(root: String, installedBundleIds: Set<String>, runningBundleIds: Set<String>) async
    {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: root) else { return }

        for entry in contents {
            if Task.isCancelled || shouldStop { return }
            let path = root + "/" + entry
            guard !isProtected(path: path) else { continue }

            // Group container names carry a TEAMID. prefix before the bundle id
            let candidate = entry.hasPrefix(groupContainerTeamIdPrefix(entry))
                ? String(entry.dropFirst(groupContainerTeamIdPrefix(entry).count))
                : entry

            guard isBundleIdLike(candidate) else { continue }
            guard isOrphan(candidate: candidate, installedBundleIds: installedBundleIds, runningBundleIds: runningBundleIds, path: path) else { continue }

            publish(PruneableItem(path: path, category: .appLeftovers, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
        }
    }

    private func groupContainerTeamIdPrefix(_ entry: String) -> String
    {
        // Group Containers entries look like TEAMID.com.vendor.app; team ids are
        // 10-char alphanumeric strings
        let parts = entry.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 2, parts[0].count == 10, parts[0].allSatisfy({ $0.isLetter || $0.isNumber }) else { return "" }
        return String(parts[0]) + "."
    }

    // var/folders Apple temp caches: CMM's KB surfaces only an allowlist of
    // names here, never the whole temp tree
    private func scanTempCaches()
    {
        let tmpRoots = uniqueTempRoots()

        for root in tmpRoots {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: root) else { continue }

            for entry in contents {
                if Task.isCancelled || shouldStop { return }

                for allowed in Self.tempCacheNames {
                    if Task.isCancelled || shouldStop { return }
                    let candidate = root + "/" + entry + "/" + allowed
                    guard fileManager.fileExists(atPath: candidate), !isProtected(path: candidate) else { continue }
                    publish(PruneableItem(path: candidate, category: .caches, size: totalSizeOnDisk(for: URL(fileURLWithPath: candidate))))
                }
            }
        }
    }

    // Both the per-user var/folders subdir (from TMPDIR) and the shared
    // var/folders root; deduplicated and only when the parent looks like
    // a macOS temp tree
    private func uniqueTempRoots() -> [String]
    {
        var roots: [String] = []
        if let tmpdir = ProcessInfo.processInfo.environment["TMPDIR"],
           tmpdir.contains("/var/folders/") {
            roots.append((tmpdir as NSString).standardizingPath)
        }

        roots.append("/var/folders/zz")

        var seen = Set<String>()
        return roots.filter { seen.insert($0).inserted }
    }

    private func scanDeveloperJunk() async
    {
        var paths = Self.developerJunkPaths.map { expandTilde($0) }

        // VM disk locations come from the same KB-derived catalog the Development view uses
        for environment in DevPathCatalog.allEnvironments where ["VirtualBox", "VMware Fusion", "Parallels Desktop"].contains(environment.name) {
            for entry in environment.entries where entry.kind == .vmDisks {
                paths.append(expandTilde(entry.path))
            }
        }

        for path in paths {
            if Task.isCancelled || shouldStop { return }
            guard fileManager.fileExists(atPath: path), !isProtected(path: path) else { continue }
            publish(PruneableItem(path: path, category: .developerJunk, size: totalSizeOnDisk(for: URL(fileURLWithPath: path))))
        }
    }

    private func publish(_ item: PruneableItem)
    {
        guard item.size > 0 else { return }
        items.append(item)
        let found = onItemFound
        updateOnMain {
            found?(item)
        }
    }

    private func isProtected(path: String) -> Bool
    {
        guard path.hasPrefix("\(home)/Library/") else { return false }
        let relative = String(path.dropFirst("\(home)/Library/".count))
        let firstComponent = relative.split(separator: "/").first.map(String.init) ?? relative
        return Self.neverScan.contains { $0.compare(firstComponent, options: .caseInsensitive) == .orderedSame }
    }

    private func isBundleIdLike(_ name: String) -> Bool
    {
        guard let regex = bundleIdRegex else { return false }
        let range = NSRange(location: 0, length: name.utf16.count)
        return regex.firstMatch(in: name, options: [], range: range) != nil
    }

    // Leftover only when nothing installed owns the id and no running process claims it,
    // and the container has been idle for over a week (live sandboxed app updates touch it)
    private func isOrphan(candidate: String, installedBundleIds: Set<String>, runningBundleIds: Set<String>, path: String) -> Bool
    {
        let owned = installedBundleIds.contains {
            $0 == candidate || $0.hasPrefix(candidate + ".") || candidate.hasPrefix($0 + ".")
        }
        guard !owned else { return false }

        let claimed = runningBundleIds.contains {
            $0 == candidate || $0.hasPrefix(candidate + ".") || candidate.hasPrefix($0 + ".")
        }
        guard !claimed else { return false }

        guard let attributes = try? fileManager.attributesOfItem(atPath: path),
              let modification = attributes[.modificationDate] as? Date
        else { return false }

        return modification < Date().addingTimeInterval(-7 * 24 * 3600)
    }

    private func isCacheLikeName(_ name: String) -> Bool
    {
        let lowered = name.lowercased()
        return ["cache", "caches", ".cache", ".caches"].contains { lowered == $0 || lowered.hasSuffix($0) }
    }

    private func isLogLikeName(_ name: String) -> Bool
    {
        let lowered = name.lowercased()
        return ["log", "logs", ".log"].contains { lowered == $0 || lowered.hasSuffix($0) }
    }

    private func expandTilde(_ path: String) -> String
    {
        path.hasPrefix("~") ? home + String(path.dropFirst()) : path
    }
}