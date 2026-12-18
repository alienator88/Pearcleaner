//
//  VMContainerHelperTests.swift
//  Direct calls into the scanner's size helpers and explicit-initializer
//  construction paths, which the scripted-environment scanner tests never
//  hit on their own.
//

import XCTest
@testable import VMContainerCoverage

final class VMContainerHelperTests: XCTestCase {
    var dir = ""

    override func setUp() {
        super.setUp()
        dir = NSTemporaryDirectory() + "/vmcov-helpers-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
        super.tearDown()
    }

    // MARK: - fileSize (stat-based)

    func testFileSizeMissingPathReturnsZero() {
        XCTAssertEqual(VMContainerScanner.fileSize(at: "\(dir)/nope.bin"), 0)
    }

    func testFileSizeReadsLogicalSize() {
        let path = "\(dir)/data.bin"
        FileManager.default.createFile(atPath: path, contents: Data(repeating: 0xAB, count: 4096))
        XCTAssertEqual(VMContainerScanner.fileSize(at: path), 4096)
    }

    // MARK: - sparseFileSize (st_blocks first, fileSize fallback)

    func testSparseFileSizeAllocatedFileCountsBlocks() {
        let path = "\(dir)/disk.raw"
        FileManager.default.createFile(atPath: path, contents: Data(repeating: 0x00, count: 1_000_000))
        // APFS rounds allocation up past the logical size, so the exact value
        // is whatever st_blocks*512 reports for this file.
        var st = stat()
        XCTAssertEqual(stat(path, &st), 0)
        XCTAssertEqual(VMContainerScanner.sparseFileSize(at: path), Int64(st.st_blocks) * 512)
        XCTAssertGreaterThan(VMContainerScanner.sparseFileSize(at: path), 0)
    }

    func testSparseFileSizeEmptyFileFallsBackToFileSize() {
        let path = "\(dir)/empty.raw"
        FileManager.default.createFile(atPath: path, contents: Data())
        // st_blocks == 0 takes the fileSize branch, which returns st_size == 0.
        XCTAssertEqual(VMContainerScanner.sparseFileSize(at: path), 0)
    }

    func testSparseFileSizeMissingPathReturnsZero() {
        XCTAssertEqual(VMContainerScanner.sparseFileSize(at: "\(dir)/nope.raw"), 0)
    }

    // MARK: - directorySize

    func testDirectorySizeMissingPathReturnsZero() {
        XCTAssertEqual(VMContainerScanner.directorySize(at: "\(dir)/nope-dir"), 0)
    }

    func testDirectorySizeSumsFilesAndSkipsHidden() {
        mkfile("bundle/images.qcow2", bytes: 300)
        mkfile("bundle/disk.img", bytes: 200)
        mkfile("bundle/.hidden", bytes: 999)
        mkdir("bundle/subdir")
        XCTAssertEqual(VMContainerScanner.directorySize(at: "\(dir)/bundle"), 500)
    }

    // MARK: - Explicit initializers keep default UUID behavior

    func testGroupAndItemInitsAssignUUIDs() {
        let group = VMContainerGroup(
            tool: "Tool",
            toolIcon: "icon",
            backend: "backend",
            items: [],
            note: nil
        )
        XCTAssertFalse(group.id.uuidString.isEmpty)

        let item = VMContainerGroup.Item(
            kind: .machines,
            name: "vm",
            detail: nil,
            sizeBytes: 10,
            provisionedBytes: nil,
            isRunning: false,
            safety: .destructive,
            tool: "Tool",
            deleteCommand: nil,
            stopCommand: nil,
            hostPath: nil
        )
        XCTAssertFalse(item.id.uuidString.isEmpty)
        XCTAssertEqual(item.badge, "vm")

        let item2 = VMContainerGroup.Item(
            kind: .images,
            name: "img",
            detail: nil,
            sizeBytes: 0,
            provisionedBytes: nil,
            isRunning: false,
            safety: .cache,
            tool: "Tool",
            deleteCommand: nil,
            stopCommand: nil,
            hostPath: nil
        )
        XCTAssertNotEqual(group.id, VMContainerGroup(
            tool: "Tool",
            toolIcon: "icon",
            backend: "backend",
            items: [item2],
            note: nil
        ).id)
    }

    // MARK: - Fixture helpers

    func mkfile(_ path: String, bytes: Int) {
        mkdir((path as NSString).deletingLastPathComponent)
        FileManager.default.createFile(atPath: "\(dir)/\(path)", contents: Data(repeating: 0xAB, count: bytes))
    }

    func mkdir(_ path: String) {
        try? FileManager.default.createDirectory(atPath: "\(dir)/\(path)", withIntermediateDirectories: true)
    }
}