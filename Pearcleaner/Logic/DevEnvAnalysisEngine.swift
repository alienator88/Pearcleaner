import Foundation
import SwiftUI

/// Measured state of one catalog path. Wildcard entries carry the concrete
/// matches with per-path sizes, so rows show each match's real size while
/// sorting uses the entry's aggregate.
struct DevPathAnalysis: Identifiable, Equatable, Sendable {
    let id: String
    let rawPath: String
    var resolvedPaths: [String] = []
    /// Size per resolved path, same order as `resolvedPaths`.
    var resolvedSizes: [Int64] = []
    /// True per resolved path when the folder holds nothing but .DS_Store,
    /// same order as `resolvedPaths`. Measured by the engine so rows never
    /// stat the disk on the main thread.
    var resolvedEmptyFlags: [Bool] = []
    /// Aggregate across resolved paths; the sort key for this row.
    var sizeBytes: Int64 = 0
    var modifiedDate: Date?
    var exists: Bool = false

    init(rawPath: String) {
        self.id = rawPath
        self.rawPath = rawPath
    }

    /// Size of one concrete match, indexed alongside `resolvedPaths`.
    func size(ofResolved path: String) -> Int64 {
        guard let index = resolvedPaths.firstIndex(of: path), index < resolvedSizes.count else { return 0 }
        return resolvedSizes[index]
    }

    /// Whether one concrete match is an empty folder. Unknown paths report
    /// false so the destructive action stays reachable, not silently locked.
    func isEmptyFolder(atResolved path: String) -> Bool {
        guard let index = resolvedPaths.firstIndex(of: path), index < resolvedEmptyFlags.count else { return false }
        return resolvedEmptyFlags[index]
    }
}

/// All measured paths of one development environment, plus the aggregate
/// the group-level sort uses.
struct DevEnvironmentAnalysis: Equatable, Sendable {
    let name: String
    var entries: [DevPathAnalysis] = []

    var totalSize: Int64 {
        entries.map(\.sizeBytes).reduce(0, +)
    }

    /// Newest modification across entries; nil when nothing exists yet.
    var newestModified: Date? {
        entries.compactMap(\.modifiedDate).max()
    }
}

/// Background analysis for the Development view. Each environment is scanned
/// as its own task so one slow disk walk (Xcode DerivedData, LLM models)
/// never blocks the other tools' results, and partial results stream to the
/// UI as each environment completes. The engine lives at MainWindow level,
/// so switching pages never throws the work away.
@MainActor
final class DevEnvAnalysisEngine: ObservableObject {

    /// Results by environment name, populated incrementally.
    @Published private(set) var results: [String: DevEnvironmentAnalysis] = [:]

    /// Environment names in catalog order, set when a run starts. Rows for
    /// not-yet-analyzed environments are absent from `results` until done.
    @Published private(set) var environmentNames: [String] = []

    @Published private(set) var completedCount: Int = 0
    @Published private(set) var isRunning = false
    @Published private(set) var lastCompleted: Date?

    private var runGeneration = UUID()
    private var runTask: Task<Void, Never>?

    var totalCount: Int { environmentNames.count }
    var hasCompletedOnce: Bool { lastCompleted != nil }

    /// Starts a full analysis. A no-op while a run is in flight, except that
    /// the request is remembered and the engine rescans once the active run
    /// finishes, so a delete issued mid-scan is never silently dropped.
    func analyzeIfNeeded() {
        if isRunning {
            rescanRequested = true
            return
        }
        startRun()
    }

    private var rescanRequested = false

    /// Cancels the active run; partial results already published stay put.
    /// Callers that want fresh data afterwards must call `analyzeIfNeeded()`
    /// themselves: a rescan queued mid-run is dropped by design, since the
    /// caller that cancelled wants the engine quiet, not restarted.
    func cancel() {
        runGeneration = UUID()
        runTask?.cancel()
        runTask = nil
        rescanRequested = false
        if isRunning {
            isRunning = false
        }
    }

    private func startRun() {
        runGeneration = UUID()
        let generation = runGeneration
        let environments = DevPathCatalog.allEnvironments

        GlobalConsoleManager.shared.appendOutput("Refreshing development paths...\n", source: CurrentPage.development.title)
        results = [:]
        environmentNames = environments.map(\.name)
        completedCount = 0
        isRunning = true

        runTask = Task { [weak self] in
            await self?.run(environments: environments, generation: generation)
        }
    }

    private func run(environments: [DevEnvironment], generation: UUID) async {
        let activity = ViewActivityManager.shared
        activity.begin(.development, label: String(localized: "Analyzing dev environments"))
        defer { activity.end(.development) }

        let total = environments.count
        let width = min(
            max(ProcessInfo.processInfo.activeProcessorCount, 2),
            max(environments.count, 1)
        )

        // Rolling window over a TaskGroup: each finished environment frees
        // a slot for the next one, so fast tools stream in early while the
        // heavy disk walks keep the pool busy.
        var iterator = environments.makeIterator()
        var completed = 0
        var inflight = 0

        typealias EnvResult = (String, DevEnvironmentAnalysis)?

        func addNext(into group: inout TaskGroup<EnvResult>) {
            guard let env = iterator.next() else { return }
            group.addTask {
                await Task.yield()
                return (env.name, await Self.analyze(environment: env))
            }
            inflight += 1
        }

        await withTaskGroup(of: EnvResult.self) { group in
            for _ in 0..<width { addNext(into: &group) }

            while inflight > 0 {
                guard let finished = await group.next() else { break }
                inflight -= 1
                completed += 1

                guard generation == self.runGeneration else {
                    group.cancelAll()
                    return
                }

                if let (name, analysis) = finished {
                    self.results[name] = analysis
                }
                self.completedCount = completed
                activity.update(.development, progress: Double(completed) / Double(total))

                addNext(into: &group)
            }
        }

        guard generation == self.runGeneration else { return }
        isRunning = false
        lastCompleted = Date()
        GlobalConsoleManager.shared.appendOutput("\u{2713} Refreshed development paths\n", source: CurrentPage.development.title)

        // A delete that landed mid-scan asked for a rescan; run it now with
        // the post-delete filesystem state instead of dropping it.
        if rescanRequested {
            rescanRequested = false
            startRun()
        }
    }

    /// Measures one environment off the main actor. A path that cannot be
    /// read (permissions, race with user deleting it) reports empty instead
    /// of failing the whole environment. Cancellation is checked between
    /// walks so `cancel()` takes effect in one path's time, not after the
    /// whole disk crawl; partial output is discarded by the generation guard.
    nonisolated private static func analyze(environment: DevEnvironment) async -> DevEnvironmentAnalysis {
        let fm = FileManager.default
        var analysis = DevEnvironmentAnalysis(name: environment.name)

        for entry in environment.entries {
            guard !Task.isCancelled else { break }
            var pathAnalysis = DevPathAnalysis(rawPath: entry.path)
            let expanded = NSString(string: entry.path).expandingTildeInPath

            if entry.path.contains("*") {
                pathAnalysis.resolvedPaths = Self.expandWildcard(expanded, fileManager: fm)
                pathAnalysis.exists = !pathAnalysis.resolvedPaths.isEmpty
            } else {
                var isDir: ObjCBool = false
                let exists = fm.fileExists(atPath: expanded, isDirectory: &isDir)
                pathAnalysis.exists = exists
                pathAnalysis.resolvedPaths = exists ? [expanded] : []
            }

            if pathAnalysis.exists {
                for resolved in pathAnalysis.resolvedPaths {
                    guard !Task.isCancelled else { break }
                    let size = totalSizeOnDisk(for: URL(fileURLWithPath: resolved))
                    pathAnalysis.resolvedSizes.append(size)
                    pathAnalysis.sizeBytes += size
                    let contents = (try? fm.contentsOfDirectory(atPath: resolved)) ?? []
                    pathAnalysis.resolvedEmptyFlags.append(
                        contents.filter { $0 != ".DS_Store" }.isEmpty
                    )
                    if let date = Self.modificationDate(of: resolved, fileManager: fm),
                       date > (pathAnalysis.modifiedDate ?? .distantPast) {
                        pathAnalysis.modifiedDate = date
                    }
                }
            }

            analysis.entries.append(pathAnalysis)
        }

        return analysis
    }

    nonisolated private static func modificationDate(of path: String, fileManager: FileManager) -> Date? {
        try? FileManager.default
            .attributesOfItem(atPath: path)[.modificationDate] as? Date
    }

    /// Wildcard expansion for catalog entries: a middle `*` segment matches
    /// every subfolder with the remainder appended, a trailing partial like
    /// `AndroidStudio*` matches by prefix. Same rules the row view used.
    nonisolated private static func expandWildcard(_ expanded: String, fileManager: FileManager) -> [String] {
        guard let contents = wildcardCandidates(expanded, fileManager: fileManager) else { return [] }
        if expanded.contains("/*/") {
            let components = expanded.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: true)
            guard components.count == 2 else { return [] }
            let remainder = String(components[1])
            return contents
                .filter { candidate in
                    let full = (candidate as NSString).appendingPathComponent(remainder)
                    return fileManager.fileExists(atPath: full)
                }
                .map { ($0 as NSString).appendingPathComponent(remainder) }
        } else {
            return contents
        }
    }

    /// Base folders to try: the folder before a middle wildcard, or prefix
    /// matches in the parent folder for a trailing wildcard.
    nonisolated private static func wildcardCandidates(_ expanded: String, fileManager: FileManager) -> [String]? {
        if expanded.contains("/*/") {
            let components = expanded.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: true)
            guard components.count == 2 else { return nil }
            let base = String(components[0])
            guard let contents = try? fileManager.contentsOfDirectory(atPath: base) else { return nil }
            return contents
                .filter { $0 != ".DS_Store" }
                .map { (base as NSString).appendingPathComponent($0) }
                .filter {
                    var isDir: ObjCBool = false
                    return fileManager.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue
                }
        } else {
            let base = NSString(string: expanded).deletingLastPathComponent
            let partial = NSString(string: expanded).lastPathComponent.replacingOccurrences(of: "*", with: "")
            guard let contents = try? fileManager.contentsOfDirectory(atPath: base) else { return nil }
            return contents
                .filter { $0.hasPrefix(partial) }
                .map { (base as NSString).appendingPathComponent($0) }
        }
    }
}