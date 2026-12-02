//
//  InteractionHarness.swift
//  PearcleanerTests
//
//  Shared harness for AX-driven interaction tests. Hosts a view in a real
//  onscreen window, primes the accessibility tree, and exposes press /
//  sendEvent / menu-navigation helpers proven by the round-50 experiment.
//

import XCTest
import SwiftUI
import AppKit
import Carbon.HIToolbox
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

/// NSHostingView subclass that accepts the first click even when the app
/// is inactive. Without it, a synthetic click (the only kind that works
/// under macOS 26 focus-steal prevention) lands as the app-activation
/// click and is swallowed by the window server instead of reaching the
/// SwiftUI gesture.
final class HarnessHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Keyable panel that shows over fullscreen Spaces. Regular windows of a
/// background app stay on the app's own Space and lose the occlusion-visible
/// bit, which makes SwiftUI drop synthesized clicks; the nonactivating panel
/// reaches the user's active Space while the app is background. It starts
/// nonactivating, and openMenuAndPick drops that bit after activating the
/// app (menu tracking needs an activating panel).
final class HarnessKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// One-time Accessibility trust for the test host: without it macOS
/// silently drops synthetic events and denies app activation while
/// another app is frontmost, so node taps fail. Prompts the user once;
/// after the grant the interaction battery is deterministic.
enum HarnessTrust {
    static func ensureAccessibilityTrust() -> Bool {
        if AXIsProcessTrusted() { return true }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}

@MainActor
final class InteractionHarness: NSObject {
    var window: NSWindow?
    var controller = InteractionController()
    private var savedConfirmAlert = false
    private var activationWasRegular = false

    /// Invisible borderless window that keeps the app alive while the scene
    /// window is ordered out: applicationShouldTerminateAfterLastWindowClosed
    /// returns true in production, and hiding the SwiftUI scene window with
    /// only panels remaining terminates the test host mid-battery (observed:
    /// 0 tests executed). Borderless windows can never become key or main,
    /// so the guard does not disturb focus or menu tracking.
    private static var guardWindow: NSWindow?

    private func ensureGuardWindow() {
        if Self.guardWindow != nil { return }
        let guardWin = NSWindow(
            contentRect: NSRect(x: -100, y: -100, width: 1, height: 1),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        guardWin.alphaValue = 0
        guardWin.isReleasedWhenClosed = false
        guardWin.orderBack(nil)
        Self.guardWindow = guardWin
    }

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

    /// Spin the runloop until a labeled element appears or the timeout lapses.
    @discardableResult
    func waitForElement(containing text: String, timeout: TimeInterval = 3.0) -> AXUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            spinLoop(0.2)
            if let e = element(containing: text) {
                return e
            }
        }
        return nil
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

    /// Host a view in a real onscreen window. The synthesized sendEvent
    /// clicks need the window on the active Space and fully onscreen; a
    /// visible window also keeps the AX routes available.
    @discardableResult
    func host<V: View>(_ view: V, manager: HomebrewManager, spin seconds: TimeInterval = 0.6, windowLevel: NSWindow.Level = .floating) -> NSWindow {
        // AXPress on sheets and menu opening need the app frontmost; without
        // this the frontmost app is whatever the user had open (e.g. Chrome).
        if !activationWasRegular {
            NSApp.setActivationPolicy(.regular)
            activationWasRegular = true
        }
        NSApp.activate(ignoringOtherApps: true)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let width = min(1000, visible.width - 20)
        let height = min(700, visible.height - 20)
        let window = HarnessKeyPanel(
            contentRect: NSRect(x: visible.minX + 10, y: visible.minY + 10, width: width, height: height),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.acceptsMouseMovedEvents = true
        let wrapped = view
            .frame(minWidth: width, minHeight: height)
            .environmentObject(manager)
            .environmentObject(AppState.shared)
        let host = NSHostingController(rootView: wrapped)
        // Keep the window at OUR frame: without this the hosting controller
        // auto-resizes the window to the content's ideal height and pushes it
        // partly below the screen, which drops the occlusion-visible bit the
        // event system wants (exp8h's fully-onscreen window accepted taps).
        host.sizingOptions = []
        // First-mouse hosting view: the synthetic click must pass through to
        // the SwiftUI content even while the app activates (see class docs).
        host.view = HarnessHostingView(rootView: wrapped)
        window.contentViewController = host
        // macOS 26 may move the window when the content view controller
        // installs. Pin the frame inside the visible area so all hosted
        // content is actually onscreen and hittable.
        window.setFrame(
            NSRect(x: visible.minX + 10, y: visible.minY + 10, width: width, height: height),
            display: true
        )
        window.isReleasedWhenClosed = false
        window.level = windowLevel
        // The window must be visible on the user's active Space even while a
        // fullscreen app owns it and the app is background: canJoinAllSpaces
        // alone is not enough (makeKeyAndOrderFront does not actually order
        // when activation is denied), so orderFrontRegardless shows the
        // window from the background app. This Space presence is also what
        // makes later app activation legal (openMenuAndPick).
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Unique title lets prime() find THIS window deterministically:
        // kAXFocusedWindowAttribute is unreliable when the app loses
        // frontmost state mid-test, and walking the wrong root silently
        // searches the menu bar tree instead of the hosted content.
        window.title = "InteractionHarnessWindow"
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // Single visible window for the menu route: the SwiftUI scene window
        // ("Pearcleaner") can be visible from the app's own launch, and menu
        // tracking fails with a second window onscreen even when key/active
        // state is perfect (battery failure: menu never materializes, picker
        // finds no items). Hide it, guarded against lastWindowClosed
        // termination by the invisible borderless guard window.
        ensureGuardWindow()
        for w in NSApp.windows where w !== window && w !== Self.guardWindow {
            w.orderOut(nil)
        }
        // Re-pin: ordering the window can shift it again.
        window.setFrame(
            NSRect(x: visible.minX + 10, y: visible.minY + 10, width: width, height: height),
            display: true
        )
        // AXShowMenu and SwiftUI menu tracking both need the app frontmost.
        NSApp.activate(ignoringOtherApps: true)
        spinLoop(seconds)
        // The contentViewController grows the window to fit the content
        // (keeping the top edge fixed), which can push the bottom below the
        // screen. A window clipped offscreen loses the occlusion-visible bit,
        // and SwiftUI gesture recognition silently drops synthesized clicks
        // for it (the exp8h experiment's fully-onscreen window fired the
        // gesture; a 22pt-clipped one did not despite correct event points).
        if let sf = window.screen?.frame {
            var f = window.frame
            if f.minY < sf.minY { f.origin.y = sf.minY + 10 }
            if f.maxY > sf.maxY { f.origin.y = max(sf.minY + 10, sf.maxY - f.height) }
            if f != window.frame {
                window.setFrame(f, display: true)
            }
        }
        self.window = window
        return window
    }

    /// The AX tree only publishes our window (and synthetic gestures only
    /// fire) while the app is frontmost. macOS 26 focus-steal prevention
    /// silently denies NSApp.activate while the user is interacting with
    /// another app; the Carbon transform route forces foreground state
    /// anyway. Bounded wait keeps CI runs fast when activation is granted
    /// immediately.
    @discardableResult
    func ensureActive(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if NSApp.isActive && (window?.isKeyWindow ?? true) { return true }
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            spinLoop(0.3)
            if !(NSApp.isActive && (window?.isKeyWindow ?? true)) {
                foregroundViaCarbon()
                spinLoop(0.2)
            }
        }
        return NSApp.isActive && (window?.isKeyWindow ?? true)
    }

    /// Deprecated-but-functional Carbon foregrounding that bypasses the
    /// AppKit activation throttle. SetFrontProcess* is unavailable in
    /// Swift, but TransformProcessType alone lifts the app to foreground
    /// policy, which NSApp.activate then honors.
    private func foregroundViaCarbon() {
        var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kCurrentProcess))
        TransformProcessType(&psn, ProcessApplicationTransformState(kProcessTransformToForegroundApplication))
    }

    func spinLoop(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    // MARK: - AX priming and search

    private func appAX() -> AXUIElement {
        AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier as pid_t)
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

    /// Touch the C API, materialize rows in-process, then return the
    /// harness window element. The window carries a unique title, so the
    /// lookup is deterministic regardless of which app is frontmost.
    /// The AX window list can come up empty right after hosting (the AX
    /// runtime lags the window server); reactivate and retry until it
    /// publishes our window.
    func prime() -> AXUIElement? {
        var value: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(appAX(), kAXWindowsAttribute as CFString, &value)
        spinLoop(0.2)
        materializeNSAX()
        spinLoop(0.2)
        var windows = windowAXList()
        var attempts = 0
        while windows.isEmpty && attempts < 10 {
            _ = ensureActive(timeout: 1.0)
            materializeNSAX()
            windows = windowAXList()
            attempts += 1
        }
        if let win = windows.first(where: { attrString(kAXTitleAttribute as String, of: $0) == "InteractionHarnessWindow" }) {
            return win
        }
        // The windows attribute can lag empty on a freshly hosted window even
        // though the focused-window attribute already resolves (observed on
        // macOS 26 while activation is denied); the experiment run that
        // selected the node reached it through this fallback, so try it
        // before giving up on an empty list.
        var focused: CFTypeRef?
        let ferr = AXUIElementCopyAttributeValue(appAX(), kAXFocusedWindowAttribute as CFString, &focused)
        if ferr == .success, let win = focused {
            return unsafeBitCast(win, to: AXUIElement.self)
        }
        return windows.first
    }

    /// All AX window elements of this app (raw list, no materialization).
    func windowAXList() -> [AXUIElement] {
        var refreshed: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appAX(), kAXWindowsAttribute as CFString, &refreshed) == .success,
              let list = refreshed as? [AXUIElement] else { return [] }
        return list
    }

    func attrString(_ name: String, of element: AXUIElement) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &v) == .success else { return nil }
        return v as? String
    }

    func attrValue(_ name: String, of e: AXUIElement) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v
    }

    func children(of element: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
        return v as? [AXUIElement] ?? []
    }

    private func searchCA(element: AXUIElement, matching: (AXUIElement) -> Bool, depth: Int, into results: inout [AXUIElement]) {
        if depth > 24 { return }
        if matching(element) { results.append(element) }
        for kid in children(of: element) {
            searchCA(element: kid, matching: matching, depth: depth + 1, into: &results)
        }
    }

    /// Search the focused window's AX tree for matching elements.
    func findCA(_ matching: @escaping (AXUIElement) -> Bool) -> [AXUIElement] {
        guard let win = prime() else { return [] }
        var results: [AXUIElement] = []
        searchCA(element: win, matching: matching, depth: 0, into: &results)
        return results
    }

    func label(_ e: AXUIElement) -> String {
        attrString(kAXTitleAttribute as String, of: e)
            ?? attrString(kAXDescriptionAttribute as String, of: e)
            ?? attrString(kAXValueAttribute as String, of: e)
            ?? ""
    }

    @discardableResult
    func pressCA(_ e: AXUIElement) -> Bool {
        AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
    }

    /// Focus an AX element (works for SwiftUI-backed AXTextFields where a
    /// synthetic click may land on the wrong subview). The window must be
    /// key for the field to accept keyboard input.
    @discardableResult
    func focusCA(_ e: AXUIElement) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    /// Focus a text field and enter text. Synthetic clicks and posted key
    /// events are unreliable for SwiftUI fields (they rarely become first
    /// responder), so drive the binding directly: set AXFocused, type into
    /// the AXValue. SwiftUI observes the value write and re-renders, which
    /// is what the search filtering and clear button depend on.
    func typeIntoField(_ field: AXUIElement, _ text: String) {
        focusCA(field)
        AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString)
        spinLoop(0.3)
    }

    /// Find a button by exact label in the focused window.
    func button(_ label: String) -> AXUIElement? {
        findCA { self.attrString(kAXRoleAttribute as String, of: $0) == "AXButton" && self.label($0) == label }
            .first
    }

    /// Find any element (any role) by label prefix.
    func element(containing text: String) -> AXUIElement? {
        findCA { self.label($0).contains(text) }.first
    }

    // MARK: - Coordinate conversion and synthetic events

    /// AX-local offsets inside the window are trustworthy; convert them to
    /// window-local AppKit coords for window.sendEvent. The AX window origin
    /// tracks the frame top-left and element frames live in the same AX
    /// screen space, so the node's midpoint minus the window origin is its
    /// depth below the content top. With the harness borderless window
    /// (frame equals content) the flip is a plain contentHeight - dy; the
    /// title-bar term keeps it correct if the window ever grows a chrome,
    /// matching the frame-top mapping verified on a titled window (AX y
    /// 407 = screen height - frame.maxY). The exp8h experiment selected the
    /// node through this route with a borderless window; AXPress does not
    /// fire SwiftUI onTapGesture.
    func windowLocalPoint(axFrame: CGRect) -> CGPoint? {
        guard let winAX = prime() else { return nil }
        guard let rawPos = attrValue(kAXPositionAttribute as String, of: winAX) else { return nil }
        let p = unsafeBitCast(rawPos, to: AXValue.self)
        var winAXOrigin = CGPoint.zero
        AXValueGetValue(p, .cgPoint, &winAXOrigin)
        guard let window else { return nil }
        let contentHeight = window.contentView?.bounds.height ?? window.frame.height
        let titleBar = max(0, window.frame.height - contentHeight)
        let localX = axFrame.midX - winAXOrigin.x
        let dyFromFrameTop = axFrame.midY - winAXOrigin.y
        let dyFromContentTop = dyFromFrameTop - titleBar
        return CGPoint(x: localX, y: contentHeight - dyFromContentTop)
    }

    /// AX frame of an element in AX screen space.
    func axFrame(of e: AXUIElement) -> CGRect {
        var frame = CGRect.zero
        if let raw = attrValue("AXFrame", of: e) {
            let f = unsafeBitCast(raw, to: AXValue.self)
            AXValueGetValue(f, .cgRect, &frame)
        }
        return frame
    }

    /// Deliver a mouse event through the window (no trust requirements).
    /// Only safe for non-tracking events like mouseMoved: AppKit tracks
    /// button presses inside mouseDown, so a window.sendEvent mouseDown on
    /// a text field blocks the caller until a mouseUp arrives that the
    /// caller itself is supposed to send.
    private static var eventCounter: Int = 0

    func sendMouseEvent(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int = 0) {
        guard let window else { return }
        Self.eventCounter += 1
        let ev = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: Self.eventCounter, clickCount: clickCount,
            pressure: type == .leftMouseDown ? 1.0 : 0.0
        )
        if let ev {
            window.sendEvent(ev)
        }
    }

    /// Fire a SwiftUI .onHover handler for an AX element. Injected
    /// enter/exit events die in window.sendEvent (the window server owns
    /// enter/exit), but the hosting view forwards mouseEntered/mouseExited
    /// when the event carries the real area ID, read through the private
    /// NSWindow accessor; location decides which handler runs.
    func hoverElement(_ e: AXUIElement, entering: Bool) {
        guard let window, let tv = window.contentView else { return }
        guard let area = tv.trackingAreas.first(where: { $0.owner === tv }) else { return }
        let sel = NSSelectorFromString("_trackingAreaIDForTrackingArea:")
        guard window.responds(to: sel) else { return }
        let impl = window.method(for: sel)
        typealias IDFn = @convention(c) (NSObject, Selector, NSTrackingArea) -> Int
        let areaID = unsafeBitCast(impl, to: IDFn.self)(window, sel, area)
        guard let local = windowLocalPoint(axFrame: axFrame(of: e)) else { return }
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

    /// Tap an AX element at its center. AX frames are top-left-origin global
    /// coordinates; the tap flips them to AppKit bottom-left, converts to
    /// window-local, and injects a left-click pair straight into the panel
    /// (window.sendEvent). The nonactivating panel keeps the occlusion-
    /// visible bit on any active Space, which SwiftUI gesture recognition
    /// requires; AXPress does not fire onTapGesture on flattened elements.
    func tapElement(_ e: AXUIElement) {
        // Ordering + clamping: the click needs a key, fully-onscreen window.
        _ = ensureActive(timeout: 2.0)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        // Second ordering pass after the activation settles.
        spinLoop(0.2)
        window?.makeKeyAndOrderFront(nil)
        spinLoop(0.2)
        // Re-clamp fully onscreen: gesture recognition drops synthesized
        // clicks for windows without the occlusion-visible bit.
        if let w = window, let sf = w.screen?.frame {
            var f = w.frame
            if f.minY < sf.minY { f.origin.y = sf.minY + 10 }
            if f.maxY > sf.maxY { f.origin.y = max(sf.minY + 10, sf.maxY - f.height) }
            if f != w.frame {
                w.setFrame(f, display: true)
            }
        }
        if let window {
            let frame = axFrame(of: e)
            let axScreen = CGPoint(x: frame.midX, y: frame.midY)
            let screenHeight = window.screen?.frame.height ?? NSScreen.screens[0].frame.height
            let appKitGlobal = CGPoint(x: axScreen.x, y: screenHeight - axScreen.y)
            let local = window.convertFromScreen(NSRect(origin: appKitGlobal, size: .zero)).origin
            sendMouseEvent(.leftMouseDown, at: local, clickCount: 1)
            spinLoop(0.05)
            sendMouseEvent(.leftMouseUp, at: local, clickCount: 1)
        }
        spinLoop(0.3)
    }

    // MARK: - Menu navigation

    private static func keyEvent(code: CGKeyCode, chars: String) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: chars,
            charactersIgnoringModifiers: chars,
            isARepeat: false,
            keyCode: code
        )
    }

    /// Type text into the key window via posted key events. The field must
    /// already have focus (click it first with tapElement).
    func typeText(_ text: String) {
        for char in text {
            if let ev = Self.keyEvent(code: 0, chars: String(char)) {
                NSApp.postEvent(ev, atStart: false)
            }
            spinLoop(0.05)
        }
        spinLoop(0.3)
    }

    /// True only when this process is real frontmost (not just NSApp.isActive,
    /// which lies under macOS 26 focus-steal prevention) and the window is key.
    func isTrulyFrontmost() -> Bool {
        guard NSApp.isActive, window?.isKeyWindow == true else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return front.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    /// Open a menu and pick an item by label: the experiment-proven route.
    /// AXShowMenu opens the menu; a background thread then walks the app AX
    /// tree for the menu item and AXPresses it, which closes the menu and
    /// runs the item action. Menus need a normal window level: menus from
    /// floating windows dismiss instantly.
    func openMenuAndPick(_ menu: AXUIElement, itemLabel: String) {
        // Menu tracking needs the app frontmost and an activating window:
        // AXShowMenu silently no-ops while background and the nonactivating
        // bit blocks tracking even when active. ensureActive handles the
        // focus-steal prevention; the bit can only be dropped after
        // activation, since it is what reached the active Space while the
        // app was background.
        _ = ensureActive(timeout: 2.0)
        window?.makeKeyAndOrderFront(nil)
        if let panel = window as? NSPanel {
            panel.styleMask.remove(.nonactivatingPanel)
        }
        // macOS 26 focus-steal prevention: NSApp.isActive can be true while
        // another app is still real frontmost, and AXShowMenu silently
        // no-ops then. Gate on verified frontmost, retrying the activation
        // pumps until the window server agrees.
        let pid = ProcessInfo.processInfo.processIdentifier
        let frontGate = Date().addingTimeInterval(10.0)
        while !isTrulyFrontmost() && Date() < frontGate {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            spinLoop(0.3)
        }
        let picker = Thread {
            Thread.sleep(forTimeInterval: 0.2)
            let app = AXUIElementCreateApplication(pid as pid_t)
            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline {
                if let item = Self.findMenuItem(in: app, label: itemLabel) {
                    _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
                    return
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        picker.start()
        _ = AXUIElementPerformAction(menu, "AXShowMenu" as CFString)
        spinLoop(0.5)
    }

    private nonisolated static func findMenuItem(in root: AXUIElement, label: String) -> AXUIElement? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &value) == .success,
           (value as? String) == "AXMenuItem" {
            var title: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXTitleAttribute as CFString, &title) == .success,
               (title as? String) == label {
                return root
            }
        }
        var kidsValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &kidsValue) == .success,
           let kids = kidsValue as? [AXUIElement] {
            for kid in kids {
                if let found = findMenuItem(in: kid, label: label) {
                    return found
                }
            }
        }
        // The application element exposes windows only through AXWindows.
        var winsValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &winsValue) == .success,
           let wins = winsValue as? [AXUIElement] {
            for win in wins {
                if let found = findMenuItem(in: win, label: label) {
                    return found
                }
            }
        }
        return nil
    }
}