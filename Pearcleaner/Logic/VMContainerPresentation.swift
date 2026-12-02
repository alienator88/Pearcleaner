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
}

enum VMContainerPresentation {
    /// Catalog environments share tool names ("Docker", "OrbStack"), so the
    /// backend tells the two apart inside one list.
    static func sectionTitle(for group: VMContainerGroup) -> String {
        group.backend.isEmpty || group.backend == group.tool
            ? group.tool
            : "\(group.tool) (\(group.backend))"
    }

    /// Row order inside one group: size descending (ties by name), any
    /// other option falls back to name order since items carry no dates
    /// or folders.
    static func sortedItems(_ items: [VMContainerGroup.Item], by sortOption: DevSortOption) -> [VMContainerGroup.Item] {
        items.sorted { left, right in
            switch sortOption {
            case .size:
                if left.sizeBytes != right.sizeBytes { return left.sizeBytes > right.sizeBytes }
                return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
            case .name, .age, .folder:
                return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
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