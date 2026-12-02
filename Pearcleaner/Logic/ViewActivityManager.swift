import Foundation
import SwiftUI

/// One in-flight background job owned by a page. Views own the work itself;
/// this registry only tracks that it is running and how far along it is, so
/// the page selector and the bottom status bar can show it.
struct PageActivity: Identifiable, Equatable {
    let id: CurrentPage
    var label: String
    /// 0...1, nil when the job has no meaningful fraction to report.
    /// Never fabricated: a view without a real numerator/denominator stays
    /// indeterminate instead of inventing a percentage.
    var progress: Double?

    /// True when this activity should show as busy without a percentage.
    var isIndeterminate: Bool { progress == nil }
}

/// App-wide registry of what each page is doing in the background.
/// Mirrors the GlobalConsoleManager pattern: one shared MainActor
/// ObservableObject every view can observe without wiring.
///
/// begin/end are reference-counted per page: overlapping jobs on the same
/// page (two brew refreshes, a dev rescan restarting over a cancelled run)
/// keep the activity alive until the last one ends.
@MainActor
final class ViewActivityManager: ObservableObject {
    static let shared = ViewActivityManager()

    @Published private(set) var activities: [CurrentPage: PageActivity] = [:]

    private var refCounts: [CurrentPage: Int] = [:]

    private init() {}

    /// Pages with running work, in a stable order for the status bar.
    var activePages: [CurrentPage] {
        activities.keys.sorted { $0.rawValue < $1.rawValue }
    }

    var isEmpty: Bool { activities.isEmpty }

    /// Registers a job on the page. The first job creates the activity and
    /// sets its label; further overlapping jobs only refresh the label.
    func begin(_ page: CurrentPage, label: String) {
        refCounts[page, default: 0] += 1
        if activities[page] != nil {
            activities[page]?.label = label
        } else {
            activities[page] = PageActivity(id: page, label: label, progress: nil)
        }
    }

    /// Reports real progress, or nil to fall back to indeterminate.
    func update(_ page: CurrentPage, progress: Double?) {
        guard activities[page] != nil else { return }
        activities[page]?.progress = progress.map { min(max($0, 0), 1) }
    }

    /// Ends one job on the page; the activity disappears when the last one
    /// ends. Ending a page with no jobs is a no-op, so a stray end from an
    /// already-cancelled caller cannot clear someone else's activity.
    func end(_ page: CurrentPage) {
        let count = refCounts[page] ?? 0
        guard count > 0 else { return }
        if count == 1 {
            refCounts.removeValue(forKey: page)
            activities.removeValue(forKey: page)
        } else {
            refCounts[page] = count - 1
        }
    }

    func activity(for page: CurrentPage) -> PageActivity? {
        activities[page]
    }
}