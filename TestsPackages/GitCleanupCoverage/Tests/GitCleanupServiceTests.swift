// Wrapper so the PearcleanerTests suite runs under the SPM coverage harness
// without Xcode: the production test file is mirrored into the SPM test
// target via this copy step because SPM cannot include files outside the
// package's declared test path.
//
// The production suite lives at PearcleanerTests/GitCleanupServiceTests.swift;
// edit it there, this script re-syncs the copy before every test run.

import Testing
import Foundation
@testable import GitCleanupCoverage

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
        try addWorktree(to: repo, name: "wt-co", branch: "checked-out")

        let entries = try await service.loadBranches(repo: repoInfo(repo))
        #expect(entries.count == 4)
        let main = entries.first { $0.name == "main" }!
        #expect(main.isDefault)
        #expect(main.checkedOutInWorktree)
        #expect(!main.isDeletable)
        let merged = entries.first { $0.name == "merged" }!
        #expect(merged.isMergedIntoDefault)
        #expect(merged.isDeletable)
        #expect(merged.aheadOfDefault == 0)
        #expect(merged.behindDefault == 0)
        let unmerged = entries.first { $0.name == "unmerged" }!
        #expect(!unmerged.isMergedIntoDefault)
        #expect(!unmerged.isDeletable)
        #expect(unmerged.aheadOfDefault > 0)
        let co = entries.first { $0.name == "checked-out" }!
        #expect(co.checkedOutInWorktree)
        #expect(co.isMergedIntoDefault) // no new commits, so merged, but still protected
        #expect(!co.isDeletable)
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

    private func cleanup() {
        try? FileManager.default.removeItem(at: tempDir)
    }
}

private extension URL {
    func writeToURLHelper(_ content: String) throws {
        try content.write(to: self, atomically: true, encoding: .utf8)
    }
}