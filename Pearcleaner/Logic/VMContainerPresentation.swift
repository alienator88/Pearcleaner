//
//  VMContainerPresentation.swift
//  Pearcleaner
//
//  Pure presentation logic for VM and container sections in the
//  Development list: section titles, row ordering, search filtering and
//  the display group the row list renders. Kept free of SwiftUI so the
//  coverage package can exercise every branch directly.
//

import Foundation
#if canImport(GitCleanupCoverage)
// The SPM coverage package pulls SortDirection from the GitCleanup target
// (SPM forbids one source file in two path:"." targets); the app target
// compiles this file directly alongside Logic/SortDirection.swift.
@testable import GitCleanupCoverage
#endif

/// Sort options shared by the development path list and the VM/container
/// sections that stream into the same list.
enum DevSortOption: String, CaseIterable {
    case name
    case size
    case age
    case folder

    var title: String {
        switch self {
        case .name: return String(localized: "Name")
        case .size: return String(localized: "Size")
        case .age: return String(localized: "Age")
        case .folder: return String(localized: "Folder")
        }
    }

    var systemImage: String {
        switch self {
        case .name: return "textformat"
        case .size: return "number"
        case .age: return "clock"
        case .folder: return "folder"
        }
    }

    /// Direction each key showed before the direction toggle existed:
    /// name/folder were A-to-Z, size was biggest-first, age was oldest-first
    /// (entity rows carry no dates, so they fall back to name order).
    var defaultDirection: SortDirection {
        switch self {
        case .name, .age, .folder: .ascending
        case .size: .descending
        }
    }
}

enum VMContainerPresentation {
    /// One section in the merged Development list: a catalog environment's
    /// measured paths plus, when a VM/container scanner reported content for
    /// the same tool name, its entity groups. Both kinds of rows live under
    /// one header, one collapse state and one aggregate size.
    struct MergedSection: Identifiable, Equatable {
        let name: String
        let icon: String?
        let entries: [DevPathAnalysis]
        let groups: [VMContainerGroup]
        let isVMLoading: Bool

        var id: String { name }

        // The merge key is the tool name, so identity follows it. Groups
        // carry random UUIDs, so structural equality would never match
        // anyway and tests compare sections by name.
        static func == (lhs: MergedSection, rhs: MergedSection) -> Bool {
            lhs.name == rhs.name
        }

        /// Aggregate across path rows and entity rows, the sort key for
        /// the group-level ordering.
        var totalSize: Int64 {
            entries.map(\.sizeBytes).reduce(0, +)
                + groups.flatMap(\.items).map(\.sizeBytes).reduce(0, +)
        }

        /// Newest modification across path rows; entity rows carry no
        /// dates, so they never influence the age sort.
        var newestModified: Date? {
            entries.compactMap(\.modifiedDate).max()
        }

        /// Row count feeding the header badge and the menu count.
        var rowCount: Int {
            entries.count + groups.flatMap(\.items).count
        }

        /// Whether the section has anything to render at all.
        var isEmpty: Bool {
            entries.isEmpty && groups.isEmpty && !isVMLoading
        }

        /// Every catalog path is missing from disk and the VM scanner
        /// reported no entities. Note-only groups do not count as content.
        /// The view parks such sections under the collapsed "Not Found"
        /// bucket at the end.
        var isNotFound: Bool {
            !isVMLoading && !entries.contains { $0.exists } && groups.flatMap(\.items).isEmpty
        }
    }

    /// Merges analyzed environments with the scanner's per-tool groups by
    /// name: a catalog "Docker" environment and the scanner's "Docker" group
    /// become one section. Scanner tools with no catalog environment (UTM,
    /// minikube, Lima) become entity-only sections so they still sort and
    /// filter like any other tool.
    static func mergedSections(
        environments: [DevEnvironmentAnalysis],
        groupsByTool: [String: [VMContainerGroup]],
        loadingTools: [String]
    ) -> [MergedSection] {
        var byName: [String: MergedSection] = [:]

        for environment in environments {
            byName[environment.name] = MergedSection(
                name: environment.name,
                icon: nil,
                entries: environment.entries,
                groups: [],
                isVMLoading: false
            )
        }

        for (tool, groups) in groupsByTool {
            if let existing = byName[tool] {
                byName[tool] = MergedSection(
                    name: existing.name,
                    icon: existing.icon,
                    entries: existing.entries,
                    groups: groups,
                    isVMLoading: false
                )
            } else {
                byName[tool] = MergedSection(
                    name: tool,
                    icon: groups.first?.toolIcon,
                    entries: [],
                    groups: groups,
                    isVMLoading: false
                )
            }
        }

        for tool in loadingTools where byName[tool] == nil {
            byName[tool] = MergedSection(name: tool, icon: nil, entries: [], groups: [], isVMLoading: true)
        }

        return byName.values
            .filter { !$0.isEmpty }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Sections filtered to rows matching a search: paths match on raw path,
    /// entities on name or detail. A section with no matches disappears,
    /// including note-only groups: a hidden note is useless while searching.
    static func filteredSections(
        _ sections: [MergedSection],
        search: String
    ) -> [MergedSection] {
        guard !search.isEmpty else { return sections }
        return sections.compactMap { section in
            let entries = section.entries.filter {
                $0.rawPath.localizedCaseInsensitiveContains(search)
            }
            let groups = section.groups.compactMap { group -> VMContainerGroup? in
                let items = filteredVMItems(group.items, search: search)
                return shouldRenderGroup(group: group, filteredItems: items, searchIsEmpty: false)
                    .map { displayGroup(for: $0, filteredItems: items) }
            }
            guard !entries.isEmpty || !groups.isEmpty else { return nil }
            return MergedSection(
                name: section.name,
                icon: section.icon,
                entries: entries,
                groups: groups,
                isVMLoading: section.isVMLoading
            )
        }
    }
    /// Catalog environments share tool names ("Docker", "OrbStack"), so the
    /// backend tells the two apart inside one list.
    static func sectionTitle(for group: VMContainerGroup) -> String {
        group.backend.isEmpty || group.backend == group.tool
            ? group.tool
            : "\(group.tool) (\(group.backend))"
    }

    /// Row order inside one group. Size follows the direction; ties keep
    /// name ascending in both directions. Any other option falls back to
    /// name order since items carry no dates or folders.
    static func sortedItems(
        _ items: [VMContainerGroup.Item],
        by sortOption: DevSortOption,
        direction: SortDirection = .ascending
    ) -> [VMContainerGroup.Item] {
        items.sorted { left, right in
            switch sortOption {
            case .size:
                if left.sizeBytes != right.sizeBytes {
                    return direction.applied(to: left.sizeBytes < right.sizeBytes)
                }
                return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
            case .name, .age, .folder:
                return direction.applied(to: left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending)
            }
        }
    }

    /// Rows matching a search string. Empty search keeps every row.
    static func filteredVMItems(_ items: [VMContainerGroup.Item], search: String) -> [VMContainerGroup.Item] {
        guard !search.isEmpty else { return items }
        return items.filter {
            $0.name.localizedCaseInsensitiveContains(search)
                || $0.detail?.localizedCaseInsensitiveContains(search) ?? false
        }
    }

    /// The group a VM section renders after search filtering: the original
    /// when nothing was filtered out, otherwise a trimmed copy, so UUIDs
    /// stay stable when the filter keeps everything.
    static func displayGroup(
        for group: VMContainerGroup,
        filteredItems: [VMContainerGroup.Item]
    ) -> VMContainerGroup {
        filteredItems.count == group.items.count ? group : VMContainerGroup(
            tool: group.tool,
            toolIcon: group.toolIcon,
            backend: group.backend,
            items: filteredItems,
            note: group.note
        )
    }

    /// Whether a tool's groups contain something worth rendering at all:
    /// any visible row after filtering, or a note-only empty group while
    /// no search is active.
    static func shouldRenderGroup(
        group: VMContainerGroup,
        filteredItems: [VMContainerGroup.Item],
        searchIsEmpty: Bool
    ) -> VMContainerGroup? {
        !filteredItems.isEmpty
            || (searchIsEmpty && group.items.isEmpty && group.note != nil)
            ? group
            : nil
    }

    /// Tools that reported at least one group during the scan; feeds the
    /// "N tools detected" console summary.
    static func detectedToolCount(for groupsByTool: [String: [VMContainerGroup]]) -> Int {
        groupsByTool.values.filter { !$0.isEmpty }.count
    }
}