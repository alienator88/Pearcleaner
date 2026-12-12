// Wrapper so the PearcleanerTests suite runs under the SPM coverage harness
// without Xcode: the production test file is mirrored into the SPM test
// target via this copy step because SPM cannot include files outside the
// package's declared test path.
//
// The production suite lives at PearcleanerTests/GitCleanupEngineTests.swift;
// edit it there, this script re-syncs the copy before every test run.

import Testing
import Foundation
@testable import GitCleanupCoverage


private func makeRepo(_ name: String) -> GitRepoInfo {
    GitRepoInfo(id: "/tmp/repos/\(name)", path: "/tmp/repos/\(name)", name: name, defaultBranch: "main", isBare: false)
}

private func makeWorktree(_ repo: GitRepoInfo, name: String) -> WorktreeEntry {
    WorktreeEntry(
        id: "\(repo.id)/\(name)", repoID: repo.id, path: "\(repo.id)/\(name)",
        branch: name, detachedSHA: nil, isMainWorktree: name == "main",
        isStale: false, dirtyFileCount: 0, sizeBytes: 10, lastCommitDate: nil,
        lastCommitAuthor: nil, lastCommitSubject: nil, lastCommitCommitter: nil,
        lastCommitEmail: nil, commitCount: 1, createdAt: nil
    )
}

private func makeBranch(_ repo: GitRepoInfo, name: String) -> BranchEntry {
    BranchEntry(
        id: "\(repo.id)/\(name)", repoID: repo.id, name: name, isDefault: name == "main",
        isMergedIntoDefault: true, aheadOfDefault: 0, behindDefault: 0,
        checkedOutInWorktree: false, mergedViaSquash: false, lastCommitDate: nil,
        lastCommitAuthor: nil, lastCommitSubject: nil, creationDate: nil,
        committer: nil, committerEmail: nil, commitCount: 1
    )
}

/// One-shot parking gate. arm() must happen before the call that should park.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var parked = false

    // NSLock is unavailable from async contexts, so every lock/unlock pair
    // goes through this synchronous helper
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func arm() {
        withLock { armed = true }
    }

    func release() {
        let cont = withLock {
            let cont = continuation
            continuation = nil
            armed = false
            parked = false
            return cont
        }
        cont?.resume()
    }

    var isParked: Bool {
        withLock { parked }
    }

    func waitIfArmed() async {
        // deciding under the lock and suspending outside it keeps the lock
        // from being held across the await
        let shouldSuspend = withLock { armed && continuation == nil && !parked }
        guard shouldSuspend else { return }
        await withCheckedContinuation { cont in
            // release() between the decision and the suspend must not be lost:
            // if the gate went away meanwhile, run immediately
            withLock {
                if !armed || continuation != nil || parked {
                    cont.resume()
                } else {
                    continuation = cont
                    parked = true
                }
            }
        }
    }
}

/// Service mock. scanGate parks (and optionally throws for) the first scan,
/// worktreeGate parks the first loadWorktrees call.
private final class MockService: GitCleanupServicing, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var scansStarted = 0
    let scanGate = Gate()
    let worktreeGate = Gate()
    private let repo: GitRepoInfo
    private var throwFirstScan: Bool

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    init(repo: GitRepoInfo, throwFirstScan: Bool = false) {
        self.repo = repo
        self.throwFirstScan = throwFirstScan
    }

    func scanBaseFolder(_ url: URL, depth: Int) async throws -> [GitRepoInfo] {
        let shouldThrow = withLock {
            let first = scansStarted == 0
            scansStarted += 1
            return first && throwFirstScan
        }
        await scanGate.waitIfArmed()
        if shouldThrow { throw GitCleanupError.scanFolderUnreadable(repo.name) }
        return [repo]
    }

    func loadWorktrees(repo: GitRepoInfo) async throws -> [WorktreeEntry] {
        await worktreeGate.waitIfArmed()
        return [makeWorktree(repo, name: "main")]
    }

    func loadBranches(repo: GitRepoInfo) async throws -> [BranchEntry] {
        [makeBranch(repo, name: "main")]
    }

    func removeWorktree(_ entry: WorktreeEntry, force: Bool) async throws {}
    func deleteBranch(_ entry: BranchEntry, allowUnmerged: Bool) async throws {}
    func pruneWorktrees(repo: GitRepoInfo) async throws {}
    func switchMainCheckout(_ entry: WorktreeEntry) async throws {}
    func removeRepository(_ repo: GitRepoInfo, worktrees: [WorktreeEntry]) async throws {}
}

@Suite(.serialized)
@MainActor
final class GitCleanupEngineTests {
    let folder = URL(fileURLWithPath: "/tmp/repos")

    /// startScan detaches the scan into a main-actor Task; poll until the
    /// condition holds so assertions see settled state, not mid-flight rows.
    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @Test func scanPublishesReposWorktreesAndClearsLoading() async {
        let repo = makeRepo("alpha")
        let engine = GitCleanupEngine(service: MockService(repo: repo))

        await engine.scan(folder: folder, depth: 3)

        #expect(engine.repos == [repo])
        #expect(engine.worktrees[repo.id]?.count == 1)
        #expect(engine.branches[repo.id]?.count == 1)
        #expect(!engine.isScanning)
        #expect(engine.scanProgress == nil)
        #expect(engine.lastScanError == nil)
        #expect(engine.lastScanFolder == folder)
    }

    @Test func scanErrorClearsProgressAndSurfacesError() async {
        let service = MockService(repo: makeRepo("beta"), throwFirstScan: true)
        let engine = GitCleanupEngine(service: service)

        await engine.scan(folder: folder, depth: 3)

        #expect(!engine.isScanning)
        #expect(engine.scanProgress == nil)
        #expect(engine.lastScanError != nil)
        #expect(engine.repos.isEmpty)
    }

    @Test func supersededScanStopsPublishingAndWinnerKeepsResults() async {
        let repo = makeRepo("gamma")
        let service = MockService(repo: repo)
        let engine = GitCleanupEngine(service: service)

        // scan A parks inside loadWorktrees after finding the repo
        service.worktreeGate.arm()
        engine.startScan(folder: folder, depth: 3)
        await waitUntil { service.worktreeGate.isParked }
        #expect(engine.isScanning)

        // scan B supersedes A while A is provably mid-walk
        engine.startScan(folder: folder, depth: 3)
        await waitUntil(timeout: 5) { !engine.isScanning }
        #expect(engine.repos == [repo])
        #expect(engine.worktrees[repo.id]?.count == 1)

        // A resumes after cancellation: no republish, no blanked results
        service.worktreeGate.release()
        await waitUntil(timeout: 2) { true }
        #expect(engine.repos == [repo])
        #expect(engine.worktrees[repo.id]?.count == 1)
        #expect(engine.branches[repo.id]?.count == 1)
        #expect(!engine.isScanning)
        #expect(engine.scanProgress == nil)
        #expect(engine.lastScanError == nil)
        #expect(service.scansStarted == 2)
    }

    @Test func startScanTwiceBackToBackSettlesOnLatestResults() async {
        let repo = makeRepo("delta")
        let service = MockService(repo: repo)
        let engine = GitCleanupEngine(service: service)

        engine.startScan(folder: folder, depth: 3)
        engine.startScan(folder: folder, depth: 3)
        await waitUntil(timeout: 5) { !engine.isScanning && !engine.repos.isEmpty }

        #expect(engine.repos == [repo])
        #expect(engine.worktrees[repo.id]?.count == 1)
        #expect(engine.branches[repo.id]?.count == 1)
        #expect(engine.scanProgress == nil)
        #expect(engine.lastScanError == nil)
        #expect(engine.lastScanFolder == folder)
        #expect(service.scansStarted == 2)
    }

    @Test func cancelledScanThrowingDoesNotTouchReplacementState() async {
        let repo = makeRepo("epsilon")
        // first scanBaseFolder parks then throws; second returns normally
        let service = MockService(repo: repo, throwFirstScan: true)
        let engine = GitCleanupEngine(service: service)

        service.scanGate.arm()
        service.worktreeGate.arm()
        engine.startScan(folder: folder, depth: 3)
        await waitUntil { service.scanGate.isParked }

        // scan B takes over; A is cancelled but still parked
        engine.startScan(folder: folder, depth: 3)
        await waitUntil { service.worktreeGate.isParked }
        #expect(engine.isScanning)
        let progressBefore = engine.scanProgress
        #expect(progressBefore != nil)

        // A un-parks and throws: the catch guard must swallow everything
        service.scanGate.release()
        await waitUntil(timeout: 2) { true }
        #expect(engine.lastScanError == nil)
        #expect(engine.scanProgress == progressBefore)
        #expect(engine.isScanning)

        // B finishes normally
        service.worktreeGate.release()
        await waitUntil(timeout: 5) { !engine.isScanning }
        #expect(engine.repos == [repo])
        #expect(engine.scanProgress == nil)
        #expect(engine.lastScanError == nil)
        #expect(service.scansStarted == 2)
    }
}