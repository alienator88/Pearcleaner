//
//  AXDriver.swift
//  PearcleanerTests
//
//  Cross-process AX driver for the interaction battery. Compiled at
//  runtime by InteractionHarness into a per-user cache and invoked as a
//  subprocess: macOS publishes an app's AX tree to other processes, but
//  own-pid queries return nothing while the app is background, so the
//  test host asks this tool to press, type and probe its own windows.
//
//  Invoked as (winPrefix "-" means no window filter):
//    axdriver press <pid> <win> <label>            -> OK|FAIL|MISSING
//    axdriver press-role <pid> <win> <role> <label> -> OK|FAIL|MISSING
//    axdriver frame <pid> <win> <label>            -> FRAME x y w h
//    axdriver type <pid> <win> <label> <text>      -> OK|FAIL|MISSING
//    axdriver type-placeholder <pid> <win> <ph> <text>
//    axdriver exists <pid> <win> <label>           -> OK|MISSING
//    axdriver count <pid> <win> <label>            -> COUNT <n>
//    axdriver value <pid> <win> <label>            -> VALUE <s>
//
//  Label matching: press/frame/exists/count/value use substring match on
//  AXTitle, AXDescription or AXValue; press-role and type additionally
//  require an exact role. The window filter scopes every search to the
//  harness window so the app's scene window (same pid, ordered out)
//  cannot shadow results. The driver never activates the host and posts
//  no events; every operation is a direct AX attribute write or action,
//  which works while the host is background (probed).
//
//  Compiled as a top-level-code CLI (the switch at the bottom is main).
//

import Foundation
import AppKit
import ApplicationServices

func attrString(_ name: String, of e: AXUIElement) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
    return v as? String
}

func label(_ e: AXUIElement) -> String {
    attrString(kAXTitleAttribute as String, of: e)
        ?? attrString(kAXDescriptionAttribute as String, of: e)
        ?? attrString(kAXValueAttribute as String, of: e)
        ?? ""
}

func roleOf(_ e: AXUIElement) -> String {
    attrString(kAXRoleAttribute as String, of: e) ?? ""
}

func children(_ e: AXUIElement) -> [AXUIElement] {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success,
          let kids = v as? [AXUIElement] else { return [] }
    return kids
}

func collect(_ e: AXUIElement, depth: Int, into out: inout [AXUIElement]) {
    guard depth < 24 else { return }
    out.append(e)
    for kid in children(e) { collect(kid, depth: depth + 1, into: &out) }
}

func windows(ofApp app: AXUIElement) -> [AXUIElement] {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success,
          let wins = v as? [AXUIElement] else { return [] }
    return wins
}

func elements(pid: pid_t, windowPrefix: String?) -> [AXUIElement] {
    let app = AXUIElementCreateApplication(pid)
    var result: [AXUIElement] = []
    for win in windows(ofApp: app) {
        if let windowPrefix, !label(win).hasPrefix(windowPrefix) { continue }
        collect(win, depth: 0, into: &result)
    }
    return result
}

func findElements(pid: pid_t, windowPrefix: String?, labelNeedle: String) -> [AXUIElement] {
    elements(pid: pid, windowPrefix: windowPrefix)
        .filter { label($0).contains(labelNeedle) }
}

/// Role-exact, label-exact (confirm-sheet buttons share labels with rows).
func findRoleElements(pid: pid_t, windowPrefix: String?, role: String, exactLabel: String) -> [AXUIElement] {
    findElements(pid: pid, windowPrefix: windowPrefix, labelNeedle: exactLabel)
        .filter { roleOf($0) == role && label($0) == exactLabel }
}

/// Text-input elements whose label contains the needle.
func findFieldsByLabel(pid: pid_t, windowPrefix: String?, labelNeedle: String) -> [AXUIElement] {
    findElements(pid: pid, windowPrefix: windowPrefix, labelNeedle: labelNeedle)
        .filter { roleOf($0) == "AXTextField" || roleOf($0) == "AXSearchField" }
}

/// SwiftUI may publish the prompt as title, description, or placeholder.
func findFieldsByPlaceholder(pid: pid_t, windowPrefix: String?, placeholder: String) -> [AXUIElement] {
    elements(pid: pid, windowPrefix: windowPrefix)
        .filter { el in
            guard roleOf(el) == "AXTextField" || roleOf(el) == "AXSearchField" else { return false }
            let candidates = [
                attrString(kAXPlaceholderValueAttribute as String, of: el),
                attrString(kAXDescriptionAttribute as String, of: el),
                attrString(kAXTitleAttribute as String, of: el)
            ].compactMap { $0 }.filter { !$0.isEmpty }
            return candidates.contains { $0.localizedCaseInsensitiveContains(placeholder) }
        }
}

func deepTreeProbe(pid: pid_t, windowPrefix: String?) -> String {
    let app = AXUIElementCreateApplication(pid)
    let targets = windows(ofApp: app).filter { window in
        guard let windowPrefix else { return true }
        return label(window).hasPrefix(windowPrefix)
    }
    var visited = 0
    var maxDepth = 0
    var truncated = false
    var candidates: [String] = []

    func walk(_ element: AXUIElement, depth: Int) {
        guard visited < 1500 else {
            truncated = true
            return
        }
        visited += 1
        maxDepth = max(maxDepth, depth)
        let role = roleOf(element)
        let subrole = attrString(kAXSubroleAttribute as String, of: element) ?? ""
        let title = attrString(kAXTitleAttribute as String, of: element) ?? ""
        let description = attrString(kAXDescriptionAttribute as String, of: element) ?? ""
        let placeholder = attrString(kAXPlaceholderValueAttribute as String, of: element) ?? ""
        if role.localizedCaseInsensitiveContains("text")
            || role.localizedCaseInsensitiveContains("search")
            || role.localizedCaseInsensitiveContains("field")
            || role.localizedCaseInsensitiveContains("button")
            || role == "AXDialog"
            || role == "AXSheet"
            || role == "AXWindow"
            || !placeholder.isEmpty
            || title.localizedCaseInsensitiveContains("search")
            || description.localizedCaseInsensitiveContains("search") {
            if candidates.count < 40 {
                var details: [String] = []
                if !title.isEmpty { details.append("title=\(title)") }
                if !subrole.isEmpty { details.append("subrole=\(subrole)") }
                if !description.isEmpty { details.append("description=\(description)") }
                if !placeholder.isEmpty { details.append("placeholder=\(placeholder)") }
                let rendered = String(details.joined(separator: ",").prefix(240))
                candidates.append("d\(depth):\(role):\(rendered)")
            }
        }
        let descendants = children(element)
        if depth >= 64 {
            truncated = truncated || !descendants.isEmpty
            return
        }
        for child in descendants {
            guard visited < 1500 else {
                truncated = true
                break
            }
            walk(child, depth: depth + 1)
        }
    }

    for window in targets {
        walk(window, depth: 0)
    }
    return "nodes=\(visited) maxDepth=\(maxDepth) truncated=\(truncated) targets=\(targets.count) candidates=[\(candidates.joined(separator: " | "))]"
}

/// Menu items live in an ephemeral AXMenu that publishes as its own window
/// (not under the harness window), so the pick searches the whole app.
func findMenuItem(pid: pid_t, title: String) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    var hits: [AXUIElement] = []
    for win in windows(ofApp: app) {
        var tree: [AXUIElement] = []
        collect(win, depth: 0, into: &tree)
        for el in tree where roleOf(el) == "AXMenuItem" && label(el) == title {
            hits.append(el)
        }
    }
    return hits.first
}

/// Element frame in AX screen space (top-left origin).
func axFrame(of e: AXUIElement) -> CGRect {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &v) == .success,
          let rawPos = v else { return .zero }
    var pos = CGPoint.zero
    AXValueGetValue(unsafeBitCast(rawPos, to: AXValue.self), .cgPoint, &pos)
    var sv: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv) == .success,
          let rawSize = sv else { return .zero }
    var size = CGSize.zero
    AXValueGetValue(unsafeBitCast(rawSize, to: AXValue.self), .cgSize, &size)
    return CGRect(origin: pos, size: size)
}

let args = CommandLine.arguments
guard args.count >= 4, let pid = pid_t(args[2]) else {
    FileHandle.standardError.write("usage: axdriver <route> <pid> <winPrefix|-> [args]\n".data(using: .utf8)!)
    exit(64)
}
let route = args[1]

// Every controlling process needs its own Accessibility trust; the host's
// grant does not transfer to this binary. Fail fast without prompting so
// the harness can surface one clean prompt via the trust route instead
// of a prompt storm from dozens of subprocess calls.
if route != "trust" && !AXIsProcessTrusted() {
    print("UNTRUSTED")
    exit(3)
}

let winPrefix = args[3] == "-" ? nil : args[3]
let rest = Array(args.dropFirst(4))

func actionSummary(_ e: AXUIElement) -> String {
    var names: CFArray?
    let result = AXUIElementCopyActionNames(e, &names)
    let values = names as? [String] ?? []
    return "\(result) [\(values.joined(separator: ","))]"
}

func ancestorSummary(_ element: AXUIElement) -> String {
    var current = element
    var summaries: [String] = []
    for _ in 0..<4 {
        var rawParent: CFTypeRef?
        guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &rawParent) == .success,
              let rawParent else { break }
        let parent = unsafeBitCast(rawParent, to: AXUIElement.self)
        let role = roleOf(parent)
        let subrole = attrString(kAXSubroleAttribute as String, of: parent) ?? ""
        let title = attrString(kAXTitleAttribute as String, of: parent) ?? ""
        var details = ["role=\(role)"]
        if !subrole.isEmpty { details.append("subrole=\(subrole)") }
        if !title.isEmpty { details.append("title=\(title)") }
        if role == "AXDialog" || role == "AXSheet" || (role == "AXWindow" && !subrole.isEmpty) {
            details.append("actions=\(actionSummary(parent))")
        }
        summaries.append(details.joined(separator: ","))
        current = parent
    }
    return summaries.joined(separator: " | ")
}

func targetIsPresent(role: String, exactLabel: String) -> Bool {
    elements(pid: pid, windowPrefix: winPrefix)
        .contains { roleOf($0) == role && label($0) == exactLabel }
}

func perform(_ el: AXUIElement) -> Never {
    let role = roleOf(el)
    let title = attrString(kAXTitleAttribute as String, of: el) ?? ""
    let description = attrString(kAXDescriptionAttribute as String, of: el) ?? ""
    let targetLabel = label(el)
    let actions = actionSummary(el)
    let r = AXUIElementPerformAction(el, kAXPressAction as CFString)
    if r == .success {
        print("OK")
    } else {
        // SwiftUI alert buttons can disappear even when AXPress returns an error.
        let deadline = Date().addingTimeInterval(0.4)
        while Date() < deadline {
            if !targetIsPresent(role: role, exactLabel: targetLabel) {
                print("OK")
                exit(0)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        let ancestors = ancestorSummary(el)
        print("FAIL \(r) role=\(role) title=\(title) description=\(description) actions=\(actions) ancestors=[\(ancestors)]")
        print("AXTREE \(deepTreeProbe(pid: pid, windowPrefix: winPrefix))")
    }
    exit(r == .success ? 0 : 1)
}

func missing() -> Never {
    print("MISSING")
    exit(2)
}

func typeInto(_ field: AXUIElement, _ text: String) -> Never {
    // AXFocused must be set first for SwiftUI to observe the AXValue change.
    let focusResult = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    usleep(200_000)
    let valueResult = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString)
    var rawValue: CFTypeRef?
    let readResult = AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &rawValue)
    let readback = readResult == .success ? (rawValue as? String ?? String(describing: rawValue)) : "error \(readResult)"
    print(valueResult == .success
        ? "OK value=\(readback)"
        : "FAIL focus=\(focusResult) value=\(valueResult) readback=\(readback)")
    exit(valueResult == .success ? 0 : 1)
}

switch route {
case "press":
    guard rest.count >= 1 else { exit(64) }
    guard let el = findElements(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[0]).first else { missing() }
    perform(el)

case "press-role":
    guard rest.count >= 2 else { exit(64) }
    let candidates = findElements(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[1])
    guard let el = candidates.first(where: { roleOf($0) == rest[0] && label($0) == rest[1] }) else {
        let app = AXUIElementCreateApplication(pid)
        let windowLabels = windows(ofApp: app).map { label($0) }.joined(separator: " | ")
        let candidateLabels = candidates.map { "\(roleOf($0)):\(label($0))" }.joined(separator: " | ")
        print("MISSING exact-role=\(rest[0]) label=\(rest[1]) windows=[\(windowLabels)] candidates=[\(candidateLabels)]")
        exit(2)
    }
    perform(el)

case "frame":
    guard rest.count >= 1 else { exit(64) }
    guard let el = findElements(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[0]).first else { missing() }
    let f = axFrame(of: el)
    print("FRAME \(f.minX) \(f.minY) \(f.width) \(f.height)")

case "type":
    guard rest.count >= 2 else { exit(64) }
    guard let field = findFieldsByLabel(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[0]).first else { missing() }
    typeInto(field, rest[1])

case "type-placeholder":
    guard rest.count >= 2 else { exit(64) }
    let fields = findFieldsByPlaceholder(pid: pid, windowPrefix: winPrefix, placeholder: rest[0])
    guard let field = fields.first else {
        let details = elements(pid: pid, windowPrefix: winPrefix)
            .filter { roleOf($0) == "AXTextField" || roleOf($0) == "AXSearchField" }
            .map { el in
                "role=\(roleOf(el)) title=\(attrString(kAXTitleAttribute as String, of: el) ?? "<nil>") " +
                "description=\(attrString(kAXDescriptionAttribute as String, of: el) ?? "<nil>") " +
                "placeholder=\(attrString(kAXPlaceholderValueAttribute as String, of: el) ?? "<nil>")"
            }.joined(separator: " | ")
        print("MISSING fields=[\(details)]")
        exit(2)
    }
    typeInto(field, rest[1])

case "tree":
    let app = AXUIElementCreateApplication(pid)
    let windowLabels = windows(ofApp: app).map { label($0) }.joined(separator: " | ")
    print("TREE windows=[\(windowLabels)] \(deepTreeProbe(pid: pid, windowPrefix: winPrefix))")

case "exists":
    guard rest.count >= 1 else { exit(64) }
    let found = !findElements(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[0]).isEmpty
    print(found ? "OK" : "MISSING")
    exit(found ? 0 : 2)

case "count":
    guard rest.count >= 1 else { exit(64) }
    print("COUNT \(findElements(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[0]).count)")

case "value":
    guard rest.count >= 1 else { exit(64) }
    guard let el = findElements(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[0]).first else { missing() }
    print("VALUE \(attrString(kAXValueAttribute as String, of: el) ?? "")")

case "menu":
    // Menu tracking needs the host frontmost (AXShowMenu no-ops while
    // background); the harness only invokes this route behind the
    // frontmost opt-in, after activating the host. The pick happens from
    // a background thread after the menu opens, the way menu tracking
    // works.
    guard rest.count >= 2 else { exit(64) }
    guard let menu = findRoleElements(pid: pid, windowPrefix: winPrefix, role: "AXMenuButton", exactLabel: rest[0]).first
        ?? findElements(pid: pid, windowPrefix: winPrefix, labelNeedle: rest[0]).first else { missing() }
    let itemTitle = rest[1]
    let picker = Thread {
        Thread.sleep(forTimeInterval: 0.3)
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if let item = findMenuItem(pid: pid, title: itemTitle) {
                _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
    picker.start()
    var r = AXUIElementPerformAction(menu, "AXShowMenu" as CFString)
    if r != .success {
        // macOS 26 SwiftUI menus surface as AXPopUpButton, which rejects
        // AXShowMenu (kAXErrorActionUnsupported). Pressing opens the same
        // menu, and this route only runs while the host is frontmost.
        r = AXUIElementPerformAction(menu, kAXPressAction as CFString)
    }
    Thread.sleep(forTimeInterval: 1.0)
    // Raw code rides along so a CI skip log says why (cannotComplete vs
    // actionUnsupported vs failure) instead of a bare FAIL.
    print(r == .success ? "OK" : "FAIL \(r.rawValue)")
    exit(r == .success ? 0 : 1)

case "trust":
    // Prompt once and wait (bounded) for the user to toggle the binary on
    // in System Settings; every other route just fails fast.
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    if AXIsProcessTrusted() {
        print("GRANTED")
        exit(0)
    }
    _ = AXIsProcessTrustedWithOptions(options)
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline {
        if AXIsProcessTrusted() {
            print("GRANTED")
            exit(0)
        }
        Thread.sleep(forTimeInterval: 0.5)
    }
    print("DENIED")
    exit(3)

default:
    FileHandle.standardError.write("unknown route \(route)\n".data(using: .utf8)!)
    exit(64)
}