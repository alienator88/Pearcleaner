//
//  SortDirection.swift
//  Pearcleaner
//
//  Shared ascending/descending direction for every sort in the app. Sort
//  keys (name, size, date, ...) stay where they are; this only decides which
//  end of the sorted list the largest entry lands on. Pure Foundation so the
//  SPM coverage harnesses can compile it too.
//

import Foundation

/// Ascending or descending. String raw value lets @AppStorage persist it
/// the same way the String-raw sort enums already do.
enum SortDirection: String, CaseIterable, Hashable {
    case ascending
    case descending

    var localizedName: String {
        switch self {
        case .ascending: String(localized: "Ascending")
        case .descending: String(localized: "Descending")
        }
    }

    // Direction arrows match macOS Finder column headers: ↑ = ascending,
    // ↓ = descending. Short glyphs keep menu entries compact in every
    // language.
    var arrow: String {
        switch self {
        case .ascending: "↑"
        case .descending: "↓"
        }
    }

    /// SF Symbol for the toggle button. chevron.up and chevron.down share
    /// the same narrow frame so the toolbar width never jumps when the
    /// direction flips.
    var systemImage: String {
        switch self {
        case .ascending: "chevron.up"
        case .descending: "chevron.down"
        }
    }

    /// Flips the direction. The toggle button's entire action.
    var toggled: SortDirection {
        self == .ascending ? .descending : .ascending
    }

    /// Applies the direction to a key comparison: pass what the ascending
    /// comparator decided, get the order the UI should show.
    func applied(to ascendingResult: Bool) -> Bool {
        self == .ascending ? ascendingResult : !ascendingResult
    }

    /// Sorts with the direction applied. Descending = the ascending
    /// comparator with its arguments swapped, so equal keys stay equal
    /// (both comparisons false) and the ordering stays a strict weak
    /// ordering instead of asserting both entries come before each other.
    /// Single-key comparators only: multi-key comparators with pins or
    /// tiebreaks must apply the direction to the primary comparison via
    /// applied(to:) and keep pins and tiebreaks outside, otherwise the
    /// swap flips those too.
    func sorted<T>(_ entries: [T], by areInAscendingOrder: (T, T) -> Bool) -> [T] {
        switch self {
        case .ascending: entries.sorted(by: areInAscendingOrder)
        case .descending: entries.sorted(by: { areInAscendingOrder($1, $0) })
        }
    }
}