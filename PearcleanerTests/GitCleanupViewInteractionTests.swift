//
//  GitCleanupViewInteractionTests.swift
//  PearcleanerTests
//
//  Covers the notification-triggered rescan in GitCleanupView, its
//  empty-folder guard, and the post-pick seam (handlePickedFolder).
//  No axdriver needed: assertions run against a mock GitCleanupServicing.
//

import XCTest
import SwiftUI
@testable import Pearcleaner

final class GitCleanupViewMockService: GitCleanupServicing, @unchecked Sendable {
    private let lock = NSLock()
    private var scans: [(folder: URL, depth: Int)] = []
    private let fixtureWorktrees: [WorktreeEntry]
    private let fixtureBranches: [BranchEntry]

    init(worktrees: [WorktreeEntry] = [], branches: [BranchEntry] = []) {
        fixtureWorktrees = worktrees
        fixtureBranches = branches
    }

    // NSLock methods are NS_SWIFT_UNAVAILABLE_FROM_ASYNC on the CLT SDK, so
    // the async call site routes through this synchronous helper
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var scanCalls: [(folder: URL, depth: Int)] {
        withLock { scans }
    }

    func scanBaseFolder(_ url: URL, depth: Int) async throws -> [GitRepoInfo] {
        withLock { scans.append((url, depth)) }
        return [
            GitRepoInfo(id: url.path, path: url.path, name: url.lastPathComponent, defaultBranch: "main", isBare: false)
        ]
    }

    func loadWorktrees(repo: GitRepoInfo) async throws -> [WorktreeEntry] {
        fixtureWorktrees.filter { $0.repoID == repo.id }
    }
    func loadBranches(repo: GitRepoInfo) async throws -> [BranchEntry] {
        fixtureBranches.filter { $0.repoID == repo.id }
    }
    func removeWorktree(_ entry: WorktreeEntry, force: Bool) async throws {}
    func deleteBranch(_ entry: BranchEntry, allowUnmerged: Bool) async throws {}
    func pruneWorktrees(repo: GitRepoInfo) async throws {}
    func switchMainCheckout(_ entry: WorktreeEntry) async throws {}
    func removeRepository(_ repo: GitRepoInfo, worktrees: [WorktreeEntry]) async throws {}
}

@MainActor
final class GitCleanupViewInteractionTests: XCTestCase {

    var harness = InteractionHarness()

    override func tearDown() {
        harness.tearDown()
        UserDefaults.standard.removeObject(forKey: "settings.gitCleanup.lastFolder")
        UserDefaults.standard.removeObject(forKey: "settings.gitCleanup.depth")
        super.tearDown()
    }

    private func makeEngine(mock: GitCleanupViewMockService = GitCleanupViewMockService()) -> (GitCleanupEngine, GitCleanupViewMockService) {
        return (GitCleanupEngine(service: mock), mock)
    }

    private func makeBranch(repoID: String, name: String, isDefault: Bool = false, merged: Bool) -> BranchEntry {
        BranchEntry(
            id: "\(repoID)/\(name)", repoID: repoID, name: name, isDefault: isDefault,
            isMergedIntoDefault: merged, aheadOfDefault: merged ? 0 : 1, behindDefault: 0,
            checkedOutInWorktree: false, mergedViaSquash: false, lastCommitDate: nil,
            lastCommitAuthor: nil, lastCommitSubject: nil, creationDate: nil,
            committer: nil, committerEmail: nil, commitCount: 1
        )
    }

    private func makeWorktree(repoID: String, name: String, branch: String, isMain: Bool = false) -> WorktreeEntry {
        WorktreeEntry(
            id: "\(repoID)/\(name)", repoID: repoID, path: "\(repoID)/\(name)",
            branch: branch, detachedSHA: nil, isMainWorktree: isMain, isStale: false,
            dirtyFileCount: 0, sizeBytes: 10, lastCommitDate: nil, lastCommitAuthor: nil,
            lastCommitSubject: nil, lastCommitCommitter: nil, lastCommitEmail: nil,
            commitCount: 1, createdAt: nil
        )
    }

    private func hostCleanupView(engine: GitCleanupEngine, folder: URL) {
        engine.startScan(folder: folder, depth: 1)
        harness.host(GitCleanupView().environmentObject(engine), manager: harness.makeManager())
        harness.spinLoop(0.8)
    }

    // The defaults keys are seeded before hosting because @AppStorage captures
    // its values when the hosted body first renders, not at each notification.
    func testNotificationRefreshStartsScanWithSeededFolder() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitcleanup-refresh-\(UUID().uuidString)", isDirectory: true)
        UserDefaults.standard.set(tempDir.path, forKey: "settings.gitCleanup.lastFolder")
        UserDefaults.standard.set(2, forKey: "settings.gitCleanup.depth")

        let (engine, mock) = makeEngine()
        harness.host(GitCleanupView().environmentObject(engine), manager: harness.makeManager())
        harness.spinLoop(0.5)

        NotificationCenter.default.post(name: NSNotification.Name("GitCleanupViewShouldRefresh"), object: nil)
        harness.spinLoop(0.8)

        let calls = mock.scanCalls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.folder.path, tempDir.path)
        XCTAssertEqual(calls.first?.depth, 2)
    }

    func testNotificationRefreshSkipsScanWhenNoLastFolder() throws {
        UserDefaults.standard.removeObject(forKey: "settings.gitCleanup.lastFolder")

        let (engine, mock) = makeEngine()
        harness.host(GitCleanupView().environmentObject(engine), manager: harness.makeManager())
        harness.spinLoop(0.5)

        NotificationCenter.default.post(name: NSNotification.Name("GitCleanupViewShouldRefresh"), object: nil)
        harness.spinLoop(0.8)

        XCTAssertEqual(mock.scanCalls.count, 0)
    }

    func testHandlePickedFolderUpdatesLastFolderAndStartsScan() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitcleanup-picked-\(UUID().uuidString)", isDirectory: true)
        UserDefaults.standard.set(4, forKey: "settings.gitCleanup.depth")

        let (engine, mock) = makeEngine()
        let view = GitCleanupView()
        view.handlePickedFolder(tempDir, engine: engine)
        harness.spinLoop(0.8)

        XCTAssertEqual(UserDefaults.standard.string(forKey: "settings.gitCleanup.lastFolder"), tempDir.path)
        let calls = mock.scanCalls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.folder.path, tempDir.path)
        XCTAssertEqual(calls.first?.depth, 4)
    }

    func testSelectAllBranchesExcludesMainMasterAndUnmergedBranchesByDefault() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitcleanup-branches-\(UUID().uuidString)", isDirectory: true)
        let repoID = folder.path
        let branches = [
            makeBranch(repoID: repoID, name: "main", isDefault: true, merged: true),
            makeBranch(repoID: repoID, name: "master", merged: true),
            makeBranch(repoID: repoID, name: "feature/merged", merged: true),
            makeBranch(repoID: repoID, name: "feature/unmerged", merged: false)
        ]
        let worktrees = [makeWorktree(repoID: repoID, name: "main", branch: "main", isMain: true)]
        let (engine, _) = makeEngine(mock: GitCleanupViewMockService(worktrees: worktrees, branches: branches))
        hostCleanupView(engine: engine, folder: folder)

        XCTAssertTrue(try harness.press(containing: "Select all branches in this repo"))
        XCTAssertTrue(try harness.waitForElement(containing: "Delete 1 Branches…"))
        XCTAssertTrue(try harness.pressExactRole("AXButton", label: "Delete 1 Branches…"))
        XCTAssertTrue(try harness.waitForElement(containing: "All selected branches are fully merged"))
        XCTAssertTrue(try harness.elementExists(containing: "Branches: feature/merged"))
        XCTAssertTrue(try harness.press(containing: "Cancel"))
    }

    func testSelectAllWorktreesButtonSelectsAndDeselectsRemovableWorktrees() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitcleanup-worktrees-\(UUID().uuidString)", isDirectory: true)
        let repoID = folder.path
        let worktrees = [
            makeWorktree(repoID: repoID, name: "main", branch: "main", isMain: true),
            makeWorktree(repoID: repoID, name: "linked", branch: "feature/linked")
        ]
        let (engine, _) = makeEngine(mock: GitCleanupViewMockService(worktrees: worktrees))
        hostCleanupView(engine: engine, folder: folder)

        XCTAssertTrue(try harness.press(containing: "Select all worktrees in this repo"))
        XCTAssertTrue(try harness.elementExists(containing: "Deselect all worktrees in this repo"))
        XCTAssertTrue(try harness.elementExists(containing: "Remove 1 Worktrees…"))
        XCTAssertTrue(try harness.press(containing: "Deselect all worktrees in this repo"))
        XCTAssertTrue(try harness.elementExists(containing: "Select all worktrees in this repo"))
    }
}
