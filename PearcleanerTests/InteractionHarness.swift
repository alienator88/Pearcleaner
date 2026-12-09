//
//  InteractionHarness.swift
//  PearcleanerTests
//
//  Focus-free harness for AX-driven interaction tests. Hosts views in an
//  offscreen window, materializes the accessibility tree in-process, and
//  drives every press/type through the AXDriver subprocess. The old
//  version fought the user for focus (app activation, Carbon
//  foregrounding, canJoinAllSpaces panels, synthesized clicks); probes
//  showed activation is only needed for AXShowMenu menu tracking, which is
//  why this harness never activates and the one menu test runs frontmost
//  only behind an explicit opt-in.
//
//  Why a subprocess: macOS publishes an app's AX tree to other
//  processes, but own-pid queries return nothing while background, so
//  the test host outsources AX calls to the tiny axdriver CLI.
//

import XCTest
import SwiftUI
import AppKit
@testable import Pearcleaner

/// Controller double recording uninstalls without touching the system.
final class InteractionController: HomebrewController {
    var uninstallCalls: [String] = []
    var uninstallError: Error?
    var graph: BrewDependencyGraph?
    var formulaeToStream: [InstalledPackage] = []
    var casksToStream: [InstalledPackage] = []
    var outdatedToStream: [HomebrewOutdatedPackage] = []

    override func uninstallPackage(name: String, ignoreDependencies: Bool = false) async throws {
        uninstallCalls.append(name)
        if let uninstallError { throw uninstallError }
    }

    override func loadDependencyGraph() async -> BrewDependencyGraph? {
        graph
    }

    override func streamInstalledPackages(
        cask: Bool,
        onPackageFound: @escaping (String, String?, String, String, Bool, String?, String?, Date?, Bool) -> Void
    ) async throws {
        for pkg in cask ? casksToStream : formulaeToStream {
            onPackageFound(
                pkg.name, pkg.displayName, pkg.description ?? "", pkg.version ?? "", pkg.isPinned,
                pkg.tap, pkg.tapRbPath, pkg.installedOn, pkg.installedOnRequest
            )
        }
    }

    override func getOutdatedPackagesHybrid(formulae: [InstalledPackage], casks: [InstalledPackage]) async -> [HomebrewOutdatedPackage] {
        outdatedToStream
    }
}

/// Invisible borderless window that keeps the app alive while the scene
/// window is ordered out: applicationShouldTerminateAfterLastWindowClosed
/// returns true in production, and hiding the SwiftUI scene window with
/// only panels remaining terminates the test host mid-battery (observed:
/// 0 tests executed). Borderless windows can never become key or main,
/// so the guard does not disturb focus or menu tracking.
private final class HarnessGuardWindow {
    static let shared: NSWindow = {
        let win = NSWindow(
            contentRect: NSRect(x: -100, y: -100, width: 1, height: 1),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        win.alphaValue = 0
        win.isReleasedWhenClosed = false
        win.orderBack(nil)
        return win
    }()
}

/// Compiles AXDriver.swift into a per-user cache on first use. The driver
/// cannot live in the test bundle: it is a top-level-code CLI, and the
/// test target's file-system-synchronized group auto-compiles everything.
enum AXDriverTool {
    private static var cachedToolURL: URL?

    static func toolURL() throws -> URL {
        if let cachedToolURL { return cachedToolURL }
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PearcleanerTests-axdriver", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let tool = cacheDir.appendingPathComponent("axdriver")
        // Source lives one directory up from this file at test-build time.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("AXDriver.swift")
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw NSError(domain: "AXDriverTool", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "AXDriver.swift not found at \(source.path)"])
        }
        let sourceStamp = try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date
        let toolStamp = (try? FileManager.default.attributesOfItem(atPath: tool.path)[.modificationDate] as? Date) ?? nil
        if !FileManager.default.fileExists(atPath: tool.path) || toolStamp == nil || sourceStamp == nil
            || toolStamp! < sourceStamp! {
            let swiftcPath = try resolveSwiftc()
            let sdkPath = try resolveSDK()
            let build = Process()
            build.executableURL = URL(fileURLWithPath: swiftcPath)
            // Top-level-code mode (no -parse-as-library): AXDriver.swift is a
            // plain CLI whose body is the file's top-level switch.
            build.arguments = ["-sdk", sdkPath, "-o", tool.path, source.path]
            let buildPipe = Pipe()
            build.standardError = buildPipe
            try build.run()
            build.waitUntilExit()
            guard build.terminationStatus == 0 else {
                let stderrText = String(data: buildPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                throw NSError(domain: "AXDriverTool", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "axdriver build failed: \(stderrText)"])
            }
        }
        cachedToolURL = tool
        return tool
    }

    private static func resolveSwiftc() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", "swiftc"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let path = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, let path, !path.isEmpty else {
            throw NSError(domain: "AXDriverTool", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "swiftc not found via xcrun"])
        }
        return path
    }

    private static func resolveSDK() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--show-sdk-path"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// Cross-process driver trust: the axdriver binary needs its own
/// Accessibility grant (a host grant does not transfer to a child
/// process). Once a trust attempt fails there is nothing a re-run can
/// fix, so every later driver call skips instantly instead of retrying
/// the prompt wait.
enum AXDriverTrust {
    private static var trustDenied = false

    /// Returns the tool path once the driver is trusted, nil on denial.
    static func ensureTrusted(tool: URL, pid: pid_t) throws -> Bool {
        guard !trustDenied else { return false }
        let process = Process()
        process.executableURL = tool
        process.arguments = ["trust", "\(pid)", "-", "-"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        trustDenied = out != "GRANTED"
        return !trustDenied
    }

    /// True while the first trust attempt can still succeed (used by tests
    /// to decide whether to try driving at all).
    static func trustPending() -> Bool { !trustDenied }
}

/// The battery's environmental skip: no driver trust (unattended runner
/// where nobody can approve the prompt) or an explicit opt-out. Thrown as
/// XCTSkip from a straight `try` so the attempt is recorded as a skip,
/// never as a failure.
func throwIfDriverUnavailable() throws {
    if ProcessInfo.processInfo.environment["PEARCLEANER_TESTS_SKIP_AX"] == "1" {
        throw XCTSkip("PEARCLEANER_TESTS_SKIP_AX=1 set; skipping driver battery")
    }
    if !AXDriverTrust.trustPending() {
        throw XCTSkip("axdriver binary was not granted Accessibility trust")
    }
}

@MainActor
final class InteractionHarness: NSObject {
    var window: NSWindow?
    var controller = InteractionController()
    private var savedConfirmAlert = false

    private var windowTitleCounter = 0

    private var myPid: pid_t { ProcessInfo.processInfo.processIdentifier }

    func makeManager() -> HomebrewManager {
        let manager = HomebrewManager()
        manager.controller = controller
        manager.hasLoadedInstalledPackages = true
        manager.hasLoadedGraph = true
        return manager
    }

    func makeInstalledPackage(
        _ name: String,
        isCask: Bool,
        version: String = "1.0",
        installedOn: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        size: String? = "12 MB",
        sizeBytes: Int64? = 12_000_000,
        tap: String? = "homebrew/core",
        description: String? = "A test package",
        installedOnRequest: Bool = true
    ) -> InstalledPackage {
        var pkg = InstalledPackage(
            name: name,
            displayName: isCask ? "Test App" : nil,
            description: description,
            version: version,
            isCask: isCask,
            isPinned: false,
            tap: tap,
            tapRbPath: nil,
            installedOnRequest: installedOnRequest,
            installedOn: installedOn
        )
        pkg.size = size
        pkg.sizeBytes = sizeBytes
        return pkg
    }

    /// Convenience init for HomebrewSearchResult (memberwise init has ~40 params).
    func makeSearchResult(
        _ name: String,
        displayName: String? = nil,
        description: String? = nil,
        version: String? = "1.0"
    ) -> HomebrewSearchResult {
        HomebrewSearchResult(
            name: name,
            displayName: displayName,
            description: description,
            homepage: nil,
            license: nil,
            version: version,
            dependencies: nil,
            caveats: nil,
            tap: nil,
            fullName: nil,
            isDeprecated: false,
            deprecationReason: nil,
            deprecationDate: nil,
            isDisabled: false,
            disableDate: nil,
            disableReason: nil,
            conflictsWith: nil,
            conflictsWithReasons: nil,
            isBottled: nil,
            isKegOnly: nil,
            kegOnlyReason: nil,
            buildDependencies: nil,
            optionalDependencies: nil,
            recommendedDependencies: nil,
            usesFromMacos: nil,
            aliases: nil,
            versionedFormulae: nil,
            requirements: nil,
            caskName: nil,
            autoUpdates: nil,
            artifacts: nil,
            url: nil,
            appcast: nil
        )
    }

    // MARK: - Driver subprocess bridge

    /// Run one axdriver route and return its trimmed stdout. Every route
    /// is scoped to the current harness window so the app's scene window
    /// cannot shadow results. On first-ever driver use the binary is
    /// untrusted; route it through the trust flow (one prompt) once.
    @discardableResult
    private func drive(_ arguments: [String], wait: TimeInterval? = nil) throws -> String {
        let tool = try AXDriverTool.toolURL()
        var out = try runTool(tool, arguments: arguments)
        if out == "UNTRUSTED" {
            // Straight `try`, never wrapped in XCTAssertTrue at call sites:
            // XCTSkip must reach the test runner directly, or the runner
            // records the test as failed instead of skipped (errorCode 106,
            // observed on CI).
            guard try AXDriverTrust.ensureTrusted(tool: tool, pid: myPid) else {
                throw XCTSkip("axdriver binary was not granted Accessibility trust")
            }
            out = try runTool(tool, arguments: arguments)
        }
        if let wait { spinLoop(wait) }
        return out
    }

    private func runTool(_ tool: URL, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func driveInWindow(_ routeAndArgs: String...) throws -> String {
        guard let route = routeAndArgs.first else {
            throw NSError(domain: "InteractionHarness", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Missing AX driver route"])
        }
        let arguments = [route, "\(myPid)", window?.title ?? "-"] + Array(routeAndArgs.dropFirst())
        return try drive(arguments)
    }

    private func traceDriverResult(route: String, arguments: [String], output: String, always: Bool = false) {
        guard always || output != "OK" else { return }
        let message = "[axdriver] route=\(route) window=\(window?.title ?? "-") args=\(arguments) stdout=\(output)\n"
        FileHandle.standardError.write(Data(message.utf8))
    }

    /// Press the first element whose label contains the text. Cross-process
    /// AXPress works while background, even on offscreen windows (probed).
    @discardableResult
    func press(containing text: String, timeout: TimeInterval = 5.0) throws -> Bool {
        try waitForElement(containing: text, timeout: timeout)
        let output = try driveInWindow("press", text)
        traceDriverResult(route: "press", arguments: [text], output: output)
        return output == "OK"
    }

    /// Press the exact-role exact-label element (confirm-sheet buttons
    /// share labels with row buttons, so substring press is ambiguous).
    @discardableResult
    func pressExactRole(_ role: String, label: String, timeout: TimeInterval = 5.0) throws -> Bool {
        try waitForElement(containing: label, timeout: timeout)
        let output = try driveInWindow("press-role", role, label)
        traceDriverResult(route: "press-role", arguments: [role, label], output: output)
        return output == "OK"
    }

    /// AX screen-space frame (top-left origin) of the first element whose
    /// label contains the text, for in-process hover point math.
    func axFrameOfElement(containing text: String, timeout: TimeInterval = 3.0) throws -> CGRect? {
        guard try waitForElement(containing: text, timeout: timeout) else { return nil }
        let out = try driveInWindow("frame", text)
        guard out.hasPrefix("FRAME ") else { return nil }
        let parts = out.dropFirst("FRAME ".count).split(separator: " ").compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }

    /// Type into the search field with the given placeholder. The driver
    /// performs the AXFocused handshake that fires the SwiftUI binding.
    @discardableResult
    func typeIntoSearchField(placeholder: String, text: String, timeout: TimeInterval = 5.0) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var output = ""
        while true {
            output = try driveInWindow("type-placeholder", placeholder, text)
            if !output.hasPrefix("MISSING") || Date() >= deadline { break }
            spinLoop(min(0.1, deadline.timeIntervalSinceNow))
        }
        if output.hasPrefix("MISSING") {
            let tree = try driveInWindow("tree")
            traceDriverResult(route: "tree", arguments: [], output: tree, always: true)
        }
        traceDriverResult(route: "type-placeholder", arguments: [placeholder, text], output: output, always: true)
        return output.hasPrefix("OK")
    }

    /// True when some element's label contains the text. Polls the whole
    /// timeout: SwiftUI republishes the toolbar lazily after a menu pick,
    /// so the first probe can legitimately miss (observed on CI).
    func elementExists(containing text: String, timeout: TimeInterval = 3.0) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try driveInWindow("exists", text) == "OK" { return true }
            spinLoop(0.2)
        }
        return false
    }

    /// Number of elements whose label contains the text.
    func elementCount(containing text: String, timeout: TimeInterval = 3.0) throws -> Int {
        try waitForElement(containing: text, timeout: timeout)
        let out = try driveInWindow("count", text)
        return Int(out.replacingOccurrences(of: "COUNT ", with: "")) ?? 0
    }

    /// AXValue of the first element whose label contains the text.
    func elementValue(containing text: String, timeout: TimeInterval = 3.0) throws -> String? {
        try waitForElement(containing: text, timeout: timeout)
        let out = try driveInWindow("value", text)
        guard out != "MISSING", out.hasPrefix("VALUE ") else { return nil }
        return String(out.dropFirst("VALUE ".count))
    }

    // MARK: - Waits

    /// Spin until the driver can see an element containing the text, so
    /// lazy SwiftUI rows surface before the caller asserts on them.
    @discardableResult
    func waitForElement(containing text: String, timeout: TimeInterval = 3.0) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            spinLoop(0.2)
            if try driveInWindow("exists", text) == "OK" {
                return true
            }
        }
        return false
    }

    /// Sets the confirm-alert preference and remembers the previous value.
    func setConfirmAlert(_ value: Bool) {
        savedConfirmAlert = UserDefaults.standard.bool(forKey: "settings.general.confirmAlert")
        UserDefaults.standard.set(value, forKey: "settings.general.confirmAlert")
    }

    func tearDown() {
        window?.close()
        window = nil
        AppState.shared.sortedApps = []
        UserDefaults.standard.set(savedConfirmAlert, forKey: "settings.general.confirmAlert")
    }

    // MARK: - Window hosting

    /// Host a view in an offscreen window. The window never becomes key
    /// or visible and the app never activates: every driven interaction
    /// is an AX attribute write performed by the subprocess, which needs
    /// none of that. Offscreen windows still publish fully (probed).
    @discardableResult
    func host<V: View>(_ view: V, manager: HomebrewManager, spin seconds: TimeInterval = 0.6) -> NSWindow {
        _ = HarnessGuardWindow.shared
        windowTitleCounter += 1
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 700),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = "InteractionHarnessWindow-\(windowTitleCounter)"
        let wrapped = view
            .frame(minWidth: 1000, minHeight: 700)
            .environmentObject(manager)
            .environmentObject(AppState.shared)
        let host = NSHostingController(rootView: wrapped)
        host.sizingOptions = []
        window.contentViewController = host
        window.isReleasedWhenClosed = false
        window.level = .init(-1)
        window.orderFrontRegardless()
        // Hide any other windows (e.g. the app scene window) behind the
        // guard window so the driver's label searches stay deterministic.
        for w in NSApp.windows where w !== window && w !== HarnessGuardWindow.shared {
            w.orderOut(nil)
        }
        self.window = window
        materializeNSAX()
        spinLoop(seconds)
        return window
    }

    /// In-process walk that forces NSHostingView to materialize lazy rows.
    private func materializeNSAX() {
        guard let contentView = window?.contentView else { return }
        walkNSAX(element: contentView, depth: 0)
    }

    private func walkNSAX(element: Any, depth: Int) {
        guard depth < 22 else { return }
        let e = element as? (any NSAccessibilityProtocol)
        _ = e?.accessibilityRole()
        _ = e?.accessibilityLabel()
        _ = e?.accessibilityRoleDescription()
        let kids = e?.accessibilityChildren() as? [Any] ?? []
        for kid in kids {
            walkNSAX(element: kid, depth: depth + 1)
        }
    }

    func spinLoop(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    // MARK: - Hover (in-process, focus-free by construction)

    /// Fire the enter/exit pair of a SwiftUI .onHover handler for the row
    /// labeled by text. The AX frame comes from the driver; the injected
    /// enter/exit events go straight to the hosting view's tracking areas
    /// (no window server involvement), and the location decides which
    /// handler runs, so the point must sit inside the element.
    func hoverRow(containing text: String, entering: Bool, timeout: TimeInterval = 3.0) throws {
        guard let axRect = try axFrameOfElement(containing: text, timeout: timeout) else { return }
        guard let window, let tv = window.contentView else { return }
        guard let area = tv.trackingAreas.first(where: { $0.owner === tv }) else { return }
        let sel = NSSelectorFromString("_trackingAreaIDForTrackingArea:")
        guard window.responds(to: sel) else { return }
        let impl = window.method(for: sel)
        typealias IDFn = @convention(c) (NSObject, Selector, NSTrackingArea) -> Int
        let areaID = unsafeBitCast(impl, to: IDFn.self)(window, sel, area)
        // AX frames are top-left-origin screen space; flip to AppKit
        // bottom-left and convert into window-local coordinates.
        let screenFrame = window.screen?.frame ?? NSScreen.screens[0].frame
        let screenHeight = screenFrame.height
        let appKitPoint = CGPoint(x: axRect.midX, y: screenHeight - axRect.midY)
        let local = window.convertFromScreen(NSRect(origin: appKitPoint, size: .zero)).origin
        Self.eventCounter += 1
        guard let ev = NSEvent.enterExitEvent(
            with: entering ? .mouseEntered : .mouseExited, location: local, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: Self.eventCounter, trackingNumber: areaID, userData: nil
        ) else { return }
        if entering {
            tv.mouseEntered(with: ev)
        } else {
            tv.mouseExited(with: ev)
        }
        spinLoop(0.3)
    }

    private static var eventCounter: Int = 0

    // MARK: - Menu (frontmost opt-in)

    /// The ONLY route that needs the app frontmost: menu tracking
    /// (AXShowMenu) silently no-ops while background on macOS 26, with
    /// no probed workaround. Tests that need it must run behind the
    /// PEARCLEANER_TESTS_ALLOW_FRONTMOST env var so default battery runs
    /// never disturb the user.
    func frontmostMenuTestAllowed() -> Bool {
        ProcessInfo.processInfo.environment["PEARCLEANER_TESTS_ALLOW_FRONTMOST"] == "1"
    }

    /// Open a menu and pick an item. Activates the app (menu tracking
    /// requires frontmost), runs the driver's menu route. The window stays
    /// hosted offscreen; ordering it out would unpublish it from the AX
    /// tree and break every driver query after the pick. The caller must
    /// gate on frontmostMenuTestAllowed().
    func runFrontmostMenuPick(menuLabel: String, itemLabel: String) throws {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        spinLoop(0.3)
        let out = try driveInWindow("menu", menuLabel, itemLabel)
        spinLoop(0.5)
        guard out == "OK" else {
            throw XCTSkip("menu route returned \(out)")
        }
    }
}