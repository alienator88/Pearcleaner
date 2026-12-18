//
//  SpaceLensHardlinkDedupTests.swift
//  Pearcleaner
//

import Testing
import Foundation
@testable import SpaceLensCoverage

// walkDirectory reads real files, so each test builds a throwaway tree under
// NSTemporaryDirectory. Allocated size on APFS rounds up to a 4096 block,
// which is why the assertions compare against the walk's own measurement of a
// single-linked reference file instead of a hardcoded byte count.
struct SpaceLensHardlinkDedupTests {

    private func makeTempDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("spacelens-dedup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func write(_ bytes: Int, name: String, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    @Test func hardlinkCountedOnce() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try write(4096, name: "shared.bin", in: dir)
        try FileManager.default.linkItem(at: file, to: dir.appendingPathComponent("alias.bin"))

        let referenceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: referenceDir) }
        try write(4096, name: "single.bin", in: referenceDir)

        let measured = await SpaceLensScanner.walkDirectory(url: referenceDir, skipFirmlinks: false, maxDepth: 1).size
        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.size == measured)
    }

    // Same file hardlinked into two sibling directories: the scan walks each
    // directory as its own subtree, so only a scan-scoped dedup set (not one
    // per walkDirectory call) can count the shared inode once.
    @Test func hardlinkAcrossDirectoriesCountedOncePerScan() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirA = dir.appendingPathComponent("dirA")
        let dirB = dir.appendingPathComponent("dirB")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let file = try write(4096, name: "shared.bin", in: dirA)
        try FileManager.default.linkItem(at: file, to: dirB.appendingPathComponent("shared.bin"))

        let referenceDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: referenceDir) }
        try write(4096, name: "single.bin", in: referenceDir)

        // referenceDir is a top-level file-less directory, so both measured trees
        // carry only the one hardlinked file's block-rounded size
        let measured = await SpaceLensScanner.walkDirectory(url: referenceDir, skipFirmlinks: false, maxDepth: 1).size
        let scanner = SpaceLensScanner()
        let scanned = await scanner.scan(target: dir, isFullDisk: false, maxDepth: 1)
        #expect(scanned.size == measured)
    }

    @Test func hardlinkKeepsBothTiles() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try write(4096, name: "shared.bin", in: dir)
        try FileManager.default.linkItem(at: file, to: dir.appendingPathComponent("alias.bin"))

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.children.count == 2)
    }

    @Test func distinctFilesBothCounted() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try write(4096, name: "a.bin", in: dir)
        _ = try write(4096, name: "b.bin", in: dir)

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.children.count == 2)
        #expect(walked.children[0].size == walked.children[1].size)
        #expect(walked.size == walked.children[0].size * 2)
    }

    @Test func unreadableSubfolderMarkedDenied() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let deniedDir = dir.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedDir.path)
        }

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        let child = try #require(walked.children.first { $0.name == "locked" })
        #expect(child.accessError != nil)
        #expect(walked.hasAccessErrors())
    }

    @Test func nestedDeniedFolderDoesNotBlockAncestor() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // The locked folder sits one level down: marking the readable, fully
        // measured "outer" ancestor would block its drilldown, so the walk must
        // leave it untouched and only skip the denied subtree.
        let deniedDir = dir.appendingPathComponent("outer/locked")
        try FileManager.default.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: deniedDir.path)
        }

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        let outer = try #require(walked.children.first { $0.name == "outer" })
        #expect(outer.accessError == nil)
        #expect(!walked.hasAccessErrors())
    }

    @Test func symlinkContributesNothing() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let outsideDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        let target = try write(4096, name: "outside.bin", in: outsideDir)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link.bin"),
                                                   withDestinationURL: target)

        let walked = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        #expect(walked.size == 0)
        #expect(walked.children.isEmpty)
    }

    // Top-level files took a different branch than folders in the single-pass
    // scan: pre-change BFS levels only ever saw directories, so a loose file at
    // the target's top level was never asserted to keep its own tile and size.
    @Test func topLevelFileKeepsOwnTileAndSize() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try write(4096, name: "loose.bin", in: dir)
        let sub = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        _ = try write(4096, name: "inside.bin", in: sub)

        let scanner = SpaceLensScanner()
        let root = await scanner.scan(target: dir, isFullDisk: false, maxDepth: 1)

        let fileTile = try #require(root.children.first { $0.name == "loose.bin" })
        let subTile = try #require(root.children.first { $0.name == "sub" })
        #expect(fileTile.size > 0)
        #expect(fileTile.children.isEmpty)
        #expect(subTile.size > 0)
        #expect(root.size == fileTile.size + subTile.size)
        #expect(root.children.count == 2)
    }

    // The pre-walk directory guard is the only path where scan() answers with a
    // file-sized root; without it the caller has no way to know a non-folder
    // target was measured at all instead of returning an empty tree.
    @Test func scanOnRegularFileTargetMeasuresLeafRoot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = try write(4096, name: "single.bin", in: dir)

        let scanner = SpaceLensScanner()
        let root = await scanner.scan(target: file, isFullDisk: false, maxDepth: 1)

        #expect(root.name == "single.bin")
        #expect(root.children.isEmpty)
        #expect(root.size > 0)

        let reference = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        let referenceChild = try #require(reference.children.first { $0.name == "single.bin" })
        #expect(root.size == referenceChild.size)
    }

    // Full-disk scans name the root by volume, not by lastPathComponent (""
    // for "/"); scanning "/" in a test is off-limits, so isFullDisk on a temp
    // dir exercises the same volumeName branch without the whole-disk walk.
    @Test func fullDiskFlagNamesRootByVolume() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try write(4096, name: "payload.bin", in: dir)

        let scanner = SpaceLensScanner()
        let root = await scanner.scan(target: dir, isFullDisk: true, maxDepth: 1)

        #expect(!root.name.isEmpty)
        #expect(root.name != dir.lastPathComponent)
        #expect(root.size > 0)
        #expect(root.children.count == 1)
    }

    // Cancellation is generation-based, and the invariant a user can observe is
    // that a cancelled scan never grows a tile for a folder the walker abandoned.
    // Partial-vs-complete is timing dependent (the scanner publishes on a
    // 1-second throttle, and a fast disk can finish a whole wave between two
    // publishes), so this asserts only what must hold either way: no internal
    // "cancelled" marker escapes, and the tree keeps whatever it did measure.
    @Test func cancelledScanNeverSurfacesCancelledTile() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let entryCount = 400
        for index in 0..<entryCount {
            let sub = dir.appendingPathComponent(String(format: "d%04d", index))
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 16).write(to: sub.appendingPathComponent("f.bin"))
        }

        let scanner = SpaceLensScanner()
        // Cancel from the first publish (the empty root, emitted before any wave
        // starts). That is a real mid-scan cancel, and it needs no timing luck.
        let cancelled = CancelOnce()
        let root = await scanner.scan(target: dir, isFullDisk: false, maxDepth: 1) { _ in
            if await cancelled.claim() { await scanner.cancel() }
        }

        #expect(await cancelled.claimed)
        func assertNoCancelledTile(_ node: SpaceLensNode) {
            #expect(node.accessError != "cancelled")
            for child in node.children { assertNoCancelledTile(child) }
        }
        assertNoCancelledTile(root)
        #expect(root.children.count <= entryCount)
    }

    // A later scan must survive a cancel that was aimed at an earlier one: the
    // generation counter exists so a cancel landing after a restart cannot kill
    // the new scan. Two sequential scans prove the second one still completes.
    @Test func cancelFromEarlierScanDoesNotKillTheNext() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try write(4096, name: "payload.bin", in: dir)

        let scanner = SpaceLensScanner()
        await scanner.cancel()
        let first = await scanner.scan(target: dir, isFullDisk: false, maxDepth: 1)
        await scanner.cancel()
        let second = await scanner.scan(target: dir, isFullDisk: false, maxDepth: 1)

        #expect(first.size > 0)
        #expect(second.size > 0)
        #expect(second.children.count == 1)
    }

    // A full-disk walk prunes /System/Volumes by name, because that subtree is the
    // Data volume's firmlink alias surface and walking it would read the whole disk
    // twice. The fixture can never be "real" /System, so the root is a parameter.
    @Test func systemShallowWalkSkipsVolumesAndMeasuresTheRest() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let volumes = dir.appendingPathComponent("Volumes")
        try FileManager.default.createDirectory(at: volumes, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 65536).write(to: volumes.appendingPathComponent("padded.bin"))

        let keep = dir.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
        _ = try write(4096, name: "kept.bin", in: keep)
        // A loose file beside the folders takes the shallow walk's leaf branch
        _ = try write(4096, name: "loose.bin", in: dir)

        let node = await SpaceLensScanner.walkSystemShallow(rootPath: dir.path, maxDepth: 1)

        #expect(!node.children.contains { $0.name == "Volumes" })
        #expect(node.children.contains { $0.name == "Library" })
        let loose = try #require(node.children.first { $0.name == "loose.bin" })
        #expect(loose.size > 0)
        #expect(loose.children.isEmpty)
        // The pruned 64 KiB folder must not reach the total: the root equals the
        // kept folder plus the loose file, with nothing left over for Volumes
        let library = try #require(node.children.first { $0.name == "Library" })
        #expect(node.size == library.size + loose.size)
        #expect(node.size > 0)
    }

    // A denied folder reads as "Access denied" instead of an empty folder, which is
    // what offers the admin rescan. The marker belongs to the denied folder's own tile,
    // keyed by path, so a readable folder that exposes it is never flagged. Only a walk
    // root's direct child is markable: a denial one ring deeper would pin the error on a
    // readable ancestor and block that ancestor's drilldown, so it stays quiet.
    @Test func deniedFolderMarksItsOwnTileAndNotTheExposingAncestor() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let outer = dir.appendingPathComponent("outer")
        let locked = outer.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        _ = try write(4096, name: "kept.bin", in: outer)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        // Walking outer makes "locked" a direct child: markable, and outer stays clean
        let parentWalk = await SpaceLensScanner.walkDirectory(url: outer, skipFirmlinks: false, maxDepth: 1)
        let lockedTile = try #require(parentWalk.children.first { $0.name == "locked" })
        #expect(lockedTile.accessError != nil)
        #expect(parentWalk.hasAccessErrors())

        // Walking from above leaves the denial one ring too deep: quiet, no ancestor flag
        let grandparentWalk = await SpaceLensScanner.walkDirectory(url: dir, skipFirmlinks: false, maxDepth: 1)
        let outerTile = try #require(grandparentWalk.children.first { $0.name == "outer" })
        #expect(outerTile.accessError == nil)
        #expect(!grandparentWalk.hasAccessErrors())
    }

    // rescanSubtree backs lazy drill-down and admin rescans: a missing path must
    // read as gone (nil), a file must come back as a leaf, and a folder must
    // agree with the same walk the main scan would have run.
    @Test func rescanSubtreeMatchesWalkForDirectoryAndLeafForFile() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let file = try write(4096, name: "inside.bin", in: sub)

        let scanner = SpaceLensScanner()

        let missing = await scanner.rescanSubtree(at: dir.appendingPathComponent("gone"))
        #expect(missing == nil)

        let leaf = try #require(await scanner.rescanSubtree(at: file))
        #expect(leaf.children.isEmpty)
        #expect(leaf.size > 0)

        let rescanned = try #require(await scanner.rescanSubtree(at: sub, maxDepth: 1))
        let walked = await SpaceLensScanner.walkDirectory(url: sub, skipFirmlinks: false, maxDepth: 1)
        #expect(rescanned.size == walked.size)
        #expect(rescanned.children.count == walked.children.count)
    }
}

// The publish callback runs inside the scanner's own task, so "have I already
// cancelled" lives in an actor instead of a captured Bool that would race it.
actor CancelOnce {
    private var didClaim = false
    var claimed: Bool { didClaim }

    func claim() -> Bool {
        guard !didClaim else { return false }
        didClaim = true
        return true
    }
}

// Tooltip second line lives on the model so both charts and the harness share
// one implementation. Nodes are constructed directly: these paths depend only
// on stored state, not on the filesystem.

@Suite struct SpaceLensTooltipDetailTests {
    private func node(size: Int64, isProtected: Bool = false,
                      accessError: String? = nil) -> SpaceLensNode {
        SpaceLensNode(url: URL(fileURLWithPath: "/tmp/peartile"),
                      size: size, isProtected: isProtected, accessError: accessError)
    }

    @Test func accessErrorBeatsEverything() {
        #expect(node(size: 100, isProtected: true, accessError: "Access denied")
            .tooltipDetail() == "Access denied")
    }

    @Test func plainSizeFormatsBytes() {
        #expect(node(size: 4096).tooltipDetail() == formatBytes(4096))
    }

    @Test func protectedZeroSizeDropsTheNumber() {
        #expect(node(size: 0, isProtected: true)
            .tooltipDetail() == String(localized: "System protected"))
    }

    @Test func protectedSizedKeepsNumberAndFlag() {
        let detail = node(size: 4096, isProtected: true).tooltipDetail()
        #expect(detail == formatBytes(4096) + " \u{00b7} " + String(localized: "System protected"))
    }
}

@Suite struct ByteFormatTests {
    // The formatter is locale aware, so pin behavior instead of exact strings:
    // zero renders words, a KB value renders without unit for a plain number.
    @Test func formatBytesMatchesByteCountFormatter() {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        #expect(formatBytes(0) == formatter.string(fromByteCount: 0))
        #expect(formatBytes(1024) == formatter.string(fromByteCount: 1024))
        #expect(formatBytes(5_000_000_000) == formatter.string(fromByteCount: 5_000_000_000))
    }
}

