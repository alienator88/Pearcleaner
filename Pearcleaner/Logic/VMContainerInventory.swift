//
//  VMContainerInventory.swift
//  Pearcleaner
//
//  Lists VM and container runtime disk artifacts with real item names and
//  sizes: docker images/containers/volumes, colima and lima VMs, OrbStack
//  machines, UTM bundles, minikube profiles. Each tool is scanned in
//  parallel and reported as soon as it returns, so a slow daemon delays
//  only its own section. Read-only; cleanup is offered through each tool's
//  own CLI after confirmation in the UI.
//

import Foundation

struct VMContainerGroup: Identifiable {
    enum Section: String, CaseIterable, Identifiable {
        case images = "Images"
        case containers = "Containers"
        case volumes = "Volumes"
        case networks = "Networks"
        case buildCache = "Build Cache"
        case machines = "VMs"

        var id: String { rawValue }
    }

    let id: UUID
    let tool: String
    let toolIcon: String
    let backend: String
    let items: [Item]
    let note: String?

    init(
        tool: String,
        toolIcon: String,
        backend: String,
        items: [Item],
        note: String?
    ) {
        self.id = UUID()
        self.tool = tool
        self.toolIcon = toolIcon
        self.backend = backend
        self.items = items
        self.note = note
    }

    struct Item: Identifiable {
        enum Safety {
            case cache          // re-downloadable, no data loss
            case destructive    // user data inside, irreversible
        }

        let id: UUID
        let kind: Section
        let name: String
        let detail: String?
        let sizeBytes: Int64
        let provisionedBytes: Int64?
        let isRunning: Bool
        let safety: Safety
        let tool: String
        let deleteCommand: [String]?     // CLI path + args, nil = not supported
        let stopCommand: [String]?        // CLI to stop a running item, nil = not supported
        let hostPath: String?            // on-disk artifact backing this item

        init(
            kind: Section,
            name: String,
            detail: String?,
            sizeBytes: Int64,
            provisionedBytes: Int64?,
            isRunning: Bool,
            safety: Safety,
            tool: String,
            deleteCommand: [String]?,
            stopCommand: [String]?,
            hostPath: String?
        ) {
            self.id = UUID()
            self.kind = kind
            self.name = name
            self.detail = detail
            self.sizeBytes = sizeBytes
            self.provisionedBytes = provisionedBytes
            self.isRunning = isRunning
            self.safety = safety
            self.tool = tool
            self.deleteCommand = deleteCommand
            self.stopCommand = stopCommand
            self.hostPath = hostPath
        }

        var badge: String {
            switch kind {
            case .images: return "img"
            case .containers: return "ctr"
            case .volumes: return "vol"
            case .networks: return "net"
            case .buildCache: return "bld"
            case .machines: return "vm"
            }
        }
    }
}

/// Process and home-directory boundary the scanners run against. Production
/// uses real CLIs; tests inject scripted responses so every scanner branch
/// runs deterministically without the tools being installed.
struct VMRuntimeProcessEnvironment {
    let home: () -> String
    let locate: (String) -> String?
    let run: (_ path: String, _ arguments: [String], _ timeout: TimeInterval) -> String?
    let fileExists: (String) -> Bool

    /// The real machine: brew and app-bundle CLIs, the user's home directory.
    static let live = VMRuntimeProcessEnvironment(
        home: { NSHomeDirectory() },
        locate: { DevEnvProcess.which($0) },
        run: { DevEnvProcess.run($0, $1, timeout: $2) },
        fileExists: { FileManager.default.fileExists(atPath: $0) }
    )
}

enum VMContainerScanner {
    /// Tool keys the scanner reports; groups arrive keyed by these.
    static let toolKeys = ["Docker", "Docker Desktop", "Colima", "Lima", "OrbStack", "UTM", "minikube"]

    /// Dispatches one tool's scan. UTM is filesystem-only: no CLI lookup,
    /// bundles under the app container.
    static func runScan(
        tool: String,
        home: String,
        env: VMRuntimeProcessEnvironment
    ) -> [VMContainerGroup] {
        switch tool {
        case "Docker": return scanDocker(home: home, env: env)
        case "Docker Desktop": return scanDockerDesktop(home: home, env: env).map { [$0] } ?? []
        case "Colima": return scanColima(home: home, env: env)
        case "Lima": return scanLima(home: home, env: env)
        case "OrbStack": return scanOrbStack(home: home, env: env).map { [$0] } ?? []
        case "UTM": return scanUTM(home: home).map { [$0] } ?? []
        case "minikube": return scanMinikube(home: home, env: env).map { [$0] } ?? []
        default: return []
        }
    }

    /// Scans every runtime in parallel and reports each tool's groups as
    /// they arrive, so a slow daemon delays only its own section.
    static func scanStreaming(
        onResult: @escaping (String, [VMContainerGroup]) -> Void,
        onComplete: @escaping () -> Void,
        environment: VMRuntimeProcessEnvironment = .live
    ) {
        let home = environment.home()
        let workQueue = DispatchQueue.global(qos: .userInitiated)
        let scanGroup = DispatchGroup()

        for tool in toolKeys {
            scanGroup.enter()
            workQueue.async {
                let groups = runScan(tool: tool, home: home, env: environment)
                // Enqueued before leave, so main's FIFO order runs every
                // onResult before onComplete.
                DispatchQueue.main.async { onResult(tool, groups) }
                scanGroup.leave()
            }
        }

        scanGroup.notify(queue: .main) {
            onComplete()
        }
    }

    // MARK: - Docker (works against any backend: desktop, colima, orbstack, rancher)

    private struct DockerDfJSON: Decodable {
        struct ImageEntry: Decodable {
            let Repository: String?
            let Tag: String?
            let ID: String?
            let Size: String?
        }
        struct ContainerEntry: Decodable {
            let Names: String?
            let Image: String?
            let Size: String?
        }
        struct VolumeEntry: Decodable {
            let Name: String?
            let Size: String?
        }
        struct BuildCacheEntry: Decodable {
            let ID: String?
            let Size: String?
        }
        let Images: [ImageEntry]?
        let Containers: [ContainerEntry]?
        let Volumes: [VolumeEntry]?
        let BuildCache: [BuildCacheEntry]?
    }

    private static func scanDocker(home: String, env: VMRuntimeProcessEnvironment) -> [VMContainerGroup] {
        guard let docker = env.locate("docker") else { return [] }

        // Identify the backend from the active context so the header is honest
        // (a bare docker CLI usually fronts colima or orbstack, not Docker Desktop).
        var backend = "Docker"
        if let contextOut = env.run(docker, ["context", "show"], 5) {
            let ctx = contextOut.trimmingCharacters(in: .whitespacesAndNewlines)
            if ctx.contains("colima") { backend = "colima" }
            else if ctx.contains("orbstack") { backend = "OrbStack" }
            else if ctx.contains("rancher") { backend = "Rancher Desktop" }
        }

        guard let json = env.run(docker, ["system", "df", "-v", "--format", "json"], 15),
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(DockerDfJSON.self, from: data) else {
            return [VMContainerGroup(tool: "Docker", toolIcon: "cube.transparent", backend: backend, items: [], note: "daemon not running or not installed")]
        }

        var items: [VMContainerGroup.Item] = []

        // `system df` does not report container state; `docker ps` lists only
        // running containers, so a hit means the container is up.
        var runningContainers: Set<String> = []
        if let psOut = env.run(docker, ["ps", "--format", "{{.Names}}"], 10) {
            runningContainers = Set(psOut.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
        }

        for image in decoded.Images ?? [] {
            let name = [image.Repository ?? "<none>", image.Tag ?? "<none>"].joined(separator: ":")
            items.append(VMContainerGroup.Item(
                kind: .images,
                name: name,
                detail: image.ID.map { String($0.prefix(12)) },
                sizeBytes: DevEnvProcess.parseSizeString(image.Size ?? "") ?? 0,
                provisionedBytes: nil,
                isRunning: false,
                safety: .cache,
                tool: "docker",
                deleteCommand: [docker, "rmi", name],
                stopCommand: nil,
                hostPath: nil
            ))
        }

        for container in decoded.Containers ?? [] {
            let containerName = container.Names?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? "container"
            let isRunning = runningContainers.contains(containerName)
            items.append(VMContainerGroup.Item(
                kind: .containers,
                name: containerName,
                detail: container.Image,
                sizeBytes: DevEnvProcess.parseSizeString(container.Size ?? "") ?? 0,
                provisionedBytes: nil,
                isRunning: isRunning,
                safety: .destructive,
                tool: "docker",
                deleteCommand: [docker, "rm", "-f", container.Names ?? ""],
                stopCommand: isRunning ? [docker, "stop", containerName] : nil,
                hostPath: nil
            ))
        }

        for volume in decoded.Volumes ?? [] {
            items.append(VMContainerGroup.Item(
                kind: .volumes,
                name: volume.Name ?? "volume",
                detail: nil,
                sizeBytes: DevEnvProcess.parseSizeString(volume.Size ?? "") ?? 0,
                provisionedBytes: nil,
                isRunning: false,
                safety: .destructive,
                tool: "docker",
                deleteCommand: [docker, "volume", "rm", volume.Name ?? ""],
                stopCommand: nil,
                hostPath: nil
            ))
        }

        for cache in decoded.BuildCache ?? [] {
            items.append(VMContainerGroup.Item(
                kind: .buildCache,
                name: cache.ID ?? "build cache",
                detail: nil,
                sizeBytes: DevEnvProcess.parseSizeString(cache.Size ?? "") ?? 0,
                provisionedBytes: nil,
                isRunning: false,
                safety: .cache,
                tool: "docker",
                deleteCommand: [docker, "builder", "prune", "-f"],
                stopCommand: nil,
                hostPath: nil
            ))
        }

        // Networks hold no files of their own; list them anyway so the
        // section is complete, but only user-defined ones can be removed.
        if let lsOut = env.run(docker, ["network", "ls", "--format", "{{.Name}}\t{{.Driver}}"], 10) {
            for line in lsOut.split(separator: "\n") {
                let parts = line.split(separator: "\t", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard let name = parts.first, !name.isEmpty else { continue }
                let driver = parts.count > 1 ? parts[1] : nil
                let builtin = ["bridge", "host", "none"].contains(name)
                items.append(VMContainerGroup.Item(
                    kind: .networks,
                    name: name,
                    detail: driver,
                    sizeBytes: 0,
                    provisionedBytes: nil,
                    isRunning: false,
                    safety: .cache,
                    tool: "docker",
                    deleteCommand: builtin ? nil : [docker, "network", "rm", name],
                    stopCommand: nil,
                    hostPath: nil
                ))
            }
        }

        // The VM disk holds every docker artifact. Colima/OrbStack sections show
        // that disk; Docker Desktop's Docker.raw would too, but only when present.
        var note: String?
        if items.isEmpty { note = "no docker content on this machine" }

        return [VMContainerGroup(tool: "Docker", toolIcon: "cube.transparent", backend: backend, items: items, note: note)]
    }

    // MARK: - Docker Desktop (the .app VM disk; images live inside it)

    private static func scanDockerDesktop(home: String, env: VMRuntimeProcessEnvironment) -> VMContainerGroup? {
        // Only meaningful when the app is actually installed; without it the
        // sparse bundle below is leftover data, which still shows for cleanup.
        let appPath = "/Applications/Docker.app"
        let dataDir = "\(home)/Library/Containers/com.docker.docker/Data/vms/0/data"
        let diskPath = "\(dataDir)/Docker.raw"
        guard FileManager.default.fileExists(atPath: diskPath) else { return nil }

        let running = env.run("/usr/bin/pgrep", ["-x", "Docker Desktop"], 5) != nil
            || FileManager.default.fileExists(atPath: "\(dataDir)/Docker.raw.sqsh")

        // Quitting the app is the only stop command; Docker.raw must not be
        // deleted through this row, the app manages it.
        let stopCommand: [String]? = running ? ["/usr/bin/osascript", "-e", "tell application id \"com.docker.docker\" to quit"] : nil

        return VMContainerGroup(
            tool: "Docker Desktop",
            toolIcon: "cube.transparent",
            backend: env.fileExists(appPath) ? "Docker.app VM" : "Docker.app removed, disk left behind",
            items: [VMContainerGroup.Item(
                kind: .machines,
                name: "Docker.raw",
                detail: "VM disk, holds all images and volumes",
                sizeBytes: sparseFileSize(at: diskPath),
                provisionedBytes: fileSize(at: diskPath),
                isRunning: running,
                safety: .destructive,
                tool: "docker",
                deleteCommand: nil,
                stopCommand: stopCommand,
                hostPath: nil
            )],
            note: nil
        )
    }

    // MARK: - Colima

    private struct ColimaJSON: Decodable {
        let name: String?
        let status: String?
        let arch: String?
        let runtime: String?
        let disk: Int?      // provisioned bytes, not on-disk usage
        let memory: Int?
    }

    private static func scanColima(home: String, env: VMRuntimeProcessEnvironment) -> [VMContainerGroup] {
        let colimaHome = "\(home)/.colima"
        guard FileManager.default.fileExists(atPath: colimaHome),
              let colima = env.locate("colima") else { return [] }

        guard let json = env.run(colima, ["list", "--json"], 10) else {
            return [filesystemFallbackColima(home: home, tool: "Colima", cliPath: colima)]
        }

        // colima list --json prints one object per line.
        var items: [VMContainerGroup.Item] = []
        for line in json.split(separator: "\n") {
            guard let data = String(line).data(using: .utf8),
                  let vm = try? JSONDecoder().decode(ColimaJSON.self, from: data) else { continue }
            let name = vm.name ?? "colima"
            // colima reuses the fixed lima instance dir "_lima/colima" regardless of profile name.
            let diskPath = colimaDiskPath(colimaHome: colimaHome, profile: name)
            let actual = sparseFileSize(at: diskPath)
            items.append(VMContainerGroup.Item(
                kind: .machines,
                name: name,
                detail: "\(vm.status ?? "unknown") \(middling(vm.runtime))",
                sizeBytes: actual,
                provisionedBytes: vm.disk.map(Int64.init),
                isRunning: (vm.status?.lowercased() == "running"),
                safety: .destructive,
                tool: "colima",
                deleteCommand: [colima, "delete", name, "--force"],
                stopCommand: (vm.status?.lowercased() == "running") ? [colima, "stop", name] : nil,
                hostPath: diskPath
            ))
        }

        return [VMContainerGroup(tool: "Colima", toolIcon: "cpu", backend: "QEMU/VZ via lima", items: items, note: items.isEmpty ? "no instances" : nil)]
    }

    /// colima 0.5+ stores every profile's lima instance under the same "colima"
    /// dir. Fall back to a profile-named dir for forks or custom LIMA_HOME setups.
    private static func colimaDiskPath(colimaHome: String, profile: String) -> String {
        let fixed = "\(colimaHome)/_lima/colima/disk"
        if FileManager.default.fileExists(atPath: fixed) { return fixed }
        return "\(colimaHome)/_lima/\(profile)/disk"
    }

    /// Old colima layouts (pre-0.5) kept disks under ~/.lima/colima. When the
    /// CLI is missing or fails, list what is on disk instead of hiding it.
    private static func filesystemFallbackColima(home: String, tool: String, cliPath: String?) -> VMContainerGroup {
        var items: [VMContainerGroup.Item] = []
        let limaRoot = "\(home)/.colima/_lima"
        if let profiles = try? FileManager.default.contentsOfDirectory(atPath: limaRoot) {
            for profile in profiles where !profile.hasPrefix("_") {
                let diskPath = "\(limaRoot)/\(profile)/disk"
                if FileManager.default.fileExists(atPath: diskPath) {
                    items.append(VMContainerGroup.Item(
                        kind: .machines,
                        name: profile,
                        detail: "stopped (CLI unavailable)",
                        sizeBytes: fileSize(at: diskPath),
                        provisionedBytes: nil,
                        isRunning: false,
                        safety: .destructive,
                        tool: "colima",
                        deleteCommand: nil,
                        stopCommand: nil,
                        hostPath: diskPath
                    ))
                }
            }
        }
        return VMContainerGroup(tool: tool, toolIcon: "cpu", backend: "QEMU/VZ via lima", items: items, note: nil)
    }

    // MARK: - Lima

    private struct LimaJSON: Decodable {
        let name: String?
        let status: String?
        let dir: String?
        let vmType: String?
        let disk: Int?
    }

    private static func scanLima(home: String, env: VMRuntimeProcessEnvironment) -> [VMContainerGroup] {
        let limaHome = "\(home)/.lima"
        guard FileManager.default.fileExists(atPath: limaHome),
              let limactl = env.locate("limactl") else { return [] }

        guard let json = env.run(limactl, ["list", "--json"], 10) else {
            return [filesystemFallbackLima(home: home)]
        }

        var items: [VMContainerGroup.Item] = []
        for line in json.split(separator: "\n") {
            guard let data = String(line).data(using: .utf8),
                  let vm = try? JSONDecoder().decode(LimaJSON.self, from: data) else { continue }
            let name = vm.name ?? "lima"
            let diskPath = vm.dir.map { "\($0)/disk" } ?? "\(limaHome)/\(name)/disk"
            items.append(VMContainerGroup.Item(
                kind: .machines,
                name: name,
                detail: "\(vm.status ?? "unknown") \(middling(vm.vmType))",
                sizeBytes: sparseFileSize(at: diskPath),
                provisionedBytes: vm.disk.map(Int64.init),
                isRunning: (vm.status?.lowercased() == "running"),
                safety: .destructive,
                tool: "lima",
                deleteCommand: [limactl, "delete", name, "--force"],
                stopCommand: (vm.status?.lowercased() == "running") ? [limactl, "stop", name] : nil,
                hostPath: diskPath
            ))
        }

        return [VMContainerGroup(tool: "Lima", toolIcon: "pc", backend: "QEMU/VZ", items: items, note: items.isEmpty ? "no instances" : nil)]
    }

    private static func filesystemFallbackLima(home: String) -> VMContainerGroup {
        var items: [VMContainerGroup.Item] = []
        let limaRoot = "\(home)/.lima"
        if let instances = try? FileManager.default.contentsOfDirectory(atPath: limaRoot) {
            for instance in instances where !instance.hasPrefix("_") {
                let diskPath = "\(limaRoot)/\(instance)/disk"
                if FileManager.default.fileExists(atPath: diskPath) {
                    items.append(VMContainerGroup.Item(
                        kind: .machines,
                        name: instance,
                        detail: "stopped (CLI unavailable)",
                        sizeBytes: fileSize(at: diskPath),
                        provisionedBytes: nil,
                        isRunning: false,
                        safety: .destructive,
                        tool: "lima",
                        deleteCommand: nil,
                        stopCommand: nil,
                        hostPath: diskPath
                    ))
                }
            }
        }
        return VMContainerGroup(tool: "Lima", toolIcon: "pc", backend: "QEMU/VZ", items: items, note: nil)
    }

    // MARK: - OrbStack

    private static func scanOrbStack(home: String, env: VMRuntimeProcessEnvironment) -> VMContainerGroup? {
        let orbHome = "\(home)/.orbstack"
        guard FileManager.default.fileExists(atPath: orbHome) else { return nil }

        var items: [VMContainerGroup.Item] = []
        var note: String? = nil

        if let orbctl = env.locate("orbctl"),
           let output = env.run(orbctl, ["list"], 10) {
            for line in output.split(separator: "\n").map(String.init) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                items.append(VMContainerGroup.Item(
                    kind: .machines,
                    name: trimmed,
                    detail: "Linux machine",
                    sizeBytes: 0,
                    provisionedBytes: nil,
                    isRunning: false,
                    safety: .destructive,
                    tool: "orbstack",
                    deleteCommand: [orbctl, "delete", "-f", trimmed],
                    stopCommand: [orbctl, "stop", trimmed],
                    hostPath: nil
                ))
            }
            if items.isEmpty { note = "no machines" }
        } else {
            note = "run OrbStack to list machines"
        }

        return VMContainerGroup(tool: "OrbStack", toolIcon: "shippingbox", backend: "OrbStack VM", items: items, note: note)
    }

    // MARK: - UTM

    private static func scanUTM(home: String) -> VMContainerGroup? {
        let documentsPath = "\(home)/Library/Containers/com.utmapp.UTM/Data/Documents"
        guard FileManager.default.fileExists(atPath: documentsPath) else { return nil }

        var items: [VMContainerGroup.Item] = []
        if let bundles = try? FileManager.default.contentsOfDirectory(atPath: documentsPath) {
            for bundle in bundles where bundle.hasSuffix(".utm") {
                let bundlePath = "\(documentsPath)/\(bundle)"
                let name = String(bundle.dropLast(4))
                items.append(VMContainerGroup.Item(
                    kind: .machines,
                    name: name,
                    detail: "guest OS and disk in bundle",
                    sizeBytes: directorySize(at: bundlePath),
                    provisionedBytes: nil,
                    isRunning: false,
                    safety: .destructive,
                    tool: "utm",
                    deleteCommand: nil,   // utmctl needs the app running; the UI offers a Trash action instead
                    stopCommand: nil,
                    hostPath: bundlePath
                ))
            }
        }

        return VMContainerGroup(tool: "UTM", toolIcon: "display", backend: "QEMU/Apple Virtualization", items: items, note: items.isEmpty ? "no VMs" : nil)
    }

    // MARK: - minikube

    private static func scanMinikube(home: String, env: VMRuntimeProcessEnvironment) -> VMContainerGroup? {
        let mkHome = "\(home)/.minikube"
        guard FileManager.default.fileExists(atPath: mkHome),
              let minikube = env.locate("minikube") else { return nil }

        var items: [VMContainerGroup.Item] = []
        if let json = env.run(minikube, ["profile", "list", "-o", "json"], 15),
           let data = json.data(using: .utf8) {
            struct ProfileList: Decodable {
                struct Profile: Decodable {
                    let Name: String?
                    let Status: String?
                }
                let valid: [Profile]?
                let invalid: [Profile]?
            }
            if let decoded = try? JSONDecoder().decode(ProfileList.self, from: data) {
                for profile in (decoded.valid ?? []) + (decoded.invalid ?? []) {
                    let name = profile.Name ?? "minikube"
                    let profilePath = "\(mkHome)/profiles/\(name)"
                    items.append(VMContainerGroup.Item(
                        kind: .machines,
                        name: name,
                        detail: profile.Status,
                        sizeBytes: directorySize(at: profilePath),
                        provisionedBytes: nil,
                        isRunning: (profile.Status?.lowercased() == "running"),
                        safety: .destructive,
                        tool: "minikube",
                        deleteCommand: [minikube, "delete", "-p", name],
                        stopCommand: (profile.Status?.lowercased() == "running") ? [minikube, "stop", "-p", name] : nil,
                        hostPath: profilePath
                    ))
                }
            }
        }

        if items.isEmpty {
            // Cache dir is re-downloadable and often the biggest artifact.
            let cachePath = "\(mkHome)/cache"
            let cacheSize = directorySize(at: cachePath)
            if cacheSize > 0 {
                items.append(VMContainerGroup.Item(
                    kind: .buildCache,
                    name: "image and ISO cache",
                    detail: "re-downloadable",
                    sizeBytes: cacheSize,
                    provisionedBytes: nil,
                    isRunning: false,
                    safety: .cache,
                    tool: "minikube",
                    deleteCommand: nil,
                    stopCommand: nil,
                    hostPath: cachePath
                ))
            }
        }

        return VMContainerGroup(tool: "minikube", toolIcon: "gauge", backend: "QEMU/HyperKit/Docker", items: items, note: items.isEmpty ? "no profiles" : nil)
    }

    // MARK: - Helpers

    private static func middling(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        return "(\(value))"
    }

    /// On-disk bytes for sparse files (VM disks): logical size vastly overstates
    /// real usage, st_blocks*512 counts allocated blocks instead.
    static func sparseFileSize(at path: String) -> Int64 {
        var st = stat()
        guard stat(path, &st) == 0 else { return 0 }
        let physical = Int64(st.st_blocks) * 512
        return physical > 0 ? physical : fileSize(at: path)
    }

    static func fileSize(at path: String) -> Int64 {
        var st = stat()
        guard stat(path, &st) == 0 else { return 0 }
        return Int64(st.st_size)
    }

    static func directorySize(at path: String) -> Int64 {
        let url = URL(fileURLWithPath: path)
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]),
                      values.isDirectory != true,
                      let fileSize = values.fileSize else { continue }
                total += Int64(fileSize)
            }
        }
        return total
    }
}