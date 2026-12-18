//
//  DevEnvProcessTests.swift
//  DevEnvProcess is the real-CLI runner behind the scripted environment:
//  these tests hit the nil-return paths (missing binary, failing exit,
//  timeout) and the size-string parser directly.
//

import XCTest
@testable import VMContainerCoverage

final class DevEnvProcessTests: XCTestCase {
    var dir = ""

    override func setUp() {
        super.setUp()
        dir = NSTemporaryDirectory() + "/vmcov-devenv-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
        super.tearDown()
    }

    // MARK: - run

    func testRunMissingBinaryReturnsNil() {
        XCTAssertNil(DevEnvProcess.run("\(dir)/definitely-missing-binary", ["--version"]))
    }

    func testRunSucceedingBinaryReturnsOutput() {
        let out = DevEnvProcess.run("/usr/bin/true", [])
        XCTAssertEqual(out, "")
    }

    func testRunFailingBinaryReturnsNil() {
        XCTAssertNil(DevEnvProcess.run("/usr/bin/false", []))
    }

    func testRunEchoesOutput() {
        let out = DevEnvProcess.run("/bin/echo", ["hello-vmcov"])
        XCTAssertEqual(out, "hello-vmcov\n")
    }

    func testRunUnlaunchablePathReturnsNil() {
        // A directory passes the fileExists gate but cannot be executed.
        XCTAssertNil(DevEnvProcess.run(dir, []))
    }

    func testRunTimeoutKillsHangingBinary() {
        // `sleep` runs past the short timeout, so run() terminates it and
        // returns nil instead of blocking the suite.
        XCTAssertNil(DevEnvProcess.run("/bin/sleep", ["30"], timeout: 0.2))
    }

    // MARK: - which

    func testWhichBuiltInToolFound() {
        XCTAssertEqual(DevEnvProcess.which("echo"), "/bin/echo")
    }

    func testWhichMissingToolReturnsNil() {
        XCTAssertNil(DevEnvProcess.which("definitely-not-a-real-command-xyz"))
    }

    func testWhichFallsBackToShellLookup() {
        // Not in any candidate root, but /usr/bin/which resolves it.
        XCTAssertEqual(DevEnvProcess.which("netstat"), "/usr/sbin/netstat")
    }

    // MARK: - parseSizeString

    func testParseSizeStringPlainBytes() {
        XCTAssertEqual(DevEnvProcess.parseSizeString("0B"), 0)
        XCTAssertEqual(DevEnvProcess.parseSizeString("13.6MB"), 13_600_000)
        XCTAssertEqual(DevEnvProcess.parseSizeString("1.24GB"), 1_240_000_000)
    }

    func testParseSizeStringRejectsGarbage() {
        XCTAssertNil(DevEnvProcess.parseSizeString(""))
        XCTAssertNil(DevEnvProcess.parseSizeString("N/A"))
        XCTAssertNil(DevEnvProcess.parseSizeString("MB"))
        XCTAssertNil(DevEnvProcess.parseSizeString("5XB"))
    }

    func testParseSizeStringUnits() {
        XCTAssertEqual(DevEnvProcess.parseSizeString("42"), 42)
        XCTAssertEqual(DevEnvProcess.parseSizeString("42 B"), 42)
        XCTAssertEqual(DevEnvProcess.parseSizeString("1KB"), 1_000)
        XCTAssertEqual(DevEnvProcess.parseSizeString("1TB"), 1_000_000_000_000)
        XCTAssertEqual(DevEnvProcess.parseSizeString(" 13.6MB "), 13_600_000)
    }
}