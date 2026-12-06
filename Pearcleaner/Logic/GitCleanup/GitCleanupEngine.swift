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

    init(service: GitCleanupServicing = GitCleanupService()) {
        self.service = service
    }

    func scan(folder: URL, depth: Int) async {
        isScanning = true
        repos = []
        worktrees = [:]
        branches = [:]
        rowErrors = [:]
        scanProgress = String(localized: "Scanning \(String(folder.lastPathComponent))…")
        do {
            let found = try await service.scanBaseFolder(folder, depth: depth)
            repos = found
            lastScanFolder = folder
            var wt: [String: [WorktreeEntry]] = [:]
            var br: [String: [BranchEntry]] = [:]
            var pendingPublishes = 0
            for (index, repo) in found.enumerated() {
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
                    worktrees = wt
                    branches = br
                    pendingPublishes = 0
                }
            }
            scanProgress = nil
        } catch {
            scanProgress = nil
            lastScanError = error.localizedDescription
        }
        isScanning = false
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
        for (index, entry) in entries.enumerated() {
            operationProgress = String(localized: "Removing worktree \(String(index + 1)) of \(String(entries.count))…")
            do {
                try await service.removeWorktree(entry, force: force)
                rowErrors[entry.id] = nil
                affected.insert(entry.repoID)
                if deleteAssociatedBranches, let branch = entry.branch,
                   let branchEntry = await branchEntry(named: branch, repoID: entry.repoID) {
                    do {
                        try await service.deleteBranch(branchEntry, allowUnmerged: false)
                    } catch {
                        rowErrors[branchEntry.id] = error.localizedDescription
                    }
                }
            } catch {
                rowErrors[entry.id] = error.localizedDescription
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
        for (index, entry) in entries.enumerated() {
            operationProgress = String(localized: "Deleting branch \(String(index + 1)) of \(String(entries.count))…")
            do {
                try await service.deleteBranch(entry, allowUnmerged: allowUnmerged)
                rowErrors[entry.id] = nil
                affected.insert(entry.repoID)
            } catch {
                rowErrors[entry.id] = error.localizedDescription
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
        for (index, repo) in repos.enumerated() {
            operationProgress = String(localized: "Pruning repository \(String(index + 1)) of \(String(repos.count))…")
            do {
                try await service.pruneWorktrees(repo: repo)
                affected.insert(repo.id)
            } catch {
                rowErrors[repo.id] = error.localizedDescription
            }
        }
        await reload(repos: affected)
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
