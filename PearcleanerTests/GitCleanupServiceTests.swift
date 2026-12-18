//  GitCleanupServiceTests.swift
//  PearcleanerTests
//
//  Real git fixtures in temp dirs: scan, worktrees, branches, and the safety
//  invariants for the three mutations. Uses Swift Testing (#expect) so the
//  suite also runs under the SPM coverage harness on machines without full
//  Xcode (CLT ships Testing.framework but not XCTest).
//

import Testing
import Foundation
@testable import Pearcleaner

@Suite(.serialized)
final class GitCleanupServiceTests {
    let service = GitCleanupService()
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("git-cleanup-tests-\(UUID().uuidString)")

    init() {
        try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    // MARK: - Fixture helpers

    @discardableResult
    private func runGit(_ arguments: [String], cwd: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "git \(arguments) failed in \(cwd.path)")
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    @discardableResult
    func makeFixtureRepo(name: String = "repo") throws -> URL {
        let repo = tempDir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], cwd: repo)
        try runGit(["config", "user.email", "test@test.test"], cwd: repo)
        try runGit(["config", "user.name", "Test"], cwd: repo)
        try repo.appendingPathComponent("base.txt").writeToURLHelper("base\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "base commit"], cwd: repo)
        return repo
    }

    @discardableResult
    func addWorktree(to repo: URL, name: String, branch: String) throws -> URL {
        let wt = tempDir.appendingPathComponent(name)
        try runGit(["worktree", "add", "-b", branch, wt.path], cwd: repo)
        return wt
    }

    @discardableResult
    func addMergedBranch(to repo: URL, name: String) throws -> String {
        try runGit(["branch", name], cwd: repo)
        return name
    }

    @discardableResult
    func addUnmergedBranch(to repo: URL, name: String) throws -> String {
        try runGit(["checkout", "-b", name], cwd: repo)
        try repo.appendingPathComponent("unmerged.txt").writeToURLHelper("unmerged\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "unmerged work"], cwd: repo)
        try runGit(["checkout", "main"], cwd: repo)
        return name
    }

    func repoInfo(_ url: URL, defaultBranch: String? = "main") -> GitRepoInfo {
        let path = resolved(url)
        return GitRepoInfo(id: path, path: path, name: url.lastPathComponent, defaultBranch: defaultBranch, isBare: false)
    }

    // git resolves /var to /private/var etc, so entry paths never match the
    // raw fixture URL on macOS temp dirs; normalize to the /private form
    private func resolved(_ url: URL) -> String {
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path
        if p.hasPrefix("/var/") { return "/private" + p }
        return p
    }

    // MARK: - scanBaseFolder

    @Test func scanFindsNestedRepoAndRespectsDepth() async throws {
        let repo = try makeFixtureRepo(name: "outer/inner/repo") // nested under two levels
        let repos = try await service.scanBaseFolder(tempDir, depth: 3)
        #expect(repos.contains { $0.path == resolved(repo) })
        let shallow = try await service.scanBaseFolder(tempDir, depth: 1)
        #expect(!shallow.contains { $0.path == resolved(repo) })
    }

    @Test func scanFindsSiblingReposAndSkipsLinkedWorktrees() async throws {
        let first = try makeFixtureRepo(name: "repo-alpha")
        let second = try makeFixtureRepo(name: "repo-beta")
        let linked = try addWorktree(to: first, name: "wt-linked", branch: "feat/linked")

        let repos = try await service.scanBaseFolder(tempDir, depth: 2)

        #expect(repos.contains { $0.path == resolved(first) })
        #expect(repos.contains { $0.path == resolved(second) })
        // the linked worktree belongs to repo-alpha; it is a worktree row,
        // never an independent repo group
        #expect(!repos.contains { $0.path == resolved(linked) })
    }

    @Test func scanFindsRepoWhenRepoFolderSelectedDirectly() async throws {
        let repo = try makeFixtureRepo(name: "single-repo")

        // selecting the repo folder itself, not a parent holding repos
        let repos = try await service.scanBaseFolder(repo, depth: 0)

        #expect(repos.count == 1)
        #expect(repos.first?.path == resolved(repo))
    }

    @Test func scanFindsOwningRepoWhenLinkedWorktreeFolderSelectedDirectly() async throws {
        let repo = try makeFixtureRepo(name: "owner-repo")
        let linked = try addWorktree(to: repo, name: "wt-linked", branch: "feat/direct")

        // selecting a linked worktree folder resolves to its owning repo
        let repos = try await service.scanBaseFolder(linked, depth: 0)

        #expect(repos.count == 1)
        #expect(repos.first?.path == resolved(repo))
    }

    // MARK: - loadWorktrees

    @Test func loadWorktreesMainDetachedAndStale() async throws {
        let repo = try makeFixtureRepo()
        let linked = try addWorktree(to: repo, name: "wt-linked", branch: "feat/x")
        // detached worktree
        let detached = tempDir.appendingPathComponent("wt-detached")
        try runGit(["worktree", "add", "--detach", detached.path, "HEAD"], cwd: repo)
        // stale: add then delete the folder
        let stale = try addWorktree(to: repo, name: "wt-stale", branch: "feat/stale")
        try FileManager.default.removeItem(at: stale)

        let info = repoInfo(repo)
        let entries = try await service.loadWorktrees(repo: info)
        #expect(entries.count == 4)
        let main = entries.first { $0.path == resolved(repo) }
        #expect(main != nil)
        #expect(main!.isMainWorktree)
        #expect(main!.branch == "main")
        let linkedEntry = entries.first { $0.path == resolved(linked) }
        #expect(linkedEntry != nil)
        #expect(!linkedEntry!.isMainWorktree)
        #expect(linkedEntry!.branch == "feat/x")
        #expect(linkedEntry!.isRemovable)
        let detachedEntry = entries.first { $0.path == resolved(detached) }
        #expect(detachedEntry != nil)
        #expect(detachedEntry!.branch == nil)
        #expect(detachedEntry!.detachedSHA != nil)
        let staleEntry = entries.first { $0.path == resolved(stale) }
        #expect(staleEntry != nil)
        #expect(staleEntry!.isStale)
        #expect(!staleEntry!.isRemovable)
    }

    // MARK: - loadBranches

    @Test func loadBranchesFlags() async throws {
        let repo = try makeFixtureRepo()
        try addMergedBranch(to: repo, name: "merged")
        try addUnmergedBranch(to: repo, name: "unmerged")
        try addMergedBranch(to: repo, name: "master")
        try addWorktree(to: repo, name: "wt-co", branch: "checked-out")

        let entries = try await service.loadBranches(repo: repoInfo(repo))
        #expect(entries.count == 5)
        let main = entries.first { $0.name == "main" }!
        #expect(main.isDefault)
        #expect(main.checkedOutInWorktree)
        #expect(!main.isDeletable)
        #expect(!main.isSelectableForCleanup(unmergedUnlocked: true))
        let merged = entries.first { $0.name == "merged" }!
        #expect(merged.isMergedIntoDefault)
        #expect(merged.isDeletable)
        #expect(merged.isSelectableForCleanup(unmergedUnlocked: false))
        #expect(merged.aheadOfDefault == 0)
        #expect(merged.behindDefault == 0)
        let unmerged = entries.first { $0.name == "unmerged" }!
        #expect(!unmerged.isMergedIntoDefault)
        #expect(!unmerged.isDeletable)
        #expect(!unmerged.isSelectableForCleanup(unmergedUnlocked: false))
        #expect(unmerged.isSelectableForCleanup(unmergedUnlocked: true))
        #expect(unmerged.aheadOfDefault > 0)
        let master = entries.first { $0.name == "master" }!
        #expect(!master.isDefault)
        #expect(!master.isSelectableForCleanup(unmergedUnlocked: true))
        let co = entries.first { $0.name == "checked-out" }!
        #expect(co.checkedOutInWorktree)
        #expect(co.isMergedIntoDefault) // no new commits, so merged, but still protected
        #expect(!co.isDeletable)
        #expect(co.isSelectableForCleanup(unmergedUnlocked: false))
    }

    // MARK: - removeWorktree

    @Test func removeWorktreeSucceedsAndKeepsBranch() async throws {
        let repo = try makeFixtureRepo()
        let wt = try addWorktree(to: repo, name: "wt-rm", branch: "feat/rm")
        let info = repoInfo(repo)
        let entries = try await service.loadWorktrees(repo: info)
        let entry = entries.first { $0.path == resolved(wt) }!
        try await service.removeWorktree(entry, force: false)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        // KEY invariant: branch survives worktree removal
        let branchesAfter = try await service.loadBranches(repo: info)
        #expect(branchesAfter.contains { $0.name == "feat/rm" && $0.checkedOutInWorktree == false })
        // admin entry gone too
        let after = try await service.loadWorktrees(repo: info)
        #expect(!after.contains { $0.path == resolved(wt) })
    }

    @Test func removeWorktreeRefusesMain() async throws {
        let repo = try makeFixtureRepo()
        let entries = try await service.loadWorktrees(repo: repoInfo(repo))
        let main = entries.first { $0.isMainWorktree }!
        await #expect(throws: (any Error).self) {
            try await service.removeWorktree(main, force: true)
        }
        #expect(FileManager.default.fileExists(atPath: repo.path))
    }

    @Test func removeWorktreeRefusesDirtyWithoutForce() async throws {
        let repo = try makeFixtureRepo()
        let wt = try addWorktree(to: repo, name: "wt-dirty", branch: "feat/dirty")
        try wt.appendingPathComponent("dirt.txt").writeToURLHelper("dirty\n")
        let entries = try await service.loadWorktrees(repo: repoInfo(repo))
        let entry = entries.first { $0.path == resolved(wt) }!
        #expect(entry.dirtyFileCount > 0)
        await #expect(throws: (any Error).self) {
            try await service.removeWorktree(entry, force: false)
        }
        #expect(FileManager.default.fileExists(atPath: wt.path), "row-level error, folder must survive")
        try await service.removeWorktree(entry, force: true)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
    }

    @Test func loadWorktreesSurvivesStatusOutputBeyondPipeBuffer() async throws {
        // Regression: git status --porcelain output used to be read only
        // after the child exited. A worktree dirty enough to write more than
        // the pipe buffer (~64KiB) blocked git on write forever and the
        // whole scan hung on loading that one repo. Each porcelain line for
        // an untracked file is at least 43 bytes ("?? " + a temp-dir path),
        // so 2000 files comfortably exceed the buffer.
        let repo = try makeFixtureRepo()
        for i in 0..<2000 {
            try repo.appendingPathComponent("untracked-\(i).txt").writeToURLHelper("junk\n")
        }
        let entries = try await service.loadWorktrees(repo: repoInfo(repo))
        let main = entries.first { $0.isMainWorktree }!
        #expect(main.dirtyFileCount == 2000)
    }

    @Test func parallelRemoveWorktreesAcrossReposSucceeds() async throws {
        // two repos, two linked worktrees each: all four removals run concurrently
        let first = try makeFixtureRepo(name: "repo-par-a")
        let second = try makeFixtureRepo(name: "repo-par-b")
        let wtA1 = try addWorktree(to: first, name: "wt-par-a1", branch: "feat/par-a1")
        let wtA2 = try addWorktree(to: first, name: "wt-par-a2", branch: "feat/par-a2")
        let wtB1 = try addWorktree(to: second, name: "wt-par-b1", branch: "feat/par-b1")
        let wtB2 = try addWorktree(to: second, name: "wt-par-b2", branch: "feat/par-b2")

        let infoA = repoInfo(first)
        let infoB = repoInfo(second)
        let aEntries = try await service.loadWorktrees(repo: infoA).filter { !$0.isMainWorktree }
        let bEntries = try await service.loadWorktrees(repo: infoB).filter { !$0.isMainWorktree }
        let all = aEntries + bEntries
        #expect(all.count == 4)

        await withTaskGroup(of: Void.self) { group in
            for entry in all {
                group.addTask { [service] in
                    try? await service.removeWorktree(entry, force: false)
                }
            }
        }

        for wt in [wtA1, wtA2, wtB1, wtB2] {
            #expect(!FileManager.default.fileExists(atPath: wt.path))
        }
        let afterA = try await service.loadWorktrees(repo: infoA)
        #expect(afterA.count == 1 && afterA.first!.isMainWorktree)
        let afterB = try await service.loadWorktrees(repo: infoB)
        #expect(afterB.count == 1 && afterB.first!.isMainWorktree)
    }

    @Test func concurrentBranchDeletesInOneRepoSucceed() async throws {
        // two merged branches in one repo deleted concurrently: git's own
        // packed-refs lock serializes the ref updates, both must be gone
        let repo = try makeFixtureRepo()
        try addMergedBranch(to: repo, name: "merged-par-1")
        try addMergedBranch(to: repo, name: "merged-par-2")
        let info = repoInfo(repo)

        let entries = try await service.loadBranches(repo: info)
        let toDelete = entries.filter { $0.name == "merged-par-1" || $0.name == "merged-par-2" }
        #expect(toDelete.count == 2)

        await withTaskGroup(of: Void.self) { group in
            for entry in toDelete {
                group.addTask { [service] in
                    try? await service.deleteBranch(entry)
                }
            }
        }

        let after = try await service.loadBranches(repo: info)
        #expect(!after.contains { $0.name == "merged-par-1" })
        #expect(!after.contains { $0.name == "merged-par-2" })
    }

    @Test func removeWorktreeRefusesStale() async throws {
        let repo = try makeFixtureRepo()
        let stale = try addWorktree(to: repo, name: "wt-stale2", branch: "feat/stale2")
        try FileManager.default.removeItem(at: stale)
        let entries = try await service.loadWorktrees(repo: repoInfo(repo))
        let entry = entries.first { $0.path == resolved(stale) }!
        #expect(entry.isStale)
        await #expect(throws: (any Error).self) {
            try await service.removeWorktree(entry, force: true)
        }
    }

    // MARK: - deleteBranch

    @Test func squashMergedBranchIsFlaggedDeletableAndDeleted() async throws {
        let repo = try makeFixtureRepo()
        // squash-merge flow: branch commits, then the same content lands on
        // main as one new commit whose parent is the old main tip
        try runGit(["checkout", "-b", "squash-work"], cwd: repo)
        try repo.appendingPathComponent("squash.txt").writeToURLHelper("squash\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "squash work"], cwd: repo)
        try runGit(["checkout", "main"], cwd: repo)
        try repo.appendingPathComponent("squash.txt").writeToURLHelper("squash\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "squash work (squashed)"], cwd: repo)

        let entries = try await service.loadBranches(repo: repoInfo(repo))
        let squash = entries.first { $0.name == "squash-work" }!
        #expect(!squash.isMergedIntoDefault) // tip is not an ancestor of main
        #expect(squash.mergedViaSquash)
        #expect(squash.isDeletable)
        // honest object counts: the branch still holds its own commit that
        // main lacks (squash made a different object), and lacks main's new one
        #expect(squash.aheadOfDefault == 1)
        #expect(squash.behindDefault == 1)

        try await service.deleteBranch(squash)
        let after = try await service.loadBranches(repo: repoInfo(repo))
        #expect(!after.contains { $0.name == "squash-work" })

        // partial coverage: one branch commit not in the default branch is
        // unsafe, the whole branch must be patch-covered
        try runGit(["checkout", "-b", "half-merged"], cwd: repo)
        try repo.appendingPathComponent("part-a.txt").writeToURLHelper("a\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "part a"], cwd: repo)
        try repo.appendingPathComponent("part-b.txt").writeToURLHelper("b\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "part b"], cwd: repo)
        try runGit(["checkout", "main"], cwd: repo)
        try repo.appendingPathComponent("part-a.txt").writeToURLHelper("a\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "part a (squashed)"], cwd: repo)

        let entries2 = try await service.loadBranches(repo: repoInfo(repo))
        let half = entries2.first { $0.name == "half-merged" }!
        #expect(!half.isDeletable)
        #expect(!half.mergedViaSquash)
        #expect(half.aheadOfDefault > 0)
        await #expect(throws: (any Error).self) {
            try await service.deleteBranch(half)
        }
        let after2 = try await service.loadBranches(repo: repoInfo(repo))
        #expect(after2.contains { $0.name == "half-merged" })

        // unmerged deletion stays opt-in: default and checked-out branches
        // never unlock, unmerged ones do with the explicit flag
        #expect(half.isDeletable(unmergedUnlocked: true))
        let main2 = after2.first { $0.name == "main" }!
        #expect(!main2.isDeletable(unmergedUnlocked: true))
        try await service.deleteBranch(half, allowUnmerged: true)
        let after3 = try await service.loadBranches(repo: repoInfo(repo))
        #expect(!after3.contains { $0.name == "half-merged" })
    }

    @Test func deleteBranchMergedUnmergedDefaultCheckedOut() async throws {
        let repo = try makeFixtureRepo()
        try addMergedBranch(to: repo, name: "merged")
        try addUnmergedBranch(to: repo, name: "unmerged")
        try addWorktree(to: repo, name: "wt-co2", branch: "co-branch")
        let info = repoInfo(repo)

        let entries = try await service.loadBranches(repo: info)
        let merged = entries.first { $0.name == "merged" }!
        try await service.deleteBranch(merged)
        let afterMerge = try await service.loadBranches(repo: info)
        #expect(!afterMerge.contains { $0.name == "merged" })

        let unmerged = entries.first { $0.name == "unmerged" }!
        await #expect(throws: (any Error).self) {
            try await service.deleteBranch(unmerged)
        }

        let main = entries.first { $0.name == "main" }!
        await #expect(throws: (any Error).self) {
            try await service.deleteBranch(main)
        }

        let co = entries.first { $0.name == "co-branch" }!
        await #expect(throws: (any Error).self) {
            try await service.deleteBranch(co)
        }
    }

    @Test func deleteBranchSucceedsAfterPairedWorktreeRemoved() async throws {
        let repo = try makeFixtureRepo()
        try addMergedBranch(to: repo, name: "merged-wt")
        try runGit(["worktree", "add", tempDir.appendingPathComponent("wt-paired").path, "merged-wt"], cwd: repo)
        let info = repoInfo(repo)

        // snapshot taken while the branch is checked out: locked
        let entries = try await service.loadBranches(repo: info)
        let branch = entries.first { $0.name == "merged-wt" }!
        #expect(branch.checkedOutInWorktree)
        await #expect(throws: (any Error).self) {
            try await service.deleteBranch(branch)
        }

        // the view removes the paired worktree first, then deletes the branch
        let worktrees = try await service.loadWorktrees(repo: info)
        try await service.removeWorktree(worktrees.first { $0.branch == "merged-wt" }!, force: false)
        try await service.deleteBranch(branch)

        let after = try await service.loadBranches(repo: info)
        #expect(!after.contains { $0.name == "merged-wt" })
    }

    @Test func removeWorktreeThenDeleteAssociatedMergedBranch() async throws {
        let repo = try makeFixtureRepo()
        try addMergedBranch(to: repo, name: "wt-merged")
        try runGit(["worktree", "add", tempDir.appendingPathComponent("wt-assoc").path, "wt-merged"], cwd: repo)
        let info = repoInfo(repo)

        let worktrees = try await service.loadWorktrees(repo: info)
        let entry = worktrees.first { $0.branch == "wt-merged" }!
        try await service.removeWorktree(entry, force: false)

        // engine chains: after the worktree is gone, the branch is deletable
        let branches = try await service.loadBranches(repo: info)
        let branch = branches.first { $0.name == "wt-merged" }!
        #expect(!branch.checkedOutInWorktree)
        #expect(branch.isMergedIntoDefault)
        try await service.deleteBranch(branch)

        let after = try await service.loadBranches(repo: info)
        #expect(!after.contains { $0.name == "wt-merged" })
    }

    // MARK: - pruneWorktrees

    @Test func pruneClearsStaleAdminEntry() async throws {
        let repo = try makeFixtureRepo()
        let stale = try addWorktree(to: repo, name: "wt-prune", branch: "feat/prune")
        try FileManager.default.removeItem(at: stale)
        let info = repoInfo(repo)
        var entries = try await service.loadWorktrees(repo: info)
        #expect(entries.contains { $0.isStale })
        try await service.pruneWorktrees(repo: info)
        entries = try await service.loadWorktrees(repo: info)
        #expect(!entries.contains { $0.isStale })
        cleanup()
    }

    // MARK: - stats

    @Test func statsParseCommitterAndCreationDates() async throws {
        let repo = try makeFixtureRepo(name: "repo-stats")
        try runGit(["config", "user.name", "Fixture Author"], cwd: repo)
        try runGit(["config", "user.email", "fixture@test.test"], cwd: repo)
        try repo.appendingPathComponent("extra.txt").writeToURLHelper("extra\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "extra commit"], cwd: repo)

        let info = repoInfo(repo)
        let worktrees = try await service.loadWorktrees(repo: info)
        let main = worktrees.first { $0.isMainWorktree }!
        #expect(main.lastCommitCommitter != nil)
        #expect(main.lastCommitEmail?.contains("@") == true)
        #expect(main.commitCount >= 1)
        #expect(main.createdAt != nil)

        let branches = try await service.loadBranches(repo: info)
        let mainBranch = branches.first { $0.name == "main" }!
        #expect(mainBranch.creationDate != nil)
        #expect(mainBranch.committer != nil)
        #expect(mainBranch.committerEmail?.contains("@") == true)
        #expect(mainBranch.commitCount >= 1)
    }

    // MARK: - BranchSort

    private func entry(_ name: String, isDefault: Bool = false, lastCommitDate: Date?) -> BranchEntry {
        BranchEntry(
            id: "r/\(name)", repoID: "r", name: name, isDefault: isDefault,
            isMergedIntoDefault: !isDefault, aheadOfDefault: 0, behindDefault: 0,
            checkedOutInWorktree: false, mergedViaSquash: false,
            lastCommitDate: lastCommitDate, lastCommitAuthor: nil,
            lastCommitSubject: nil, creationDate: nil, committer: nil,
            committerEmail: nil, commitCount: 1
        )
    }

    @Test func branchSortNameIsPassthrough() {
        let entries = [
            entry("b", lastCommitDate: Date(timeIntervalSince1970: 3)),
            entry("a", lastCommitDate: Date(timeIntervalSince1970: 1)),
        ]
        // .name always sorts ascending name order (the same order the service
        // delivers), so the direction default keeps the old visual result
        #expect(BranchSort.name.sorted(entries).map(\.name) == ["a", "b"])
        #expect(BranchSort.allCases.map(\.id) == ["name", "lastCommit", "checkout", "repoName"])
        #expect(!BranchSort.name.localizedName.isEmpty)
        #expect(!BranchSort.lastCommit.localizedName.isEmpty)
        #expect(!BranchSort.repoName.localizedName.isEmpty)
        #expect(BranchSort.repoName.defaultDirection == .ascending)
    }

    @Test func branchSortLastCommitDefaultsDescendingAndDeterministic() {
        let d1 = Date(timeIntervalSince1970: 100)
        let d2 = Date(timeIntervalSince1970: 200)
        let d3 = Date(timeIntervalSince1970: 300)
        let entries = [
            entry("old", lastCommitDate: d1),
            entry("main", isDefault: true, lastCommitDate: d1),
            entry("nil-b", lastCommitDate: nil),
            entry("fresh", lastCommitDate: d3),
            entry("nil-a", lastCommitDate: nil),
            entry("newest", lastCommitDate: d2),
            entry("also-fresh", lastCommitDate: d3),
        ]
        // lastCommit defaults to descending (newest first), the app-wide
        // date-key convention; nils sink in both directions, name tiebreak
        // ascending among equal dates
        #expect(BranchSort.lastCommit.defaultDirection == .descending)
        #expect(BranchSort.name.defaultDirection == .ascending)
        #expect(BranchSort.checkout.defaultDirection == .ascending)
        #expect(BranchSort.lastCommit.sorted(entries, direction: .descending).map(\.name) == ["main", "also-fresh", "fresh", "newest", "old", "nil-a", "nil-b"])
        #expect(BranchSort.lastCommit.sorted(entries, direction: .ascending).map(\.name) == ["main", "old", "newest", "also-fresh", "fresh", "nil-a", "nil-b"])
    }

    @Test func branchSortLastCommitPinsNilDatesAtBottomInBothDirections() {
        let d1 = Date(timeIntervalSince1970: 100)
        let d2 = Date(timeIntervalSince1970: 200)
        let entries = [
            entry("nil-a", lastCommitDate: nil),
            entry("new", lastCommitDate: d2),
            entry("nil-b", lastCommitDate: nil),
            entry("old", lastCommitDate: d1),
        ]
        #expect(BranchSort.lastCommit.sorted(entries, direction: .ascending).map(\.name) == ["old", "new", "nil-a", "nil-b"])
        #expect(BranchSort.lastCommit.sorted(entries, direction: .descending).map(\.name) == ["new", "old", "nil-a", "nil-b"])
    }

    @Test func branchSortAppliesToServiceLoadedEntries() async throws {
        let repo = try makeFixtureRepo()
        try addMergedBranch(to: repo, name: "beta")
        try runGit(["checkout", "-b", "alpha"], cwd: repo)
        try runGit(["commit", "--allow-empty", "-m", "fresh work"], cwd: repo)
        try runGit(["checkout", "main"], cwd: repo)

        let entries = try await service.loadBranches(repo: repoInfo(repo))
        let sorted = BranchSort.lastCommit.sorted(entries)
        // real git dates are near-identical here, so pin the invariants:
        // default first, deterministic name order among equal dates
        #expect(sorted.first?.isDefault == true)
        #expect(sorted.map(\.name) == BranchSort.lastCommit.sorted(sorted).map(\.name))
        #expect(BranchSort.name.sorted(entries).map(\.name) == entries.map(\.name).sorted())
    }

    @Test func branchSortCheckoutCase() {
        let entries = [
            entry("main", isDefault: true, lastCommitDate: nil),
            entry("feature", lastCommitDate: nil),
            entry("alpha", lastCommitDate: nil),
        ]
        #expect(BranchSort.checkout.sorted(entries, checkoutBranch: "feature").map(\.name) == ["feature", "main", "alpha"])
        // nil checkoutBranch: no pinned row, default first then name order
        #expect(BranchSort.checkout.sorted(entries).map(\.name) == ["main", "alpha", "feature"])
        // name sorts ascending regardless of checkoutBranch
        #expect(BranchSort.name.sorted(entries, checkoutBranch: "feature").map(\.name) == ["alpha", "feature", "main"])
        #expect(BranchSort.lastCommit.sorted(entries, checkoutBranch: "feature").map(\.name) == ["main", "alpha", "feature"])
        #expect(!BranchSort.checkout.localizedName.isEmpty)
    }

    // MARK: - BranchSort direction

    @Test func branchSortDirectionFlipsNameOrder() {
        let entries = [
            entry("b", lastCommitDate: nil),
            entry("c", lastCommitDate: nil),
            entry("a", lastCommitDate: nil),
        ]
        #expect(BranchSort.name.sorted(entries, direction: .ascending).map(\.name) == ["a", "b", "c"])
        #expect(BranchSort.name.sorted(entries, direction: .descending).map(\.name) == ["c", "b", "a"])
    }

    @Test func branchSortDirectionFlipsLastCommitButKeepsDefaultPinned() {
        let d1 = Date(timeIntervalSince1970: 100)
        let d2 = Date(timeIntervalSince1970: 200)
        let entries = [
            entry("old", lastCommitDate: d1),
            entry("main", isDefault: true, lastCommitDate: d1),
            entry("new", lastCommitDate: d2),
        ]
        // ascending = oldest first, descending = newest first; default
        // stays pinned in both directions
        #expect(BranchSort.lastCommit.sorted(entries, direction: .ascending).map(\.name) == ["main", "old", "new"])
        #expect(BranchSort.lastCommit.sorted(entries, direction: .descending).map(\.name) == ["main", "new", "old"])
    }

    @Test func branchSortDirectionKeepsCheckoutSegmentsPinned() {
        let entries = [
            entry("main", isDefault: true, lastCommitDate: nil),
            entry("feature", lastCommitDate: nil),
            entry("alpha", lastCommitDate: nil),
        ]
        // segment order (checked-out branch, default, rest) is direction-
        // independent; only the name order inside the rest flips
        #expect(BranchSort.checkout.sorted(entries, checkoutBranch: "feature", direction: .descending).map(\.name) == ["feature", "main", "alpha"])
        let more = [
            entry("main", isDefault: true, lastCommitDate: nil),
            entry("zz", lastCommitDate: nil),
            entry("aa", lastCommitDate: nil),
        ]
        #expect(BranchSort.checkout.sorted(more, checkoutBranch: nil, direction: .ascending).map(\.name) == ["main", "aa", "zz"])
        #expect(BranchSort.checkout.sorted(more, checkoutBranch: nil, direction: .descending).map(\.name) == ["main", "zz", "aa"])
    }

    @Test func sortedReposDirectionFlipsNameAndLastCommit() {
        let a = GitRepoInfo(id: "/a", path: "/a", name: "alpha", defaultBranch: "main", isBare: false)
        let b = GitRepoInfo(id: "/b", path: "/b", name: "bravo", defaultBranch: "main", isBare: false)
        #expect(BranchSort.name.sortedRepos([b, a], worktrees: [:], direction: .ascending).map(\.name) == ["alpha", "bravo"])
        #expect(BranchSort.name.sortedRepos([b, a], worktrees: [:], direction: .descending).map(\.name) == ["bravo", "alpha"])

        let older = GitRepoInfo(id: "/older", path: "/older", name: "older", defaultBranch: "main", isBare: false)
        let newer = GitRepoInfo(id: "/newer", path: "/newer", name: "newer", defaultBranch: "main", isBare: false)
        let worktrees: [String: [WorktreeEntry]] = [
            "/older": [wt(branch: "main", repoID: "/older", date: Date(timeIntervalSince1970: 100))],
            "/newer": [wt(branch: "main", repoID: "/newer", date: Date(timeIntervalSince1970: 200))],
        ]
        // same convention as the branch list: ascending = oldest first,
        // descending = newest first
        #expect(BranchSort.lastCommit.sortedRepos([older, newer], worktrees: worktrees, direction: .ascending).map(\.name) == ["older", "newer"])
        #expect(BranchSort.lastCommit.sortedRepos([older, newer], worktrees: worktrees, direction: .descending).map(\.name) == ["newer", "older"])
    }

    @Test func sortedReposDirectionKeepsOffDefaultGroupFirst() {
        let onMain = GitRepoInfo(id: "/onmain", path: "/onmain", name: "a-on-main", defaultBranch: "main", isBare: false)
        let off = GitRepoInfo(id: "/off", path: "/off", name: "z-off", defaultBranch: "main", isBare: false)
        let worktrees: [String: [WorktreeEntry]] = [
            "/onmain": [wt(branch: "main", repoID: "/onmain")],
            "/off": [wt(branch: "topic", repoID: "/off")],
        ]
        // off-default group stays first in both directions; only the name
        // ordering inside each group follows the direction
        #expect(BranchSort.checkout.sortedRepos([onMain, off], worktrees: worktrees, direction: .descending).map(\.name) == ["z-off", "a-on-main"])
    }

    @Test func sortedReposIsDeterministicAcrossReSorts() {
        // equal keys (same name, or nil dates) must not reshuffle equal-key
        // repos between re-sorts: the LazyVStack scroll position survives a
        // single-repo refresh only when the visible order is reproducible
        let a = GitRepoInfo(id: "/a", path: "/a", name: "same", defaultBranch: "main", isBare: false)
        let b = GitRepoInfo(id: "/b", path: "/b", name: "same", defaultBranch: "main", isBare: false)
        let c = GitRepoInfo(id: "/c", path: "/c", name: "same", defaultBranch: "main", isBare: false)
        for sort in BranchSort.allCases {
            for direction in SortDirection.allCases {
                let once = sort.sortedRepos([b, a, c], worktrees: [:], direction: direction)
                let twice = sort.sortedRepos(once, worktrees: [:], direction: direction)
                #expect(once.map(\.id) == twice.map(\.id), "\(sort.rawValue) \(direction.rawValue)")
            }
        }
        // equal name breaks ties by id, both directions
        #expect(BranchSort.name.sortedRepos([b, a], worktrees: [:]).map(\.id) == ["/a", "/b"])
        #expect(BranchSort.name.sortedRepos([a, b], worktrees: [:], direction: .descending).map(\.id) == ["/b", "/a"])
        // nil dates keep the same sink order across re-sorts
        let undated: [String: [WorktreeEntry]] = [:]
        let once = BranchSort.lastCommit.sortedRepos([b, a], worktrees: undated)
        #expect(once.map(\.id) == BranchSort.lastCommit.sortedRepos(once, worktrees: undated).map(\.id))
    }

    // MARK: - switchMainCheckout

    @Test func switchMainCheckoutReturnsFolderToDefaultBranch() async throws {
        let repo = try makeFixtureRepo()
        try runGit(["checkout", "-b", "other"], cwd: repo)
        try runGit(["commit", "--allow-empty", "-m", "other work"], cwd: repo)

        let info = repoInfo(repo)
        let before = try await service.loadWorktrees(repo: info)
        let main = before.first { $0.isMainWorktree }!
        #expect(main.branch == "other")

        try await service.switchMainCheckout(main)
        let after = try await service.loadWorktrees(repo: info)
        #expect(after.first { $0.isMainWorktree }!.branch == "main")
    }

    @Test func switchMainCheckoutRefusesDirtyFolder() async throws {
        let repo = try makeFixtureRepo()
        try runGit(["checkout", "-b", "other"], cwd: repo)
        try repo.appendingPathComponent("dirty.txt").writeToURLHelper("dirty\n")

        let info = repoInfo(repo)
        let before = try await service.loadWorktrees(repo: info)
        let main = before.first { $0.isMainWorktree }!
        #expect(main.dirtyFileCount > 0)
        await #expect(throws: Error.self) { try await service.switchMainCheckout(main) }
        let after = try await service.loadWorktrees(repo: info)
        #expect(after.first { $0.isMainWorktree }!.branch == "other")
    }

    @Test func switchMainCheckoutRefusesAlreadyOnDefault() async throws {
        let repo = try makeFixtureRepo()
        let info = repoInfo(repo)
        let main = try await service.loadWorktrees(repo: info).first { $0.isMainWorktree }!
        await #expect(throws: Error.self) { try await service.switchMainCheckout(main) }
    }

    @Test func switchMainCheckoutRefusesLinkedWorktree() async throws {
        let repo = try makeFixtureRepo()
        try runGit(["checkout", "-b", "other"], cwd: repo)
        let wt = try addWorktree(to: repo, name: "wt-linked", branch: "linked")
        let info = repoInfo(repo)
        let linked = try await service.loadWorktrees(repo: info).first { $0.path == resolved(wt) }
        await #expect(throws: Error.self) { try await service.switchMainCheckout(linked!) }
    }

    @Test func switchMainCheckoutRecreatesMissingDefaultRef() async throws {
        let repo = try makeFixtureRepo()
        // record the default branch on a remote so it survives the local ref
        let up = tempDir.appendingPathComponent("upstream.git")
        try runGit(["init", "--bare", up.path], cwd: repo)
        try runGit(["remote", "add", "origin", up.path], cwd: repo)
        try runGit(["push", "origin", "main"], cwd: repo)
        try runGit(["remote", "set-head", "origin", "main"], cwd: repo)
        try runGit(["checkout", "-b", "other"], cwd: repo)
        try runGit(["commit", "--allow-empty", "-m", "other work"], cwd: repo)
        // main's local ref is gone, its commits survive via the remote
        try runGit(["branch", "-D", "main"], cwd: repo)

        let info = repoInfo(repo)
        let before = try await service.loadWorktrees(repo: info)
        let main = before.first { $0.isMainWorktree }!
        try await service.switchMainCheckout(main)
        let out = try runGit(["branch", "--show-current"], cwd: repo)
        #expect(out.trimmingCharacters(in: .whitespacesAndNewlines) == "main")
    }

    @Test func switchMainCheckoutFailsWhenDefaultBranchUnknown() async throws {
        // neither remote HEAD, main/master refs, nor HEAD resolve: the lookup
        // falls through every candidate and returns nil
        let bogus = WorktreeEntry(
            id: "r/wt", repoID: "/nonexistent/git-cleanup-path", path: "/nonexistent/git-cleanup-path",
            branch: "other", detachedSHA: nil, isMainWorktree: true, isStale: false,
            dirtyFileCount: 0, sizeBytes: 0, lastCommitDate: nil, lastCommitAuthor: nil,
            lastCommitSubject: nil, lastCommitCommitter: nil, lastCommitEmail: nil,
            commitCount: 0, createdAt: nil
        )
        await #expect(throws: Error.self) { try await service.switchMainCheckout(bogus) }
    }

    @Test func switchMainCheckoutFallsBackToHEADForUnconventionalDefault() async throws {
        // default branch is neither main/master nor behind a remote, so the
        // lookup only finds it through HEAD
        let repo = tempDir.appendingPathComponent("repo-trunk")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try runGit(["init", "-b", "trunk"], cwd: repo)
        try runGit(["config", "user.email", "test@test.test"], cwd: repo)
        try runGit(["config", "user.name", "Test"], cwd: repo)
        try repo.appendingPathComponent("base.txt").writeToURLHelper("base\n")
        try runGit(["add", "."], cwd: repo)
        try runGit(["commit", "-m", "base commit"], cwd: repo)

        let info = repoInfo(repo, defaultBranch: "trunk")
        let main = try await service.loadWorktrees(repo: info).first { $0.isMainWorktree }!
        // HEAD resolves to trunk, so the entry already sits on the default
        await #expect(throws: Error.self) { try await service.switchMainCheckout(main) }
    }

    func wt(branch: String?, repoID: String = "/repo", main: Bool = true, date: Date? = nil) -> WorktreeEntry {
        WorktreeEntry(
            id: "\(repoID)/\(branch ?? "detached")", repoID: repoID, path: "\(repoID)/\(branch ?? "detached")",
            branch: branch, detachedSHA: branch == nil ? "abc1234" : nil, isMainWorktree: main, isStale: false,
            dirtyFileCount: 0, sizeBytes: 0, lastCommitDate: date, lastCommitAuthor: nil,
            lastCommitSubject: nil, lastCommitCommitter: nil, lastCommitEmail: nil,
            commitCount: 1, createdAt: nil
        )
    }

    // MARK: - BranchFilter offDefaultCheckout

    @Test func branchFilterOffDefaultMatchesAllBranchEntries() {
        let entry = BranchEntry(
            id: "r/main", repoID: "r", name: "main", isDefault: true,
            isMergedIntoDefault: true, aheadOfDefault: 0, behindDefault: 0,
            checkedOutInWorktree: false, mergedViaSquash: false, lastCommitDate: nil,
            lastCommitAuthor: nil, lastCommitSubject: nil, creationDate: nil,
            committer: nil, committerEmail: nil, commitCount: 1
        )
        #expect(BranchFilter.offDefaultCheckout.matches(entry))
    }

    @Test func branchFilterLocalizedNameForNewCase() {
        #expect(!BranchFilter.offDefaultCheckout.localizedName.isEmpty)
        #expect(BranchFilter.offDefaultCheckout.localizedName == "not on default branch")
        #expect(BranchFilter.offDefaultCheckout.id == "offDefaultCheckout")
        #expect(BranchFilter.allCases.map(\.id).contains("all"))
    }

    @Test func matchesRepoHidesOnDefaultRepo() {
        let repo = GitRepoInfo(id: "/repo", path: "/repo", name: "repo", defaultBranch: "main", isBare: false)
        #expect(!BranchFilter.offDefaultCheckout.matchesRepo(repo, mainWorktree: wt(branch: "main")))
    }

    @Test func matchesRepoShowsOffDefaultRepo() {
        let repo = GitRepoInfo(id: "/repo", path: "/repo", name: "repo", defaultBranch: "main", isBare: false)
        #expect(BranchFilter.offDefaultCheckout.matchesRepo(repo, mainWorktree: wt(branch: "topic")))
    }

    @Test func matchesRepoDetachedHeadIsOffDefault() {
        let repo = GitRepoInfo(id: "/repo", path: "/repo", name: "repo", defaultBranch: "main", isBare: false)
        #expect(BranchFilter.offDefaultCheckout.matchesRepo(repo, mainWorktree: wt(branch: nil)))
    }

    @Test func matchesRepoHiddenWithoutDefaultBranch() {
        let repo = GitRepoInfo(id: "/repo", path: "/repo", name: "repo", defaultBranch: nil, isBare: false)
        #expect(!BranchFilter.offDefaultCheckout.matchesRepo(repo, mainWorktree: wt(branch: "topic")))
    }

    @Test func matchesRepoHiddenWithoutMainWorktree() {
        let repo = GitRepoInfo(id: "/repo", path: "/repo", name: "repo", defaultBranch: "main", isBare: false)
        #expect(!BranchFilter.offDefaultCheckout.matchesRepo(repo, mainWorktree: nil))
    }

    @Test func oldFilterCasesNeverHideRepos() {
        let repo = GitRepoInfo(id: "/repo", path: "/repo", name: "repo", defaultBranch: "main", isBare: false)
        let mainWorktree = wt(branch: "topic")
        for filter in BranchFilter.allCases where filter != .offDefaultCheckout {
            #expect(filter.matchesRepo(repo, mainWorktree: mainWorktree))
        }
    }

    // MARK: - BranchSort.sortedRepos

    @Test func sortedReposByName() {
        let b = GitRepoInfo(id: "/b", path: "/b", name: "bravo", defaultBranch: "main", isBare: false)
        let a = GitRepoInfo(id: "/a", path: "/a", name: "alpha", defaultBranch: "main", isBare: false)
        #expect(BranchSort.name.sortedRepos([b, a], worktrees: [:]) == [a, b])
    }

    @Test func sortedReposByRepoNameKey() {
        let b = GitRepoInfo(id: "/b", path: "/b", name: "bravo", defaultBranch: "main", isBare: false)
        let a = GitRepoInfo(id: "/a", path: "/a", name: "alpha", defaultBranch: "main", isBare: false)
        // the dedicated repo-name key orders the repo list in both
        // directions regardless of the branch sort key
        #expect(BranchSort.repoName.sortedRepos([b, a], worktrees: [:]) == [a, b])
        #expect(BranchSort.repoName.sortedRepos([b, a], worktrees: [:], direction: .descending) == [b, a])
    }

    @Test func sortedReposByLastCommit() {
        let older = GitRepoInfo(id: "/older", path: "/older", name: "older", defaultBranch: "main", isBare: false)
        let newer = GitRepoInfo(id: "/newer", path: "/newer", name: "newer", defaultBranch: "main", isBare: false)
        let undated = GitRepoInfo(id: "/undated", path: "/undated", name: "undated", defaultBranch: "main", isBare: false)
        let worktrees: [String: [WorktreeEntry]] = [
            "/older": [wt(branch: "main", repoID: "/older", date: Date(timeIntervalSince1970: 100))],
            "/newer": [wt(branch: "main", repoID: "/newer", date: Date(timeIntervalSince1970: 200))],
            "/undated": [wt(branch: "main", repoID: "/undated", date: nil)],
        ]
        // function default direction is ascending (oldest first), undated
        // sink in both directions
        #expect(BranchSort.lastCommit.sortedRepos([undated, older, newer], worktrees: worktrees, direction: .descending) == [newer, older, undated])
        #expect(BranchSort.lastCommit.sortedRepos([undated, older, newer], worktrees: worktrees, direction: .ascending) == [older, newer, undated])
    }

    @Test func sortedReposLastCommitNameTiebreak() {
        let b = GitRepoInfo(id: "/b", path: "/b", name: "bravo", defaultBranch: "main", isBare: false)
        let a = GitRepoInfo(id: "/a", path: "/a", name: "alpha", defaultBranch: "main", isBare: false)
        let date = Date(timeIntervalSince1970: 100)
        let worktrees: [String: [WorktreeEntry]] = [
            "/a": [wt(branch: "main", repoID: "/a", date: date)],
            "/b": [wt(branch: "main", repoID: "/b", date: date)],
        ]
        #expect(BranchSort.lastCommit.sortedRepos([b, a], worktrees: worktrees) == [a, b])
    }

    @Test func sortedReposByCheckoutPutsOffDefaultFirst() {
        let onMain = GitRepoInfo(id: "/onmain", path: "/onmain", name: "z-on-main", defaultBranch: "main", isBare: false)
        let offA = GitRepoInfo(id: "/offa", path: "/offa", name: "a-off", defaultBranch: "main", isBare: false)
        let offB = GitRepoInfo(id: "/offb", path: "/offb", name: "b-off", defaultBranch: "main", isBare: false)
        let worktrees: [String: [WorktreeEntry]] = [
            "/onmain": [wt(branch: "main", repoID: "/onmain")],
            "/offa": [wt(branch: "topic", repoID: "/offa")],
            "/offb": [wt(branch: nil, repoID: "/offb")],
        ]
        #expect(BranchSort.checkout.sortedRepos([onMain, offB, offA], worktrees: worktrees) == [offA, offB, onMain])
    }

    // MARK: - removeRepository

    @Test func removeRepositoryTrashesRootAndLinkedWorktrees() async throws {
        let repo = try makeFixtureRepo(name: "repo-rm")
        let wt = try addWorktree(to: repo, name: "wt-rm", branch: "feat/rm-repo")
        let info = repoInfo(repo)
        let entries = try await service.loadWorktrees(repo: info)

        try await service.removeRepository(info, worktrees: entries)

        // root and the linked worktree (which lives outside repo.path) are
        // both gone, the whole repository is in the Trash
        #expect(!FileManager.default.fileExists(atPath: repo.path))
        #expect(!FileManager.default.fileExists(atPath: wt.path))
    }

    @Test func removeRepositoryThrowsWhenRepoMissing() async throws {
        let bogus = GitRepoInfo(id: "/nonexistent/git-cleanup-repo", path: "/nonexistent/git-cleanup-repo", name: "gone", defaultBranch: "main", isBare: false)
        await #expect(throws: Error.self) {
            try await service.removeRepository(bogus, worktrees: [])
        }
    }

    // MARK: - run-failure pipe close

    @Test func loadWorktreesOnDeletedRepoFailsPromptly() async throws {
        // Regression: Process.run() throws for a missing currentDirectoryURL,
        // and before the fix the two pipe drain tasks waited for an EOF that
        // never arrived (no child ever opened the write ends), so loadWorktrees
        // hung forever. The catch block now closes both write ends and the
        // call must throw promptly.
        let repo = try makeFixtureRepo(name: "repo-run-fail")
        let repos = try await service.scanBaseFolder(tempDir, depth: 1)
        #expect(repos.contains { $0.path == resolved(repo) })
        try FileManager.default.removeItem(at: repo)

        let info = repoInfo(repo)
        let start = Date()
        await #expect(throws: (any Error).self) {
            try await service.loadWorktrees(repo: info)
        }
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 10, "run-failure path must not hang on pipe EOF, took \(elapsed)s")
    }

    // MARK: - off-default end to end

    @Test func repoLevelSortAndFilterAgainstRealRepos() async throws {
        let normal = try makeFixtureRepo(name: "normal-repo")
        let offRepo = try makeFixtureRepo(name: "off-repo")
        try runGit(["checkout", "-b", "topic"], cwd: offRepo)

        let normalInfo = repoInfo(normal)
        let offInfo = repoInfo(offRepo)
        let normalWTs = try await service.loadWorktrees(repo: normalInfo)
        let offWTs = try await service.loadWorktrees(repo: offInfo)
        let worktrees: [String: [WorktreeEntry]] = [normalInfo.id: normalWTs, offInfo.id: offWTs]

        #expect(!BranchFilter.offDefaultCheckout.matchesRepo(normalInfo, mainWorktree: normalWTs.first { $0.isMainWorktree }))
        #expect(BranchFilter.offDefaultCheckout.matchesRepo(offInfo, mainWorktree: offWTs.first { $0.isMainWorktree }))

        #expect(BranchSort.checkout.sortedRepos([normalInfo, offInfo], worktrees: worktrees).first?.name == "off-repo")
        #expect(BranchSort.name.sortedRepos([offInfo, normalInfo], worktrees: worktrees).map { $0.name } == ["normal-repo", "off-repo"])
        // both commits share the same second, so lastCommit can tie and fall
        // back to name ordering; just assert the output is stable and complete
        let lastCommitOrder = BranchSort.lastCommit.sortedRepos([offInfo, normalInfo], worktrees: worktrees)
        #expect(lastCommitOrder.map { $0.name }.sorted() == ["normal-repo", "off-repo"])
        #expect(BranchSort.lastCommit.sortedRepos(lastCommitOrder, worktrees: worktrees).map { $0.id } == lastCommitOrder.map { $0.id })

        let normalBranches = try await service.loadBranches(repo: normalInfo)
        let offBranches = try await service.loadBranches(repo: offInfo)
        for entry in normalBranches + offBranches {
            #expect(BranchFilter.offDefaultCheckout.matches(entry))
        }
    }

    private func cleanup() {
        try? FileManager.default.removeItem(at: tempDir)
    }
}

private extension URL {
    func writeToURLHelper(_ content: String) throws {
        try content.write(to: self, atomically: true, encoding: .utf8)
    }
}
