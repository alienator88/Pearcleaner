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

    func loadWorktrees(repo: GitRepoInfo) async throws -> [WorktreeEntry] { [] }
    func loadBranches(repo: GitRepoInfo) async throws -> [BranchEntry] { [] }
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

    private func makeEngine() -> (GitCleanupEngine, GitCleanupViewMockService) {
        let mock = GitCleanupViewMockService()
        return (GitCleanupEngine(service: mock), mock)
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
}
