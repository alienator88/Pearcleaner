//
//  ScanQueue.swift
//  Pearcleaner
//

import Foundation

// Queued scan request. Carries everything needed to run the scan and render
// the queue row without touching the view model's live scan state.
struct ScanQueueItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let target: URL
    let isFullDisk: Bool
    let withPrivilege: Bool
    let maxDepth: Int

    var displayName: String {
        target.path == "/" ? String(localized: "Full Disk") : target.lastPathComponent
    }
}

// Serial scan queue for Space Lens targets. Enqueued folders run one at a
// time breadth-first; the current item holds the queue slot until the view
// model reports it finished (complete or cancelled), then the next item
// pumps automatically. The starter closure is owned by the view model so
// queue state stays UI-observable while scan execution stays with the scanner.
@MainActor
final class ScanQueue: ObservableObject {
    @Published private(set) var items: [ScanQueueItem] = []
    @Published private(set) var current: ScanQueueItem?

    var starter: ((ScanQueueItem) -> Void)?

    // Every scan that starts claims the slot, not just queue-pumped ones:
    // a direct restart (Resume, level change) must also own it, or pending
    // items would strand when that scan lands without freeing the slot.
    func claim(_ item: ScanQueueItem) {
        current = item
    }

    // A scan parked on the permission wait owns the slot but never runs a
    // task, so nothing would ever free it. The user's cancel releases the
    // slot so the queue keeps draining.
    func abandonCurrent() {
        guard current != nil else { return }
        current = nil
        pumpIfIdle()
    }

    func enqueue(target: URL, isFullDisk: Bool, withPrivilege: Bool = false, maxDepth: Int) {
        guard !contains(target: target, withPrivilege: withPrivilege, maxDepth: maxDepth) else { return }
        items.append(ScanQueueItem(id: UUID(), target: target, isFullDisk: isFullDisk,
                                   withPrivilege: withPrivilege, maxDepth: maxDepth))
        pumpIfIdle()
    }

    private func pumpIfIdle() {
        guard current == nil, let next = items.first else { return }
        items.removeFirst()
        current = next
        starter?(next)
    }

    // View model reports the active scan landed (complete or cancelled);
    // clearing current here lets the next pending item start immediately.
    func finishCurrent() {
        guard current != nil else { return }
        current = nil
        pumpIfIdle()
    }

    // Pending rows only; cancelling the active item goes through the view
    // model, which owns the running scan task.
    func remove(_ item: ScanQueueItem) {
        items.removeAll { $0.id == item.id }
    }

    func clearPending() {
        items.removeAll()
    }

    func contains(target: URL, withPrivilege: Bool, maxDepth: Int) -> Bool {
        let matches: (ScanQueueItem) -> Bool = {
            $0.target.standardizedFileURL == target.standardizedFileURL
                && $0.withPrivilege == withPrivilege
                && $0.maxDepth == maxDepth
        }
        if current.map(matches) == true { return true }
        return items.contains(where: matches)
    }
}
