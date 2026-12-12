//
//  AppState.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 10/31/23.
//

import AlinFoundation
import FinderSync
import Foundation
import SwiftUI

let home = FileManager.default.homeDirectoryForCurrentUser.path

struct AutoSlimStats: Codable {
    var originalSize: Int64
    var currentSize: Int64
    var lastRunVersion: String
}

class AppState: ObservableObject {
    // MARK: - Singleton Instance
    static let shared = AppState()

    @Published var appInfo: AppInfo
    @Published var zombieFile: ZombieFile
    @Published var sortedApps: [AppInfo] = []
    @Published var selectedItems = Set<URL>()
    @Published var currentView = CurrentDetailsView.empty
    @Published var currentPage: CurrentPage  // Initialized from stored preference in init()
    @Published var showAlert: Bool = false
    @Published var showDeleteHistory: Bool = false
    @Published var sidebar: Bool = true
    @Published var showProgress: Bool = false
    @Published var isBrewCleanupInProgress: Bool = false
    @Published var progressStep: Int = 0
    @Published var leftoverProgress: (String, Double) = ("", 0.0)
    @Published var finderExtensionEnabled: Bool = false
    @Published var externalMode: Bool = false
    @Published var multiMode: Bool = false
    @Published var externalPaths: [URL] = []  // for handling multiple app from drops or deeplinks
    @Published var selectedEnvironment: PathEnv?  // for handling dev environments
    @Published var trashError: Bool = false
    @Published var trashErrorMessage: String?
    @Published var isGridMode: Bool = false

    // Volume information
    @Published var volumeInfos: [VolumeInfo] = []
    @Published var volumeAnimationShown: Bool = false

    // Per-app sensitivity level (session-only, not persisted)
    @Published var perAppSensitivity: [String: SearchSensitivityLevel] = [:]

    // MARK: - Page scan caches
    // MainWindow rebuilds every page view on each switch, so @State inside
    // those views dies with the view. Results live here instead, and each
    // page's refresh timestamp doubles as its scanned-once marker: nil =
    // never scanned, so the view scans on first appear only, and any later
    // appear shows the cache. Refresh buttons and the menu's ShouldRefresh
    // notifications remain the explicit ways to rescan.
    @Published var zombieLastRefresh: Date?
    @Published var packageItems: [PackageInfo] = []
    @Published var packageLastRefresh: Date?
    @Published var pluginItems: [PluginInfo] = []
    @Published var pluginLastRefresh: Date?
    @Published var serviceItems: [LaunchItem] = []
    @Published var serviceLastRefresh: Date?
    @Published var snapshotItems: [TMSnapshot] = []
    @Published var snapshotLastRefresh: Date?
    @Published var systemJunkItems: [PruneableItem] = []
    @Published var systemJunkLastRefresh: Date?
    @Published var devVMGroupsByTool: [String: [VMContainerGroup]] = [:]
    @Published var devVMScanDone: Date?

    func getBundleSize(for appInfo: AppInfo, updateState: @escaping (Int64) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // Step 1: Check if the size is available and not 0 in the sortedApps cache
            if let existingAppInfo = self.sortedApps.first(where: { $0.path == appInfo.path }) {
                if existingAppInfo.bundleSize > 0 {
                    // Cached size is available, update the state immediately
                    DispatchQueue.main.async {
                        updateState(existingAppInfo.bundleSize)
                    }
                    return
                }
            }

            // Step 2: If we reach here, we need to calculate the size
            let calculatedSize = totalSizeOnDisk(for: appInfo.path)
            DispatchQueue.main.async {
                // Update the state and the array
                updateState(calculatedSize)

                if let index = self.sortedApps.firstIndex(where: { $0.path == appInfo.path }) {
                    var updatedAppInfo = self.sortedApps[index]
                    updatedAppInfo.bundleSize = calculatedSize
                    updatedAppInfo.arch = isOSArm() ? .arm : .intel
                    self.sortedApps[index] = updatedAppInfo
                }
            }
        }
    }

    init() {
        // Initialize currentPage from stored startup view preference
        let storedStartupView = UserDefaults.standard.integer(forKey: "settings.interface.startupView")

        // Load hidden pages
        let hiddenPages = AppState.loadHiddenPages()

        // Validate: If startup page is hidden, default to .applications
        if hiddenPages.contains(storedStartupView) {
            self.currentPage = .applications
            UserDefaults.standard.set(CurrentPage.applications.rawValue, forKey: "settings.interface.startupView")
        } else {
            self.currentPage = CurrentPage(rawValue: storedStartupView) ?? .applications
        }

        self.appInfo = AppInfo(
            id: UUID(),
            path: URL(fileURLWithPath: ""),
            bundleIdentifier: "",
            appName: "",
            appVersion: "",
            appBuildNumber: nil,
            appIcon: nil,
            webApp: false,
            wrapped: false,
            system: false,
            arch: .empty,
            cask: nil,
            steam: false,
            hasSparkle: false,
            isAppStore: false,
            adamID: nil,
            autoUpdates: nil,
            bundleSize: 0,
            fileSize: [:],
            fileIcon: [:],
            creationDate: nil,
            contentChangeDate: nil,
            lastUsedDate: nil,
            dateAdded: nil,
            entitlements: nil,
            teamIdentifier: nil
        )

        self.zombieFile = ZombieFile(
            id: UUID(),
            fileSize: [:],
            fileIcon: [:],
            fileScore: [:]
        )

        updateExtensionStatus()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(updateExtensionStatus),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )

    }

    @objc func updateExtensionStatus() {
        let extensionStatus = FIFinderSyncController.isExtensionEnabled
        DispatchQueue.main.async {
            self.finderExtensionEnabled = extensionStatus
        }
    }

    // MARK: - Hidden Pages Management

    static func loadHiddenPages() -> Set<Int> {
        guard let data = UserDefaults.standard.data(forKey: "settings.interface.hiddenPages"),
              let decoded = try? JSONDecoder().decode(Set<Int>.self, from: data) else {
            return []
        }
        return decoded
    }

    static func saveHiddenPages(_ pages: Set<Int>) {
        if let encoded = try? JSONEncoder().encode(pages) {
            UserDefaults.standard.set(encoded, forKey: "settings.interface.hiddenPages")
        }
    }

    // Add this method to restore zombie file associations
    func restoreZombieAssociations() {
        let zombieStorage = ZombieFileStorage.shared

        // Clean up invalid associations first
        let validAppPaths = sortedApps.map { $0.path }
        zombieStorage.cleanupInvalidAssociations(validAppPaths: validAppPaths)

        // For each app that has associations, add the zombie file URLs to their fileSize dictionary
        // The actual sizes will be calculated later during the scan
        for appInfo in sortedApps {
            let associatedFiles = zombieStorage.getAssociatedFiles(for: appInfo.path)

            // Add zombie files to this app's file tracking
            // We'll add them with size 0 - the real sizes will be calculated during scan
            for zombieFile in associatedFiles {
                // Only add if the file still exists
                if FileManager.default.fileExists(atPath: zombieFile.path) {
                    // Add to the current appInfo if it matches, or find and update the correct one
                    if let appIndex = sortedApps.firstIndex(where: { $0.path == appInfo.path }) {
                        sortedApps[appIndex].fileSize[zombieFile] = 0  // Placeholder size
                        // Icon will be fetched during normal scan process
                    }
                }
            }
        }
    }

    func loadVolumeInfo() {
        DispatchQueue.global(qos: .userInitiated).async {
            var volumes: [VolumeInfo] = []

            // First, add root volume (/)
            if let rootVolume = self.getVolumeInfo(for: URL(fileURLWithPath: "/")) {
                volumes.append(rootVolume)

                #if DEBUG
                    // Duplicate for testing
                    let duplicateRoot = VolumeInfo(
                        name: "\(rootVolume.name) Debug",
                        path: rootVolume.path,
                        icon: rootVolume.icon,
                        totalSpace: rootVolume.totalSpace,
                        usedSpace: rootVolume.usedSpace,
                        realAvailableSpace: rootVolume.realAvailableSpace,
                        purgeableSpace: rootVolume.purgeableSpace,
                        isExternal: false
                    )
                    volumes.append(duplicateRoot)
                #endif
            }

            // Then enumerate all mounted volumes in /Volumes
            let volumesPath = "/Volumes"
            if let volumeContents = try? FileManager.default.contentsOfDirectory(
                atPath: volumesPath)
            {
                for volumeName in volumeContents {
                    // Skip dot folders (hidden folders like .timemachine)
                    if volumeName.hasPrefix(".") {
                        continue
                    }

                    let volumePath = "\(volumesPath)/\(volumeName)"
                    let volumeURL = URL(fileURLWithPath: volumePath)

                    // Resolve symlinks
                    let resolvedURL = volumeURL.resolvingSymlinksInPath()

                    // Skip if it's the same as root (to avoid duplicates)
                    if resolvedURL.path == "/" {
                        continue
                    }

                    // Skip Time Machine volumes
                    if !self.isTimeMachineVolume(url: resolvedURL) {
                        if let volumeInfo = self.getVolumeInfo(
                            for: resolvedURL, displayName: volumeName)
                        {
                            volumes.append(volumeInfo)
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                // Preserve hasAnimated state from existing volumes
                for i in 0..<volumes.count {
                    if let existingVolume = self.volumeInfos.first(where: {
                        $0.path == volumes[i].path
                    }) {
                        volumes[i].hasAnimated = existingVolume.hasAnimated
                    }
                }
                self.volumeInfos = volumes
            }
        }
    }

    private func getVolumeInfo(for url: URL, displayName: String? = nil) -> VolumeInfo? {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
        ]

        guard let resource = try? url.resourceValues(forKeys: Set(keys)),
            let total = resource.volumeTotalCapacity,
            let availableWithPurgeable = resource.volumeAvailableCapacity,
            let realAvailable = resource.volumeAvailableCapacityForImportantUsage
        else {
            return nil
        }

        // Use regular available capacity if important usage capacity is 0 (common for DMGs)
        let effectiveAvailable = realAvailable > 0 ? Int(realAvailable) : availableWithPurgeable
        let finderTotalAvailable = Int64(effectiveAvailable)
        let realAvailableSpace = Int64(availableWithPurgeable)
        let purgeableSpace = max(0, finderTotalAvailable - realAvailableSpace)
        let realUsedSpace = Int64(total) - finderTotalAvailable
        let name = displayName ?? resource.volumeName ?? url.lastPathComponent
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 32, height: 32)

        // Debug prints
        //        print("=== Volume: \(name) ===")
        //        print("Total: \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))")
        //        print("Available (with purgeable): \(ByteCountFormatter.string(fromByteCount: Int64(availableWithPurgeable), countStyle: .file))")
        //        print("Available (important usage): \(ByteCountFormatter.string(fromByteCount: Int64(realAvailable), countStyle: .file))")
        //        print("Calculated used: \(ByteCountFormatter.string(fromByteCount: realUsedSpace, countStyle: .file))")
        //        print("Calculated purgeable: \(ByteCountFormatter.string(fromByteCount: purgeableSpace, countStyle: .file))")
        //        print("========================")

        // Check if volume is external (removable or ejectable)
        let isRemovable = resource.volumeIsRemovable ?? false
        let isEjectable = resource.volumeIsEjectable ?? false
        let isExternal = isRemovable || isEjectable

        return VolumeInfo(
            name: name,
            path: url.path,
            icon: Image(nsImage: icon),
            totalSpace: Int64(total),
            usedSpace: realUsedSpace,
            realAvailableSpace: realAvailableSpace,
            purgeableSpace: purgeableSpace,
            isExternal: isExternal
        )
    }

    private func isTimeMachineVolume(url: URL) -> Bool {
        let backupsPath = url.appendingPathComponent("Backups.backupdb")
        let tmDirectoryPath = url.appendingPathComponent(".com.apple.timemachine")

        // Check for common Time Machine indicators
        let hasBackupsDB = FileManager.default.fileExists(atPath: backupsPath.path)
        let hasTMDirectory = FileManager.default.fileExists(atPath: tmDirectoryPath.path)

        // Check if volume name contains "TimeMachine"
        let volumeName = url.lastPathComponent.lowercased()
        let isNamedTimeMachine =
            volumeName.contains("timemachine") || volumeName.contains("time machine")
            || volumeName.contains("time_machine")

        return hasBackupsDB || hasTMDirectory || isNamedTimeMachine
    }

}

struct VolumeInfo: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let path: String
    let icon: Image
    let totalSpace: Int64
    let usedSpace: Int64
    let realAvailableSpace: Int64
    let purgeableSpace: Int64
    let isExternal: Bool
    var hasAnimated: Bool = false

    static func == (lhs: VolumeInfo, rhs: VolumeInfo) -> Bool {
        return lhs.id == rhs.id && lhs.name == rhs.name && lhs.path == rhs.path
            && lhs.totalSpace == rhs.totalSpace && lhs.usedSpace == rhs.usedSpace
            && lhs.realAvailableSpace == rhs.realAvailableSpace
            && lhs.purgeableSpace == rhs.purgeableSpace && lhs.isExternal == rhs.isExternal
            && lhs.hasAnimated == rhs.hasAnimated
    }
}

struct AppInfo: Identifiable, Equatable, Hashable {
    let id: UUID
    let path: URL
    let bundleIdentifier: String
    let appName: String
    let appVersion: String
    let appBuildNumber: String?
    let appIcon: NSImage?
    let webApp: Bool
    let wrapped: Bool
    let system: Bool
    var arch: Arch
    let cask: String?
    let steam: Bool  // New property to mark Steam games
    let hasSparkle: Bool  // Has Sparkle framework or Sparkle keys in Info.plist (detected at load time)
    let isAppStore: Bool  // Has App Store receipt or iTunes metadata (detected at load time)
    let adamID: UInt64?  // App Store adamID from mdls metadata (nil if not App Store or not indexed)
    let autoUpdates: Bool?  // Homebrew cask auto_updates flag from cask JSON (nil if not Homebrew or unknown)
    var bundleSize: Int64  // Only used in the app list view
    var lipoSavings: Int64?  // Cached lipo savings (nil=not calculated, 0=no savings, >0=savings available)
    var fileSize: [URL: Int64]  // Logical file sizes (matches Finder)
    var fileIcon: [URL: NSImage?]
    let creationDate: Date?
    let contentChangeDate: Date?
    let lastUsedDate: Date?
    let dateAdded: Date?
    let entitlements: [String]?
    let teamIdentifier: String?

    var totalSize: Int64 {
        return fileSize.values.reduce(0, +)
    }

    var brew: Bool {
        return cask != nil
    }

    var executableURL: URL? {
        let infoPlistURL = path.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: infoPlistURL) as? [String: Any],
            let execName = info["CFBundleExecutable"] as? String
        else {
            return nil
        }
        return path.appendingPathComponent("Contents/MacOS").appendingPathComponent(execName)
    }

    var averageColor: Color? {
        Color(appIcon?.averageColor ?? .clear)
    }

    var isEmpty: Bool {
        return path == URL(fileURLWithPath: "./") && bundleIdentifier.isEmpty && appName.isEmpty
    }

    static let empty = AppInfo(
        id: UUID(), path: URL(fileURLWithPath: ""), bundleIdentifier: "", appName: "",
        appVersion: "", appBuildNumber: nil, appIcon: nil, webApp: false, wrapped: false, system: false, arch: .empty,
        cask: nil, steam: false, hasSparkle: false, isAppStore: false, adamID: nil, autoUpdates: nil, bundleSize: 0, lipoSavings: 0, fileSize: [:], fileIcon: [:],
        creationDate: nil, contentChangeDate: nil, lastUsedDate: nil, dateAdded: nil, entitlements: nil, teamIdentifier: nil)

}

// MARK: - AppInfoMini (Phase 1 Fast Loading)

/// Lightweight version of AppInfo for fast initial app list display
/// Contains only essential properties needed for list rendering and sorting
/// Converts to full AppInfo with placeholder values for deferred properties
struct AppInfoMini {
    let id: UUID
    let path: URL
    let bundleIdentifier: String
    let appName: String
    let appVersion: String
    let appIcon: NSImage?
    let system: Bool
    let bundleSize: Int64           // Always calculated (mdls or totalSizeOnDisk)
    let creationDate: Date?
    let contentChangeDate: Date?
    let lastUsedDate: Date?
    let dateAdded: Date?

    /// Convert AppInfoMini to full AppInfo with placeholder values for expensive properties
    /// Phase 2 will populate these expensive properties in background
    func toAppInfo() -> AppInfo {
        return AppInfo(
            id: self.id,
            path: self.path,
            bundleIdentifier: self.bundleIdentifier,
            appName: self.appName,
            appVersion: self.appVersion,
            appBuildNumber: nil,                // Phase 2
            appIcon: self.appIcon,
            webApp: false,                      // Phase 2
            wrapped: false,                     // Phase 2
            system: self.system,
            arch: .empty,                       // Phase 2 (expensive)
            cask: nil,                          // Phase 2 (expensive)
            steam: false,                       // Phase 2
            hasSparkle: false,                  // Phase 2 (expensive)
            isAppStore: false,                  // Phase 2 (expensive)
            adamID: nil,                        // Phase 2
            autoUpdates: nil,                   // Phase 2
            bundleSize: self.bundleSize,        // ✅ Already calculated
            lipoSavings: nil,                   // Phase 2
            fileSize: [:],                      // Populated when user selects app
            fileIcon: [:],                      // Populated when user selects app
            creationDate: self.creationDate,
            contentChangeDate: self.contentChangeDate,
            lastUsedDate: self.lastUsedDate,
            dateAdded: self.dateAdded,
            entitlements: nil,                  // Phase 2 (expensive)
            teamIdentifier: nil                 // Phase 2 (expensive)
        )
    }
}

extension AppInfo {
    /// Convert full AppInfo to lightweight AppInfoMini (for fallback case when no mdls metadata)
    func toMini() -> AppInfoMini {
        return AppInfoMini(
            id: self.id,
            path: self.path,
            bundleIdentifier: self.bundleIdentifier,
            appName: self.appName,
            appVersion: self.appVersion,
            appIcon: self.appIcon,
            system: self.system,
            bundleSize: self.bundleSize,
            creationDate: self.creationDate,
            contentChangeDate: self.contentChangeDate,
            lastUsedDate: self.lastUsedDate,
            dateAdded: self.dateAdded
        )
    }

    /// Generate debug string that excludes NSImage properties for cleaner output
    func getDebugString() -> String {
        // Format file paths with sizes
        let filePathsFormatted = fileSize
            .sorted { $0.key.path < $1.key.path }
            .map { "  • \($0.key.path) (\(formatBytes($0.value)))" }
            .joined(separator: "\n")

        return """
        ====================================
        AppInfo Debug Output
        ====================================
        ID: \(id)
        App Name: \(appName)
        Bundle ID: \(bundleIdentifier)
        Path: \(path.path)
        Version: \(appVersion)
        Build Number: \(appBuildNumber ?? "nil")
        ====================================
        Architecture: \(arch)
        Web App: \(webApp)
        Wrapped: \(wrapped)
        System App: \(system)
        Steam Game: \(steam)
        Cask: \(cask ?? "nil")
          Auto Updates: \(autoUpdates ?? false)
        ====================================
        Bundle Size: \(formatBytes(bundleSize))
        Total Size: \(formatBytes(totalSize))
        Lipo Savings: \(lipoSavings.map { formatBytes($0) } ?? "nil")
        ====================================
        Creation Date: \(creationDate?.description ?? "nil")
        Content Change: \(contentChangeDate?.description ?? "nil")
        Last Used: \(lastUsedDate?.description ?? "nil")
        Date Added: \(dateAdded?.description ?? "nil")
        ====================================
        Entitlements/Binaries:
        \(entitlements?.joined(separator: "\n") ?? "nil")
        ====================================
        Team ID: \(teamIdentifier ?? "nil")
        ====================================
        Update Sources:
          App Store: \(isAppStore)
          Homebrew: \(brew)
          Sparkle: \(hasSparkle)
        ====================================
        Files (\(fileSize.count)):
        \(filePathsFormatted.isEmpty ? "  (none)" : filePathsFormatted)
        ====================================
        """
    }
}

// MARK: - Fuzzy Search
extension AppInfo: FuzzySearchable {
    var searchableString: String {
        return appName
    }
}

struct ZombieFile: Identifiable, Equatable, Hashable {
    let id: UUID
    var fileSize: [URL: Int64]  // Logical file sizes (matches Finder)
    var fileIcon: [URL: NSImage?]
    var fileScore: [URL: Int]  // 0-100 orphan confidence from UsageScoreEngine
    var totalSize: Int64 {
        return fileSize.values.reduce(0, +)
    }

    static let empty = ZombieFile(id: UUID(), fileSize: [:], fileIcon: [:], fileScore: [:])

}

struct AssociatedZombieFile: Codable {
    let appPath: URL  // Unique identifier for the app
    let filePath: URL  // The zombie file to be processed
}

class ZombieFileStorage {
    static let shared = ZombieFileStorage()
    var associatedFiles: [URL: [URL]] = [:]  // Key: App Path, Value: Zombie File URLs

    // UserDefaults key for persistence
    private let associationsKey = "settings.general.zombie.associations"

    private init() {
        loadAssociations()
    }

    // Load associations from UserDefaults
    private func loadAssociations() {
        if let data = UserDefaults.standard.data(forKey: associationsKey),
            let storedAssociations = try? JSONDecoder().decode([String: [String]].self, from: data)
        {

            associatedFiles = storedAssociations.reduce(into: [URL: [URL]]()) { result, pair in
                let appURL = URL(fileURLWithPath: pair.key)
                let zombieURLs = pair.value.map { URL(fileURLWithPath: $0) }
                result[appURL] = zombieURLs
            }
        }
    }

    // Save associations to UserDefaults
    private func saveAssociations() {
        let storableAssociations = associatedFiles.reduce(into: [String: [String]]()) {
            result, pair in
            result[pair.key.path] = pair.value.map { $0.path }
        }

        if let encoded = try? JSONEncoder().encode(storableAssociations) {
            UserDefaults.standard.set(encoded, forKey: associationsKey)
        }
    }

    func addAssociation(appPath: URL, zombieFilePath: URL) {
        if associatedFiles[appPath] == nil {
            associatedFiles[appPath] = []
        }
        if !associatedFiles[appPath]!.contains(zombieFilePath) {
            associatedFiles[appPath]?.append(zombieFilePath)
            saveAssociations()
        }
    }

    func getAssociatedFiles(for appPath: URL) -> [URL] {
        return associatedFiles[appPath] ?? []
    }

    func isPathAssociated(_ path: URL) -> Bool {
        return associatedFiles.values.contains { $0.contains(path) }
    }

    func clearAssociations(for appPath: URL) {
        associatedFiles[appPath] = nil
        saveAssociations()
    }

    func removeAssociation(appPath: URL, zombieFilePath: URL) {
        guard var associatedFilesList = associatedFiles[appPath] else { return }
        associatedFilesList.removeAll { $0 == zombieFilePath }

        if associatedFilesList.isEmpty {
            associatedFiles.removeValue(forKey: appPath)  // Remove key if no files are left
        } else {
            associatedFiles[appPath] = associatedFilesList
        }
        saveAssociations()
    }

    // Clean up associations for apps that no longer exist
    func cleanupInvalidAssociations(validAppPaths: [URL]) {
        let currentAppPaths = Set(associatedFiles.keys)
        let validAppPathsSet = Set(validAppPaths)
        let invalidPaths = currentAppPaths.subtracting(validAppPathsSet)

        for invalidPath in invalidPaths {
            associatedFiles.removeValue(forKey: invalidPath)
        }

        if !invalidPaths.isEmpty {
            saveAssociations()
        }
    }
}

enum Arch {
    case arm
    case intel
    case universal
    case empty

    var type: String {
        switch self {
        case .arm:
            return "arm"
        case .intel:
            return "intel"
        case .universal:
            return String(localized: "universal")
        case .empty:
            return ""
        }
    }
}

enum CurrentPage: Int, CaseIterable, Identifiable {
    case applications
    case development
    case fileSearch
    case homebrew
    case lipo
    case orphans
    case packages
    case plugins
    case services
    case snapshots
    case updater
    case spaceLens
    case gitCleanup
    case systemJunk

    var id: Int { rawValue }

    /// Pages that are hidden in release builds (only visible in DEBUG mode)
    static var debugOnlyPages: [CurrentPage] {
        return []
    }

    /// Returns all pages filtered based on build configuration and user visibility settings
    static var availablePages: [CurrentPage] {
        let hiddenPages = AppState.loadHiddenPages()

        #if DEBUG
        return CurrentPage.allCases.filter { !hiddenPages.contains($0.rawValue) }
        #else
        return CurrentPage.allCases
            .filter { !debugOnlyPages.contains($0) }
            .filter { !hiddenPages.contains($0.rawValue) }
        #endif
    }

    var details: (title: String, icon: String) {
        switch self {
        case .applications:
            return (String(localized: "Apps"), "macwindow")
        case .development:
            return (String(localized: "Developer"), "hammer.circle")
        case .fileSearch:
            return (String(localized: "File Search"), "magnifyingglass")
        case .homebrew:
            return (String(localized: "Homebrew"), "mug")
        case .lipo:
            return (String(localized: "Lipo"), "scissors")
        case .orphans:
            return (String(localized: "Orphans"), "doc.text.magnifyingglass")
        case .packages:
            return (String(localized: "Packages"), "shippingbox")
        case .plugins:
            return (String(localized: "Plugins"), "puzzlepiece")
        case .services:
            return (String(localized: "Services"), "gearshape.2")
        case .snapshots:
            return (String(localized: "Snapshots"), "clock.arrow.circlepath")
        case .spaceLens:
            return (String(localized: "Space Lens"), "chart.pie.fill")
        case .updater:
            return (String(localized: "Updater"), "arrow.down.circle")
        case .gitCleanup:
            return (String(localized: "Git Cleanup"), "arrow.triangle.branch")
        case .systemJunk:
            return (String(localized: "System Junk"), "trash.circle")
        }
    }

    var title: String { details.title }
    var icon: String { details.icon }
}

//MARK: Sorting for sidebar apps list
enum SortOption: Int, CaseIterable, Identifiable {
    case alphabetical
    case size
    case creationDate
    case dateAdded
    case contentChangeDate
    case lastUsedDate

    var id: Int { rawValue }

    /// Direction the sidebar list showed BEFORE the direction toggle existed,
    /// so opening the app looks identical for every sort key until the user
    /// flips the toggle: name was A-to-Z, size was largest-first, dates were
    /// newest-first.
    var defaultDirection: SortDirection {
        switch self {
        case .alphabetical: .ascending
        case .size, .creationDate, .dateAdded, .contentChangeDate, .lastUsedDate: .descending
        }
    }

    var title: String {
        let titles: [String] = [
            String(localized: "App Name"),
            String(localized: "App Size"),
            String(localized: "Date Created"),
            String(localized: "Date Added"),
            String(localized: "Modified Date"),
            String(localized: "Last Used Date"),
        ]
        return titles[rawValue]
    }
}

//MARK: Sorting for file list view
enum SortOptionList: String, CaseIterable {
    case name = "name"
    case path = "path"
    case size = "size"
    case score = "score"
    case age = "age"

    /// Direction each key showed before the toggle existed: name/path were
    /// A-to-Z, size/score were biggest-first, age was oldest-first. Both the
    /// Files and Zombie views read this so switching keys snaps back to the
    /// order users already know.
    var defaultDirection: SortDirection {
        switch self {
        case .name, .path, .age: .ascending
        case .size, .score: .descending
        }
    }

    var title: String {
        switch self {
        case .name: return String(localized: "Name")
        case .path: return String(localized: "Path")
        case .size: return String(localized: "Size")
        case .score: return String(localized: "Score")
        case .age: return String(localized: "Age")
        }
    }

    var systemImage: String {
        switch self {
        case .name: return "textformat"
        case .path: return "folder"
        case .size: return "number"
        case .score: return "chart.bar"
        case .age: return "clock"
        }
    }
}

enum CurrentTabView: Int, CaseIterable {
    case general
    case interface
    case folders
    case update
    case helper
    case about

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .interface: return String(localized: "Interface")
        case .folders: return String(localized: "Folders")
        case .update: return String(localized: "Update")
        case .helper: return String(localized: "Privilege")
        case .about: return String(localized: "About")
        }
    }
}

enum CurrentDetailsView: Int {
    case empty
    case files
//    case zombie
}

extension AppState {
    // Call this when switching to view an app to ensure associated files are loaded
    func loadAssociatedFilesForCurrentApp() {
        guard !appInfo.isEmpty else { return }

        let associatedFiles = ZombieFileStorage.shared.getAssociatedFiles(for: appInfo.path)

        for zombieFile in associatedFiles {
            if FileManager.default.fileExists(atPath: zombieFile.path) {
                // Add to current app's tracking if not already present
                if appInfo.fileSize[zombieFile] == nil {
                    appInfo.fileSize[zombieFile] = 0  // Will be calculated during scan
                }
            }
        }
    }
}
