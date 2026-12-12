//
//  GitCleanupEngine.swift
//  Pearcleaner
//

import Foundation
// ObservableObject and @Published come from Combine; the app target also sees
// them through SwiftUI, this file stays importable by the SPM coverage target
import Combine

@MainActor
final class GitCleanupEngine: ObservableObject {
    @Published private(set) var repos: [GitRepoInfo] = []
    @Published private(set) var worktrees: [String: [WorktreeEntry]] = [:]
    @Published private(set) var branches: [String: [BranchEntry]] = [:]
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var scanProgress: String? = nil
    @Published private(set) var lastScanFolder: URL? = nil
    @Published private(set) var rowErrors: [String: String] = [:]
    @Published private(set) var lastScanError: String? = nil
    @Published private(set) var isOperating: Bool = false
    @Published private(set) var operationProgress: String? = nil

    private let service: GitCleanupServicing
    private var scanTask: Task<Void, Never>?

    init(service: GitCleanupServicing = GitCleanupService()) {
        self.service = service
    }

    /// Cancels any scan already in flight. A second scan would otherwise
    /// interleave with the first and both would publish into the same
    /// published state; the loser's completion would then blank the fresh
    /// results (repos = [] runs before the first await).
    func startScan(folder: URL, depth: Int) {
        scanTask?.cancel()
        scanTask = Task { await scan(folder: folder, depth: depth) }
    }

    func scan(folder: URL, depth: Int) async {
        isScanning = true
        // defer so cancellation or an unexpected throw cannot strand the
        // view in a permanent loading state; a cancelled scan skips the
        // reset because its replacement owns the flag now
        defer {
            if !Task.isCancelled { isScanning = false }
        }
        repos = []
        worktrees = [:]
        branches = [:]
        rowErrors = [:]
        scanProgress = String(localized: "Scanning \(String(folder.lastPathComponent))…")
        do {
            let found = try await service.scanBaseFolder(folder, depth: depth)
            // a newer scan took over while this one walked the folder tree
            guard !Task.isCancelled else { return }
            repos = found
            lastScanFolder = folder
            var wt: [String: [WorktreeEntry]] = [:]
            var br: [String: [BranchEntry]] = [:]
            var pendingPublishes = 0
            for (index, repo) in found.enumerated() {
                guard !Task.isCancelled else { return }
                scanProgress = String(localized: "Scanning \(String(folder.lastPathComponent))… found \(String(found.count)) repositories, loading \(String(repo.name)) (\(String(index + 1)) of \(String(found.count)))")
                if let entries = try? await service.loadWorktrees(repo: repo) {
                    wt[repo.id] = entries
                    pendingPublishes += 1
                }
                if let entries = try? await service.loadBranches(repo: repo) {
                    br[repo.id] = entries
                    pendingPublishes += 1
                }
                // Publishing per repo makes the list re-layout 62 times during
                // a scan; batching keeps rows appearing progressively at a
                // fraction of the layout cost
                if pendingPublishes >= 8 || index == found.count - 1 {
                    // a superseded scan must not clobber the replacement's
                    // freshly reset state with its own walk results
                    guard !Task.isCancelled else { return }
                    worktrees = wt
                    branches = br
                    pendingPublishes = 0
                }
            }
            scanProgress = nil
        } catch {
            // a superseded scan must not surface its own error or blank the
            // replacement's progress; the replacement owns the UI now
            guard !Task.isCancelled else { return }
            scanProgress = nil
            lastScanError = error.localizedDescription
        }
    }

    func clearError() {
        lastScanError = nil
    }

    func worktrees(for repo: GitRepoInfo) -> [WorktreeEntry] {
        worktrees[repo.id] ?? []
    }

    func branches(for repo: GitRepoInfo) -> [BranchEntry] {
        branches[repo.id] ?? []
    }

    func totalWorktreeSize(for repo: GitRepoInfo) -> Int64 {
        worktrees(for: repo).filter { !$0.isStale }.reduce(0) { $0 + $1.sizeBytes }
    }

    func selectedWorktrees(_ selected: Set<String>) -> [WorktreeEntry] {
        repos.flatMap { repo in worktrees(for: repo).filter { selected.contains($0.id) } }
    }

    func selectedBranches(_ selected: Set<String>) -> [BranchEntry] {
        repos.flatMap { repo in branches(for: repo).filter { selected.contains($0.id) } }
    }

    // MARK: - Mutations

    func removeWorktrees(_ entries: [WorktreeEntry], force: Bool, deleteAssociatedBranches: Bool = false) async {
        guard !isOperating else { return }
        isOperating = true
        defer {
            isOperating = false
            operationProgress = nil
        }
        var affected: Set<String> = []
        var done = 0
        operationProgress = String(localized: "Removing worktree 0 of \(String(entries.count))…")
        // Repositories have separate lock files so repo groups run in
        // parallel; inside one repo git's worktree list and index locks, plus
        // deleteBranch's check-then-delete pair, require sequential processing
        let groups = Dictionary(grouping: entries, by: { $0.repoID })
        await withTaskGroup(of: [(String, String?, String?)].self) { group in
            for (_, groupEntries) in groups {
                group.addTask { [service] in
                    var results: [(String, String?, String?)] = []
                    for entry in groupEntries {
                        do {
                            try await service.removeWorktree(entry, force: force)
                            results.append((entry.id, nil, entry.repoID))
                            if deleteAssociatedBranches, let branch = entry.branch,
                               let branchEntry = await self.branchEntry(named: branch, repoID: entry.repoID) {
                                do {
                                    try await service.deleteBranch(branchEntry, allowUnmerged: false)
                                } catch {
                                    results.append((branchEntry.id, error.localizedDescription, nil))
                                }
                            }
                        } catch {
                            results.append((entry.id, error.localizedDescription, nil))
                        }
                    }
                    return results
                }
            }
            for await results in group {
                for (rowKey, message, repoID) in results {
                    rowErrors[rowKey] = message
                    if let repoID {
                        affected.insert(repoID)
                    }
                }
                done += results.count
                operationProgress = String(localized: "Removing worktree \(String(done)) of \(String(entries.count))…")
            }
        }
        await reload(repos: affected)
    }

    func switchMainCheckout(_ entry: WorktreeEntry) async {
        guard !isOperating else { return }
        isOperating = true
        defer {
            isOperating = false
            operationProgress = nil
        }
        operationProgress = String(localized: "Returning checkout to default branch…")
        do {
            try await service.switchMainCheckout(entry)
            rowErrors[entry.id] = nil
        } catch {
            rowErrors[entry.id] = error.localizedDescription
        }
        await reload(repos: [entry.repoID])
    }

    private func branchEntry(named name: String, repoID: String) async -> BranchEntry? {
        guard let repo = repos.first(where: { $0.id == repoID }) else { return nil }
        return branches[repo.id]?.first { $0.name == name }
    }

    func deleteBranches(_ entries: [BranchEntry], allowUnmerged: Bool = false) async {
        guard !isOperating else { return }
        isOperating = true
        defer {
            isOperating = false
            operationProgress = nil
        }
        var affected: Set<String> = []
        var done = 0
        operationProgress = String(localized: "Deleting branch 0 of \(String(entries.count))…")
        let groups = Dictionary(grouping: entries, by: { $0.repoID })
        await withTaskGroup(of: [(String, String?, String?)].self) { group in
            for (_, groupEntries) in groups {
                group.addTask { [service] in
                    var results: [(String, String?, String?)] = []
                    for entry in groupEntries {
                        do {
                            try await service.deleteBranch(entry, allowUnmerged: allowUnmerged)
                            results.append((entry.id, nil, entry.repoID))
                        } catch {
                            results.append((entry.id, error.localizedDescription, nil))
                        }
                    }
                    return results
                }
            }
            for await results in group {
                for (rowKey, message, repoID) in results {
                    rowErrors[rowKey] = message
                    if let repoID {
                        affected.insert(repoID)
                    }
                }
                done += results.count
                operationProgress = String(localized: "Deleting branch \(String(done)) of \(String(entries.count))…")
            }
        }
        await reload(repos: affected)
    }

    func prune(repos: [GitRepoInfo]) async {
        guard !isOperating else { return }
        isOperating = true
        defer {
            isOperating = false
            operationProgress = nil
        }
        var affected: Set<String> = []
        var done = 0
        operationProgress = String(localized: "Pruning repository 0 of \(String(repos.count))…")
        await withTaskGroup(of: (String, String?, String?).self) { group in
            for repo in repos {
                group.addTask { [service] in
                    do {
                        try await service.pruneWorktrees(repo: repo)
                        return (repo.id, nil, repo.id)
                    } catch {
                        return (repo.id, error.localizedDescription, nil)
                    }
                }
            }
            for await (repoID, message, affectedID) in group {
                rowErrors[repoID] = message
                if let affectedID {
                    affected.insert(affectedID)
                }
                done += 1
                operationProgress = String(localized: "Pruning repository \(String(done)) of \(String(repos.count))…")
            }
        }
        await reload(repos: affected)
    }

    // Whole-repo Trash. No reload afterwards: the repo folder is gone, git
    // cannot report on it anymore, so the group is dropped from all state
    // instead of being rescanned into an error row.
    func removeRepository(_ repo: GitRepoInfo) async {
        guard !isOperating else { return }
        isOperating = true
        defer {
            isOperating = false
            operationProgress = nil
        }
        operationProgress = String(localized: "Moving repository to Trash…")
        do {
            try await service.removeRepository(repo, worktrees: worktrees(for: repo))
            repos.removeAll { $0.id == repo.id }
            worktrees[repo.id] = nil
            branches[repo.id] = nil
            // stale selection rows would otherwise point at entries that no
            // longer render anywhere
            selectedKeysBelonging(to: repo.id).forEach { rowErrors[$0] = nil }
        } catch {
            rowErrors[repo.id] = error.localizedDescription
        }
    }

    private func selectedKeysBelonging(to repoID: String) -> [String] {
        (worktrees[repoID]?.map { $0.id } ?? []) + (branches[repoID]?.map { $0.id } ?? [])
    }

    // Single-repo rescan from disk. Reuses reload's merge semantics so a
    // failed load keeps the previous rows instead of blanking the section.
    func refresh(repo: GitRepoInfo) async {
        guard !isOperating, !isScanning else { return }
        isOperating = true
        defer {
            isOperating = false
            operationProgress = nil
        }
        operationProgress = String(localized: "Refreshing \(String(repo.name))…")
        await reload(repos: [repo.id])
    }

    private func reload(repos affected: Set<String>) async {
        guard !affected.isEmpty else { return }
        var wt = worktrees
        var br = branches
        for repo in self.repos where affected.contains(repo.id) {
            if let entries = try? await service.loadWorktrees(repo: repo) {
                wt[repo.id] = entries
            }
            if let entries = try? await service.loadBranches(repo: repo) {
                br[repo.id] = entries
            }
        }
        worktrees = wt
        branches = br
    }
}
