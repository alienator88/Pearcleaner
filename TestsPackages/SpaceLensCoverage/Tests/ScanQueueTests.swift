//
//  ScanQueueTests.swift
//  Drives every ScanQueue branch: enqueue dedup, idle pump, finish-and-repump,
//  per-row remove, clearPending, claim by direct restarts and the parked-scan
//  abandon path that keeps the queue draining after a cancel.
//

import Foundation
import XCTest
@testable import SpaceLensCoverage

@MainActor
final class ScanQueueTests: XCTestCase {
    var started: [ScanQueueItem] = []
    var queue: ScanQueue!

    override func setUp() {
        super.setUp()
        started = []
        queue = ScanQueue()
        queue.starter = { [weak self] item in self?.started.append(item) }
    }

    private func folder(_ path: String) -> URL {
        URL(fileURLWithPath: path)
    }

    private func item(_ path: String, depth: Int = 3, privilege: Bool = false) -> ScanQueueItem {
        ScanQueueItem(id: UUID(), target: URL(fileURLWithPath: path),
                      isFullDisk: path == "/", withPrivilege: privilege, maxDepth: depth)
    }

    func testIdleEnqueuePumpsImmediately() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        XCTAssertEqual(started.count, 1, "free queue must start the first folder right away")
        XCTAssertEqual(queue.current?.target.path, "/Users/x")
        XCTAssertTrue(queue.items.isEmpty)
    }

    func testBusyQueueParksThenPumpsOnFinish() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/z"), isFullDisk: false, maxDepth: 3)
        XCTAssertEqual(started.map(\.target.path), ["/Users/x"], "second folder waits")
        XCTAssertEqual(queue.items.map(\.target.path), ["/Users/y", "/Users/z"])

        queue.finishCurrent()
        XCTAssertEqual(started.map(\.target.path), ["/Users/x", "/Users/y"])
        XCTAssertEqual(queue.current?.target.path, "/Users/y")

        queue.finishCurrent()
        XCTAssertEqual(started.map(\.target.path), ["/Users/x", "/Users/y", "/Users/z"])
        XCTAssertEqual(queue.current?.target.path, "/Users/z", "last item is current, still running")
        queue.finishCurrent()
        XCTAssertNil(queue.current, "queue drains to idle")
    }

    func testDuplicateRequestIsDropped() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        // Same request against the running scan
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        XCTAssertTrue(queue.items.isEmpty, "same request as the live scan parks nothing")
        // Same request against a pending row
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        XCTAssertEqual(queue.items.map(\.target.path), ["/Users/y"], "same request as a pending row parks nothing")
        XCTAssertEqual(started.count, 1)
    }

    func testSameTargetDifferentDepthQueuesTwice() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 5)
        XCTAssertEqual(queue.items.map(\.maxDepth), [5], "a deeper rerun of the same folder is a distinct request")
    }

    func testRemovePendingRow() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        let row = queue.items[0]
        queue.remove(row)
        XCTAssertEqual(queue.items.map(\.target.path), [], "the only pending row is gone")
        XCTAssertEqual(queue.current?.target.path, "/Users/x", "the running scan is untouched")
        queue.finishCurrent()
        XCTAssertEqual(started.map(\.target.path), ["/Users/x"], "nothing pumps after the sole pending row was removed")
        XCTAssertNil(queue.current)
    }

    func testClearPendingKeepsCurrent() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/z"), isFullDisk: false, maxDepth: 3)
        queue.clearPending()
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertEqual(queue.current?.target.path, "/Users/x", "clear never stops the live scan")
        queue.finishCurrent()
        XCTAssertNil(queue.current, "after clear nothing follows the live scan")
    }

    func testClaimReplacesSlotWithoutPumping() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        let before = queue.items
        // A direct restart claims the slot the running scan held
        queue.claim(item("/Users/x", depth: 2))
        XCTAssertEqual(queue.items, before, "claim must not touch pending rows")
        XCTAssertEqual(queue.current?.maxDepth, 2)
        XCTAssertEqual(started.count, 1, "claim itself starts nothing")
    }

    func testAbandonCurrentFreesSlotAndPumps() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        // A parked scan owns the slot without a task; user cancel frees it
        queue.abandonCurrent()
        XCTAssertEqual(queue.current?.target.path, "/Users/y", "the next pending folder starts")
        XCTAssertEqual(queue.items.map(\.target.path), [])
    }

    func testAbandonOnIdleQueueIsNoOp() {
        queue.abandonCurrent()
        XCTAssertNil(queue.current)
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertTrue(started.isEmpty)
    }

    func testFinishOnIdleQueueIsNoOp() {
        queue.finishCurrent()
        XCTAssertNil(queue.current)
        XCTAssertTrue(started.isEmpty)
    }

    func testContainsMatchesCurrentAndPending() {
        queue.enqueue(target: folder("/Users/x"), isFullDisk: false, maxDepth: 3)
        queue.enqueue(target: folder("/Users/y"), isFullDisk: false, maxDepth: 3)
        XCTAssertTrue(queue.contains(target: folder("/Users/x"), withPrivilege: false, maxDepth: 3))
        XCTAssertTrue(queue.contains(target: folder("/Users/y"), withPrivilege: false, maxDepth: 3))
        XCTAssertFalse(queue.contains(target: folder("/Users/x"), withPrivilege: false, maxDepth: 4))
        XCTAssertFalse(queue.contains(target: folder("/Users/x"), withPrivilege: true, maxDepth: 3))
        XCTAssertFalse(queue.contains(target: folder("/Users/z"), withPrivilege: false, maxDepth: 3))
    }

    func testDisplayName() {
        XCTAssertEqual(item("/").displayName, "Full Disk")
        XCTAssertEqual(item("/Users/x").displayName, "x")
    }

    func testItemEquatable() {
        let a = item("/Users/x")
        let b = a
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, item("/Users/x"), "fresh ids make distinct rows even for the same target")
    }
}
