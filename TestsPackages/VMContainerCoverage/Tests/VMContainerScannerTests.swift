//
//  VMContainerScannerTests.swift
//  Drives every scanner branch through scanStreaming and runScan with a
//  scripted environment and temp-dir fixtures; no real CLI needs to be
//  installed. Each test scripts exactly one tool's world so unrelated
//  scanners stay silent.
//

import XCTest
@testable import VMContainerCoverage

final class VMContainerScannerTests: XCTestCase {
    var home = ""

    override func setUp() {
        super.setUp()
        home = NSTemporaryDirectory() + "/vmcov-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: home)
        super.tearDown()
    }

    /// locate answers from a dictionary; run answers from "path|first-arg"
    /// keys; fileExists consults the real filesystem so fixtures count.
    struct ScriptedEnv {
        var located: [String: String] = [:]
        var outputs: [String: String] = [:]
        var appExists: Bool = false
        let home: String

        var env: VMRuntimeProcessEnvironment {
            VMRuntimeProcessEnvironment(
                home: { self.home },
                locate: { self.located[$0] },
                run: { path, arguments, _ in
                    self.outputs["\(path)|\(arguments.first ?? "")"]
                },
                fileExists: { path in
                    // Absolute app-bundle probes; everything else hits the
                    // fixture tree so the scanners see real files.
                    path == "/Applications/Docker.app" ? self.appExists
                        : FileManager.default.fileExists(atPath: path)
                }
            )
        }
    }

    func mkdir(_ path: String) {
        try? FileManager.default.createDirectory(atPath: "\(home)/\(path)", withIntermediateDirectories: true)
    }

    func mkfile(_ path: String, bytes: Int) {
        mkdir((path as NSString).deletingLastPathComponent)
        FileManager.default.createFile(atPath: "\(home)/\(path)", contents: Data(repeating: 0xAB, count: bytes))
    }

    // MARK: - Streaming shell

    func testToolKeysCoverAllRuntimes() {
        XCTAssertEqual(
            VMContainerScanner.toolKeys,
            ["Docker", "Docker Desktop", "Colima", "Lima", "OrbStack", "UTM", "minikube"]
        )
    }

    func testEmptyMachineStreamsAllToolsThenCompletes() {
        let script = ScriptedEnv(home: home)
        let allReported = expectation(description: "all seven tools report")
        let completed = expectation(description: "scan completes")

        var reported: Set<String> = []
        VMContainerScanner.scanStreaming(
            onResult: { tool, _ in
                reported.insert(tool)
                if reported.count == VMContainerScanner.toolKeys.count { allReported.fulfill() }
            },
            onComplete: { completed.fulfill() },
            environment: script.env
        )
        wait(for: [allReported, completed], timeout: 5)
    }

    func testRunScanUnknownToolReturnsEmpty() {
        let script = ScriptedEnv(home: home)
        XCTAssertTrue(VMContainerScanner.runScan(tool: "NotExist", home: home, env: script.env).isEmpty)
    }

    // MARK: - Docker

    func testDockerAbsentReturnsNoGroup() {
        let script = ScriptedEnv(home: home)
        XCTAssertTrue(VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env).isEmpty)
    }

    func testDockerDaemonDownShowsNoteGroup() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/opt/homebrew/bin/docker"
        // context show works but system df fails: daemon not running.
        script.outputs["/opt/homebrew/bin/docker|context"] = "default\n"

        let groups = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].note, "daemon not running or not installed")
        XCTAssertEqual(groups[0].backend, "Docker")
        XCTAssertTrue(groups[0].items.isEmpty)
    }

    func testDockerBackendDetectionAndRunningContainers() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/opt/homebrew/bin/docker"
        script.outputs["/opt/homebrew/bin/docker|context"] = "colima\n"
        script.outputs["/opt/homebrew/bin/docker|system"] = """
        {"Images":[{"Repository":"nginx","Tag":"latest","ID":"sha256:abcdef1234567890","Size":"13.6MB"}],
         "Containers":[{"Names":"/web","Image":"nginx:latest","Size":"1.5GB"}],
         "Volumes":[{"Name":"data","Size":"2.20GB"}],
         "BuildCache":[{"ID":"cache1","Size":"100KB"}]}
        """
        script.outputs["/opt/homebrew/bin/docker|ps"] = "web\n"

        let groups = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].backend, "colima")
        XCTAssertNil(groups[0].note)
        XCTAssertEqual(groups.count, 1)

        let items = groups[0].items
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items[0].kind, .images)
        XCTAssertEqual(items[0].name, "nginx:latest")
        XCTAssertEqual(items[0].sizeBytes, 13_600_000)
        XCTAssertEqual(items[0].deleteCommand, ["/opt/homebrew/bin/docker", "rmi", "nginx:latest"])

        XCTAssertEqual(items[1].kind, .containers)
        XCTAssertEqual(items[1].name, "web")
        XCTAssertTrue(items[1].isRunning)
        XCTAssertEqual(items[1].stopCommand, ["/opt/homebrew/bin/docker", "stop", "web"])
        // deleteCommand uses raw Names for rm -f
        XCTAssertEqual(items[1].deleteCommand, ["/opt/homebrew/bin/docker", "rm", "-f", "/web"])

        XCTAssertEqual(items[2].kind, .volumes)
        XCTAssertEqual(items[2].name, "data")
        XCTAssertEqual(items[2].sizeBytes, 2_200_000_000)

        XCTAssertEqual(items[3].kind, .buildCache)
        XCTAssertEqual(items[3].name, "cache1")
    }

    func testDockerBackendOrbStackRancherAndDefaults() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/local/bin/docker"
        script.outputs["/usr/local/bin/docker|context"] = "orbstack\n"
        let groups = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)
        XCTAssertEqual(groups[0].backend, "OrbStack")

        script.outputs["/usr/local/bin/docker|context"] = "rancher-desktop\n"
        XCTAssertEqual(VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].backend, "Rancher Desktop")

        // context command fails: backend stays "Docker"
        script.outputs["/usr/local/bin/docker|context"] = nil
        XCTAssertEqual(VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].backend, "Docker")
    }

    func testDockerEmptyContentNote() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        script.outputs["/usr/bin/docker|system"] = """
        {"Images":[],"Containers":[],"Volumes":[],"BuildCache":[]}
        """

        let groups = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)
        XCTAssertEqual(groups[0].items.count, 0)
        XCTAssertEqual(groups[0].note, "no docker content on this machine")
    }

    func testDockerNetworksListedZeroSizeBuiltinNotRemovable() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/opt/homebrew/bin/docker"
        script.outputs["/opt/homebrew/bin/docker|system"] = """
        {"Images":[],"Containers":[],"Volumes":[],"BuildCache":[]}
        """
        script.outputs["/opt/homebrew/bin/docker|network"] = """
        bridge\tbridge
        host\thost
        none\tnull
        app-net\tbridge
        """

        let items = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].items
        XCTAssertEqual(items.count, 4)
        XCTAssertTrue(items.allSatisfy { $0.kind == .networks })
        XCTAssertTrue(items.allSatisfy { $0.sizeBytes == 0 })

        // Builtin networks survive a reset, user-defined ones do not.
        for item in items where ["bridge", "host", "none"].contains(item.name) {
            XCTAssertNil(item.deleteCommand)
        }
        let userNet = items.first { $0.name == "app-net" }
        XCTAssertEqual(userNet?.deleteCommand, ["/opt/homebrew/bin/docker", "network", "rm", "app-net"])
        XCTAssertEqual(userNet?.detail, "bridge")
    }

    func testDockerNetworksEmptyLinesSkipped() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        script.outputs["/usr/bin/docker|system"] = """
        {"Images":[],"Containers":[],"Volumes":[],"BuildCache":[]}
        """
        // Blank and whitespace-only lines produce no network rows.
        script.outputs["/usr/bin/docker|network"] = """
        app-net\tbridge
        \n        
        other\tbridge
        """

        let items = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].items
        XCTAssertEqual(items.map(\.name), ["app-net", "other"])
    }

    func testDockerNetworksMissingDriverColumnFallsBack() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        script.outputs["/usr/bin/docker|system"] = """
        {"Images":[],"Containers":[],"Volumes":[],"BuildCache":[]}
        """
        // No tab-separated driver: name only, no detail.
        script.outputs["/usr/bin/docker|network"] = "app-net\n"

        let items = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].name, "app-net")
        XCTAssertNil(items[0].detail)
    }

    func testDockerNetworksCommandFailureAddsNoNetworkRows() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        script.outputs["/usr/bin/docker|system"] = """
        {"Images":[],"Containers":[],"Volumes":[],"BuildCache":[]}
        """
        // network ls not scripted: run returns nil, networks stay absent.

        let items = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].items
        XCTAssertTrue(items.isEmpty)
    }

    func testDockerMissingFieldsFallBack() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        // Every field nil, ps missing, sizes unparsable.
        script.outputs["/usr/bin/docker|system"] = """
        {"Images":[{"Repository":null,"Tag":null,"ID":null,"Size":null}],
         "Containers":[{"Names":null,"Image":null,"Size":"N/A"}],
         "Volumes":[{"Name":null,"Size":null}],
         "BuildCache":[{"ID":null,"Size":null}]}
        """

        let items = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].items
        XCTAssertEqual(items[0].name, "<none>:<none>")
        XCTAssertEqual(items[0].sizeBytes, 0)
        XCTAssertEqual(items[1].name, "container")
        XCTAssertFalse(items[1].isRunning)
        XCTAssertNil(items[1].stopCommand)
        XCTAssertEqual(items[2].name, "volume")
        XCTAssertEqual(items[3].name, "build cache")
    }

    func testDockerAllSectionsNullProduceEmptyGroup() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        // Section arrays null: every ?? [] default arm runs, no items.
        script.outputs["/usr/bin/docker|system"] = """
        {"Images":null,"Containers":null,"Volumes":null,"BuildCache":null}
        """

        let groups = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(groups[0].items.isEmpty)
        XCTAssertEqual(groups[0].note, "no docker content on this machine")
    }

    func testDockerContainerNullSizeParsesAsZero() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        script.outputs["/usr/bin/docker|system"] = """
        {"Containers":[{"Names":"c1","Image":"ubuntu","Size":null}]}
        """

        let items = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].items
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].sizeBytes, 0)
    }

    func testDockerUnparsableJSONShowsNoteGroup() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        script.outputs["/usr/bin/docker|system"] = "not json at all"

        let groups = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].note, "daemon not running or not installed")
    }

    func testDockerMissingPSOutputLeavesContainerStopped() {
        var script = ScriptedEnv(home: home)
        script.located["docker"] = "/usr/bin/docker"
        script.outputs["/usr/bin/docker|system"] = """
        {"Images":[],"Containers":[{"Names":"idle","Image":"nginx","Size":"1B"}],"Volumes":[],"BuildCache":[]}
        """

        let items = VMContainerScanner.runScan(tool: "Docker", home: home, env: script.env)[0].items
        XCTAssertFalse(items[0].isRunning)
        XCTAssertNil(items[0].stopCommand)
    }

    // MARK: - Docker Desktop

    func testDockerDesktopAbsentReturnsNoGroup() {
        let script = ScriptedEnv(home: home)
        XCTAssertNil(VMContainerScanner.runScan(tool: "Docker Desktop", home: home, env: script.env).first)
    }

    func testDockerDesktopDiskWithAppRunning() {
        mkfile("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", bytes: 4096)
        var script = ScriptedEnv(home: home)
        script.appExists = true
        script.outputs["/usr/bin/pgrep|-x"] = "1234\n"

        let groups = VMContainerScanner.runScan(tool: "Docker Desktop", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].backend, "Docker.app VM")
        XCTAssertEqual(groups[0].items.count, 1)
        XCTAssertTrue(groups[0].items[0].isRunning)
        XCTAssertEqual(
            groups[0].items[0].stopCommand,
            ["/usr/bin/osascript", "-e", "tell application id \"com.docker.docker\" to quit"]
        )
    }

    func testDockerDesktopDiskStoppedViaSqshNoApp() {
        mkfile("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", bytes: 4096)
        mkfile("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw.sqsh", bytes: 1)
        let script = ScriptedEnv(home: home)

        let groups = VMContainerScanner.runScan(tool: "Docker Desktop", home: home, env: script.env)
        XCTAssertEqual(groups[0].backend, "Docker.app removed, disk left behind")
        XCTAssertTrue(groups[0].items[0].isRunning)
    }

    func testDockerDesktopDiskStoppedNoApp() {
        mkfile("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", bytes: 4096)
        let script = ScriptedEnv(home: home)

        let groups = VMContainerScanner.runScan(tool: "Docker Desktop", home: home, env: script.env)
        XCTAssertEqual(groups[0].backend, "Docker.app removed, disk left behind")
        XCTAssertFalse(groups[0].items[0].isRunning)
        XCTAssertNil(groups[0].items[0].stopCommand)
    }

    // MARK: - Colima

    func testColimaHomeAbsentOrCLIMissingReturnsNoGroup() {
        let script = ScriptedEnv(home: home)
        XCTAssertTrue(VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env).isEmpty)

        mkdir(".colima")
        XCTAssertTrue(VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env).isEmpty)
    }

    func testColimaListFailsFallsBackToFilesystem() {
        mkdir(".colima")
        mkfile(".colima/_lima/main/disk", bytes: 4096)
        var script = ScriptedEnv(home: home)
        script.located["colima"] = "/opt/homebrew/bin/colima"

        // list --json fails: filesystem fallback lists profile dirs.
        let groups = VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].tool, "Colima")
        XCTAssertEqual(groups[0].items.map(\.name), ["main"])
        XCTAssertEqual(groups[0].items[0].detail, "stopped (CLI unavailable)")
        XCTAssertEqual(groups[0].items[0].hostPath, "\(home)/.colima/_lima/main/disk")
    }

    func testColimaRunningInstanceWithFixedDisk() {
        mkdir(".colima")
        // colima 0.5+: every profile shares the fixed _lima/colima dir.
        mkfile(".colima/_lima/colima/disk", bytes: 4096)
        var script = ScriptedEnv(home: home)
        script.located["colima"] = "/opt/homebrew/bin/colima"
        script.outputs["/opt/homebrew/bin/colima|list"] = """
        {"name":"colima-main","status":"Running","arch":"aarch64","runtime":"docker","disk":107374182400,"memory":8589934592}
        """

        let groups = VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.count, 1)
        XCTAssertEqual(groups[0].items[0].name, "colima-main")
        XCTAssertEqual(groups[0].items[0].detail, "Running (docker)")
        XCTAssertTrue(groups[0].items[0].isRunning)
        XCTAssertEqual(groups[0].items[0].stopCommand, ["/opt/homebrew/bin/colima", "stop", "colima-main"])
        XCTAssertEqual(groups[0].items[0].provisionedBytes, 107_374_182_400)
        XCTAssertEqual(groups[0].items[0].hostPath, "\(home)/.colima/_lima/colima/disk")
        XCTAssertNil(groups[0].note)
    }

    func testColimaProfileDiskPathWhenFixedMissing() {
        mkdir(".colima")
        // Fork layout: profile-named disk under _lima.
        mkfile(".colima/_lima/edge/disk", bytes: 4096)
        var script = ScriptedEnv(home: home)
        script.located["colima"] = "/opt/homebrew/bin/colima"
        script.outputs["/opt/homebrew/bin/colima|list"] = """
        {"name":"edge","status":"stopped","arch":null,"runtime":null,"disk":null}
        """

        let items = VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env)[0].items
        XCTAssertEqual(items[0].hostPath, "\(home)/.colima/_lima/edge/disk")
        XCTAssertEqual(items[0].detail, "stopped ")
        XCTAssertFalse(items[0].isRunning)
        XCTAssertNil(items[0].stopCommand)
    }

    func testColimaBadJSONLineSkippedAndEmptyListNote() {
        mkdir(".colima")
        var script = ScriptedEnv(home: home)
        script.located["colima"] = "/opt/homebrew/bin/colima"
        script.outputs["/opt/homebrew/bin/colima|list"] = "garbage\n{\"name\":\"ok\",\"status\":\"stopped\"}\n"

        let groups = VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env)
        XCTAssertEqual(groups[0].items.map(\.name), ["ok"])

        script.outputs["/opt/homebrew/bin/colima|list"] = ""
        XCTAssertEqual(VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env)[0].note, "no instances")
    }

    // MARK: - Lima

    func testColimaNullNameAndStatusFallBack() {
        mkdir(".colima")
        var script = ScriptedEnv(home: home)
        script.located["colima"] = "/opt/homebrew/bin/colima"
        script.outputs["/opt/homebrew/bin/colima|list"] = """
        {"name":null,"status":null,"runtime":null,"disk":null}
        """

        let items = VMContainerScanner.runScan(tool: "Colima", home: home, env: script.env)[0].items
        XCTAssertEqual(items.map(\.name), ["colima"])
        XCTAssertEqual(items[0].detail, "unknown ")
        XCTAssertFalse(items[0].isRunning)
        XCTAssertNil(items[0].stopCommand)
    }

    func testLimaHomeAbsentOrCLIMissingReturnsNoGroup() {
        let script = ScriptedEnv(home: home)
        XCTAssertTrue(VMContainerScanner.runScan(tool: "Lima", home: home, env: script.env).isEmpty)

        mkdir(".lima")
        XCTAssertTrue(VMContainerScanner.runScan(tool: "Lima", home: home, env: script.env).isEmpty)
    }

    func testLimaListFailsFallsBackToFilesystem() {
        mkfile(".lima/default/disk", bytes: 4096)
        // Hidden dirs must be skipped by the fallback.
        mkdir(".lima/_config")
        var script = ScriptedEnv(home: home)
        script.located["limactl"] = "/opt/homebrew/bin/limactl"

        let groups = VMContainerScanner.runScan(tool: "Lima", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.map(\.name), ["default"])
        XCTAssertEqual(groups[0].items[0].detail, "stopped (CLI unavailable)")
        XCTAssertEqual(groups[0].items[0].hostPath, "\(home)/.lima/default/disk")
    }

    func testLimaRunningInstanceUsesDirField() {
        mkdir(".lima")
        mkfile(".lima/external/disk", bytes: 4096)
        var script = ScriptedEnv(home: home)
        script.located["limactl"] = "/opt/homebrew/bin/limactl"
        script.outputs["/opt/homebrew/bin/limactl|list"] = """
        {"name":"build","status":"Running","dir":"\(home)/.lima/external","vmType":"vz","disk":53687091200}
        {"name":"local","status":"stopped","dir":null,"vmType":null,"disk":null}
        """

        let groups = VMContainerScanner.runScan(tool: "Lima", home: home, env: script.env)
        XCTAssertEqual(groups[0].items.count, 2)
        XCTAssertEqual(groups[0].items[0].name, "build")
        XCTAssertTrue(groups[0].items[0].isRunning)
        XCTAssertEqual(groups[0].items[0].stopCommand, ["/opt/homebrew/bin/limactl", "stop", "build"])
        XCTAssertEqual(groups[0].items[0].hostPath, "\(home)/.lima/external/disk")
        XCTAssertEqual(groups[0].items[0].detail, "Running (vz)")

        XCTAssertEqual(groups[0].items[1].name, "local")
        XCTAssertFalse(groups[0].items[1].isRunning)
        XCTAssertEqual(groups[0].items[1].hostPath, "\(home)/.lima/local/disk")
        XCTAssertEqual(groups[0].items[1].detail, "stopped ")
        XCTAssertNil(groups[0].note)
    }

    func testLimaBadJSONLineSkippedAndEmptyNote() {
        mkdir(".lima")
        var script = ScriptedEnv(home: home)
        script.located["limactl"] = "/opt/homebrew/bin/limactl"
        script.outputs["/opt/homebrew/bin/limactl|list"] = "bad\n{\"name\":\"good\",\"status\":\"stopped\"}\n"

        XCTAssertEqual(VMContainerScanner.runScan(tool: "Lima", home: home, env: script.env)[0].items.map(\.name), ["good"])

        script.outputs["/opt/homebrew/bin/limactl|list"] = ""
        XCTAssertEqual(VMContainerScanner.runScan(tool: "Lima", home: home, env: script.env)[0].note, "no instances")
    }

    // MARK: - OrbStack

    func testOrbStackHomeAbsentReturnsNoGroup() {
        let script = ScriptedEnv(home: home)
        XCTAssertTrue(VMContainerScanner.runScan(tool: "OrbStack", home: home, env: script.env).isEmpty)
    }

    func testOrbStackMachinesListed() {
        mkdir(".orbstack")
        var script = ScriptedEnv(home: home)
        script.located["orbctl"] = "/Users/x/.orbstack/bin/orbctl"
        script.outputs["/Users/x/.orbstack/bin/orbctl|list"] = "main\n\nedge\n"

        let groups = VMContainerScanner.runScan(tool: "OrbStack", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.map(\.name), ["main", "edge"])
        XCTAssertEqual(groups[0].items[0].deleteCommand, ["/Users/x/.orbstack/bin/orbctl", "delete", "-f", "main"])
        XCTAssertEqual(groups[0].items[0].stopCommand, ["/Users/x/.orbstack/bin/orbctl", "stop", "main"])
        XCTAssertNil(groups[0].note)
    }

    func testOrbStackEmptyListNote() {
        mkdir(".orbstack")
        var script = ScriptedEnv(home: home)
        script.located["orbctl"] = "/Users/x/.orbstack/bin/orbctl"
        script.outputs["/Users/x/.orbstack/bin/orbctl|list"] = "\n\n"

        let groups = VMContainerScanner.runScan(tool: "OrbStack", home: home, env: script.env)
        XCTAssertEqual(groups[0].note, "no machines")
        XCTAssertTrue(groups[0].items.isEmpty)
    }

    func testOrbStackCLIMissingNote() {
        mkdir(".orbstack")
        let script = ScriptedEnv(home: home)

        let groups = VMContainerScanner.runScan(tool: "OrbStack", home: home, env: script.env)
        XCTAssertEqual(groups[0].note, "run OrbStack to list machines")
    }

    func testOrbStackCommandFailsNote() {
        mkdir(".orbstack")
        var script = ScriptedEnv(home: home)
        script.located["orbctl"] = "/Users/x/.orbstack/bin/orbctl"
        // list present but run returns nil for it: note branch still runs.
        script.outputs["/Users/x/.orbstack/bin/orbctl|list"] = nil

        XCTAssertEqual(VMContainerScanner.runScan(tool: "OrbStack", home: home, env: script.env)[0].note, "run OrbStack to list machines")
    }

    // MARK: - UTM

    func testUTMDocumentsAbsentReturnsNoGroup() {
        let script = ScriptedEnv(home: home)
        XCTAssertTrue(VMContainerScanner.runScan(tool: "UTM", home: home, env: script.env).isEmpty)
    }

    func testUTMBundlesListedWithSizes() {
        let docs = "Library/Containers/com.utmapp.UTM/Data/Documents"
        mkfile("\(docs)/macos.utm/config.plist", bytes: 200)
        mkfile("\(docs)/macos.utm/disk.img", bytes: 2048)
        mkfile("\(docs)/win11.utm/disk.img", bytes: 4096)
        // Non-bundle entries must be ignored.
        mkfile("\(docs)/notes.txt", bytes: 10)
        let script = ScriptedEnv(home: home)

        let groups = VMContainerScanner.runScan(tool: "UTM", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.map(\.name).sorted(), ["macos", "win11"])
        XCTAssertEqual(groups[0].items.first { $0.name == "macos" }?.sizeBytes, 2248)
        XCTAssertEqual(groups[0].items[0].deleteCommand, nil)
        XCTAssertNil(groups[0].note)
    }

    func testUTMEmptyDocumentsShowsNote() {
        mkdir("Library/Containers/com.utmapp.UTM/Data/Documents")
        let script = ScriptedEnv(home: home)

        let groups = VMContainerScanner.runScan(tool: "UTM", home: home, env: script.env)
        XCTAssertEqual(groups[0].note, "no VMs")
    }

    // MARK: - minikube

    func testMinikubeHomeAbsentOrCLIMissingReturnsNoGroup() {
        let script = ScriptedEnv(home: home)
        XCTAssertTrue(VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env).isEmpty)

        mkdir(".minikube")
        XCTAssertTrue(VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env).isEmpty)
    }

    func testMinikubeProfilesListed() {
        mkdir(".minikube")
        mkfile(".minikube/profiles/cluster1/config", bytes: 100)
        var script = ScriptedEnv(home: home)
        script.located["minikube"] = "/usr/local/bin/minikube"
        script.outputs["/usr/local/bin/minikube|profile"] = """
        {"valid":[{"Name":"cluster1","Status":"Running"}],"invalid":[{"Name":"broken","Status":"Corrupted"}]}
        """

        let groups = VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env)
        XCTAssertEqual(groups[0].items.count, 2)
        XCTAssertEqual(groups[0].items[0].name, "cluster1")
        XCTAssertTrue(groups[0].items[0].isRunning)
        XCTAssertEqual(groups[0].items[0].stopCommand, ["/usr/local/bin/minikube", "stop", "-p", "cluster1"])
        XCTAssertEqual(groups[0].items[0].hostPath, "\(home)/.minikube/profiles/cluster1")
        XCTAssertEqual(groups[0].items[1].name, "broken")
        XCTAssertFalse(groups[0].items[1].isRunning)
        XCTAssertNil(groups[0].note)
    }

    func testMinikubeListFailsCacheFallback() {
        mkdir(".minikube/cache")
        mkfile(".minikube/cache/iso/minikube.iso", bytes: 4096)
        var script = ScriptedEnv(home: home)
        script.located["minikube"] = "/usr/local/bin/minikube"
        // profile list fails (nil output): cache fallback path.

        let groups = VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env)
        XCTAssertEqual(groups[0].items.count, 1)
        XCTAssertEqual(groups[0].items[0].name, "image and ISO cache")
        XCTAssertEqual(groups[0].items[0].sizeBytes, 4096)
        XCTAssertEqual(groups[0].items[0].safety, .cache)
    }

    func testMinikubeBadJSONFallsToCache() {
        mkdir(".minikube/cache")
        mkfile(".minikube/cache/img.img", bytes: 2048)
        var script = ScriptedEnv(home: home)
        script.located["minikube"] = "/usr/local/bin/minikube"
        script.outputs["/usr/local/bin/minikube|profile"] = "not json"

        let items = VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env)[0].items
        XCTAssertEqual(items.map(\.name), ["image and ISO cache"])
        XCTAssertEqual(items[0].sizeBytes, 2048)
    }

    func testMinikubeEmptyWorldShowsNote() {
        mkdir(".minikube")
        var script = ScriptedEnv(home: home)
        script.located["minikube"] = "/usr/local/bin/minikube"
        script.outputs["/usr/local/bin/minikube|profile"] = "{\"valid\":[],\"invalid\":null}"

        let groups = VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env)
        XCTAssertTrue(groups[0].items.isEmpty)
        XCTAssertEqual(groups[0].note, "no profiles")
    }

    func testMinikubeNullProfileFields() {
        mkdir(".minikube")
        var script = ScriptedEnv(home: home)
        script.located["minikube"] = "/usr/local/bin/minikube"
        script.outputs["/usr/local/bin/minikube|profile"] = "{\"valid\":[{\"Name\":null,\"Status\":null}],\"invalid\":null}"

        let items = VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env)[0].items
        XCTAssertEqual(items[0].name, "minikube")
        XCTAssertNil(items[0].detail)
        XCTAssertFalse(items[0].isRunning)
    }

    func testLimaNullNameAndStatusFallBack() {
        mkdir(".lima")
        var script = ScriptedEnv(home: home)
        script.located["limactl"] = "/opt/homebrew/bin/limactl"
        script.outputs["/opt/homebrew/bin/limactl|list"] = """
        {"name":null,"status":null,"dir":null,"vmType":null,"disk":null}
        """

        let items = VMContainerScanner.runScan(tool: "Lima", home: home, env: script.env)[0].items
        XCTAssertEqual(items.map(\.name), ["lima"])
        XCTAssertEqual(items[0].detail, "unknown ")
        XCTAssertNil(items[0].stopCommand)
        XCTAssertEqual(items[0].hostPath, "\(home)/.lima/lima/disk")
    }

    func testOrbStackWhitespaceOnlyLinesAreSkipped() {
        mkdir(".orbstack")
        var script = ScriptedEnv(home: home)
        script.located["orbctl"] = "/Users/x/.orbstack/bin/orbctl"
        script.outputs["/Users/x/.orbstack/bin/orbctl|list"] = "main\n   \n\tedge\n\t\t\n"

        let items = VMContainerScanner.runScan(tool: "OrbStack", home: home, env: script.env)[0].items
        XCTAssertEqual(items.map(\.name), ["main", "edge"])
    }

    func testMinikubeProfilesOnlyInvalidListed() {
        mkdir(".minikube")
        var script = ScriptedEnv(home: home)
        script.located["minikube"] = "/usr/local/bin/minikube"
        script.outputs["/usr/local/bin/minikube|profile"] = """
        {"valid":null,"invalid":[{"Name":"broken","Status":"Does Not Exist"}]}
        """

        let groups = VMContainerScanner.runScan(tool: "minikube", home: home, env: script.env)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.map(\.name), ["broken"])
        XCTAssertEqual(groups[0].items[0].detail, "Does Not Exist")
        XCTAssertEqual(groups[0].items[0].hostPath, "\(home)/.minikube/profiles/broken")
    }

    // MARK: - Identity and live environment

    func testSectionIDsMatchRawValues() {
        XCTAssertEqual(
            VMContainerGroup.Section.allCases.map(\.id),
            ["Images", "Containers", "Volumes", "Networks", "Build Cache", "VMs"]
        )
    }

    func testExplicitInitsAssignDistinctUUIDs() {
        let item = VMContainerGroup.Item(
            kind: .machines, name: "n", detail: nil, sizeBytes: 1,
            provisionedBytes: nil, isRunning: false, safety: .cache,
            tool: "t", deleteCommand: nil, stopCommand: nil, hostPath: nil
        )
        let group = VMContainerGroup(tool: "t", toolIcon: "i", backend: "b", items: [item], note: nil)
        XCTAssertNotEqual(item.id, group.id)
    }

    func testLiveEnvironmentClosuresWork() {
        _ = VMRuntimeProcessEnvironment.live.home()
        _ = VMRuntimeProcessEnvironment.live.locate("definitely-not-a-real-command-xyz")
        _ = VMRuntimeProcessEnvironment.live.run("/usr/bin/true", [], 5)
        XCTAssertTrue(VMRuntimeProcessEnvironment.live.fileExists("/tmp"))
    }
}
