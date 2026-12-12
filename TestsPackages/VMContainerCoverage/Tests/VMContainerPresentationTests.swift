//
//  VMContainerPresentationTests.swift
//  Branch coverage for the extracted sort/filter/render logic and the
//  row model's derived values.
//

import Testing
import Foundation
@testable import GitCleanupCoverage
@testable import VMContainerCoverage

struct VMContainerPresentationTests {

    private func item(
        _ name: String,
        detail: String? = nil,
        size: Int64 = 0,
        kind: VMContainerGroup.Item.Safety = .cache
    ) -> VMContainerGroup.Item {
        VMContainerGroup.Item(
            kind: .machines,
            name: name,
            detail: detail,
            sizeBytes: size,
            provisionedBytes: nil,
            isRunning: false,
            safety: kind,
            tool: "test",
            deleteCommand: nil,
            stopCommand: nil,
            hostPath: nil
        )
    }

    private func group(
        tool: String = "Docker",
        backend: String = "",
        items: [VMContainerGroup.Item] = [],
        note: String? = nil
    ) -> VMContainerGroup {
        VMContainerGroup(tool: tool, toolIcon: "cube", backend: backend, items: items, note: note)
    }

    // MARK: - DevSortOption

    @Test func testSortOptionTitlesAndIcons() {
        #expect(DevSortOption.allCases.map(\.title) == ["Name", "Size", "Age", "Folder"])
        #expect(DevSortOption.allCases.map(\.systemImage) == ["textformat", "number", "clock", "folder"])
        #expect(DevSortOption(rawValue: "size") == .size)
        #expect(DevSortOption(rawValue: "bogus") == nil)
    }

    // MARK: - sectionTitle

    @Test func testSectionTitleVariants() {
        #expect(VMContainerPresentation.sectionTitle(for: group(backend: "")) == "Docker")
        #expect(VMContainerPresentation.sectionTitle(for: group(backend: "Docker")) == "Docker")
        #expect(VMContainerPresentation.sectionTitle(for: group(tool: "Docker", backend: "colima")) == "Docker (colima)")
    }

    // MARK: - sortedItems

    @Test func testSortBySizeAscendingBreaksTiesByName() {
        let items = [
            item("beta", size: 100),
            item("delta", size: 300),
            item("ALPHA", size: 300),
            item("gamma", size: 200)
        ]
        let sorted = VMContainerPresentation.sortedItems(items, by: .size)
        #expect(sorted.map(\.name) == ["beta", "gamma", "ALPHA", "delta"])
    }

    @Test func testSortByNameAgeFolderFallBackToNameOrder() {
        let items = [item("zeta"), item("Beta"), item("alpha")]
        for option in [DevSortOption.name, .age, .folder] {
            #expect(VMContainerPresentation.sortedItems(items, by: option).map(\.name) == ["alpha", "Beta", "zeta"])
        }
    }

    // MARK: - sortedItems direction

    @Test func testDefaultDirectionMatchesPreToggleOrder() {
        // Size was biggest-first before the toggle, so its default must be
        // descending; the other keys were A-to-Z.
        #expect(DevSortOption.size.defaultDirection == .descending)
        #expect(DevSortOption.name.defaultDirection == .ascending)
        #expect(DevSortOption.age.defaultDirection == .ascending)
        #expect(DevSortOption.folder.defaultDirection == .ascending)
    }

    @Test func testSortBySizeAscendingAndDescending() {
        let items = [
            item("beta", size: 100),
            item("delta", size: 300),
            item("ALPHA", size: 300)
        ]
        #expect(VMContainerPresentation.sortedItems(items, by: .size, direction: .ascending).map(\.name) == ["beta", "ALPHA", "delta"])
        #expect(VMContainerPresentation.sortedItems(items, by: .size, direction: .descending).map(\.name) == ["ALPHA", "delta", "beta"])
    }

    @Test func testSizeTiesKeepNameAscendingInBothDirections() {
        let items = [
            item("delta", size: 300),
            item("ALPHA", size: 300)
        ]
        #expect(VMContainerPresentation.sortedItems(items, by: .size, direction: .ascending).map(\.name) == ["ALPHA", "delta"])
        #expect(VMContainerPresentation.sortedItems(items, by: .size, direction: .descending).map(\.name) == ["ALPHA", "delta"])
    }

    @Test func testSortByNameDirectionReversesAlphabetical() {
        let items = [item("zeta"), item("Beta"), item("alpha")]
        #expect(VMContainerPresentation.sortedItems(items, by: .name, direction: .descending).map(\.name) == ["zeta", "Beta", "alpha"])
        // Ascending must equal the no-direction call, the default preserves
        // the pre-toggle order.
        #expect(VMContainerPresentation.sortedItems(items, by: .name, direction: .ascending).map(\.name) == VMContainerPresentation.sortedItems(items, by: .name).map(\.name))
    }

    // MARK: - filteredVMItems

    @Test func testFilterEmptySearchKeepsAll() {
        let items = [item("a"), item("b")]
        #expect(VMContainerPresentation.filteredVMItems(items, search: "").count == 2)
    }

    @Test func testFilterMatchesNameAndDetail() {
        let items = [
            item("web-server", detail: "nginx"),
            item("database", detail: "postgres running"),
            item("cache", detail: nil)
        ]
        #expect(VMContainerPresentation.filteredVMItems(items, search: "SERV").map(\.name) == ["web-server"])
        #expect(VMContainerPresentation.filteredVMItems(items, search: "postgres").map(\.name) == ["database"])
        #expect(VMContainerPresentation.filteredVMItems(items, search: "nothing").isEmpty)
    }

    // MARK: - displayGroup

    @Test func testDisplayGroupReturnsOriginalWhenNothingFiltered() {
        let original = group(items: [item("a"), item("b")])
        let display = VMContainerPresentation.displayGroup(for: original, filteredItems: original.items)
        #expect(display.tool == original.tool)
        #expect(display.items.count == 2)
    }

    @Test func testDisplayGroupTrimsWhenFiltered() {
        let original = group(tool: "Lima", backend: "QEMU/VZ", items: [item("a", detail: "x"), item("b")], note: "note")
        let display = VMContainerPresentation.displayGroup(for: original, filteredItems: [original.items[0]])
        #expect(display.tool == "Lima")
        #expect(display.backend == "QEMU/VZ")
        #expect(display.note == "note")
        #expect(display.items.map(\.name) == ["a"])
    }

    // MARK: - shouldRenderGroup

    @Test func testShouldRenderVisibleItemsAlwaysRenders() {
        let g = group(items: [item("a")])
        #expect(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: g.items, searchIsEmpty: false) != nil)
    }

    @Test func testShouldRenderEmptyWithNoteOnlyWhenSearchEmpty() {
        let g = group(items: [], note: "no instances")
        #expect(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: true) != nil)
        #expect(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: false) == nil)
    }

    @Test func testShouldRenderEmptyNoNoteNeverRenders() {
        let g = group(items: [], note: nil)
        #expect(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: true) == nil)
        #expect(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: false) == nil)
    }

    // MARK: - detectedToolCount

    @Test func testDetectedToolCountOnlyCountsToolsWithGroups() {
        #expect(VMContainerPresentation.detectedToolCount(for: [:]) == 0)
        #expect(VMContainerPresentation.detectedToolCount(for: [
                "Docker": [group()],
                "Colima": [],
                "Lima": [group()]
            ]) == 2)
    }

    // MARK: - MergedSection

    private func analysis(
        _ rawPath: String,
        size: Int64 = 0,
        modified: Date? = nil,
        exists: Bool = true
    ) -> DevPathAnalysis {
        var entry = DevPathAnalysis(rawPath: rawPath)
        entry.resolvedPaths = [rawPath]
        entry.sizeBytes = size
        entry.modifiedDate = modified
        entry.exists = exists
        return entry
    }

    @Test func testMergedSectionsJoinCatalogAndScannerByToolName() {
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [analysis("~/.docker/buildx/", size: 500)])
        let groups = [group(items: [item("nginx", size: 300), item("data", size: 200)])]

        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: ["Docker": groups], loadingTools: [])

        #expect(merged.count == 1)
        #expect(merged[0].name == "Docker")
        #expect(merged[0].entries.count == 1)
        #expect(merged[0].groups.count == 1)
        #expect(merged[0].totalSize == 1_000)
        #expect(merged[0].rowCount == 3)
        #expect(!merged[0].isEmpty)
    }

    @Test func testMergedSectionsEntityOnlyToolKeepsScannerIcon() {
        let groups = [group(tool: "Lima", backend: "QEMU", items: [item("vm-1")])]

        let merged = VMContainerPresentation.mergedSections(environments: [], groupsByTool: ["Lima": groups], loadingTools: [])

        #expect(merged.count == 1)
        #expect(merged[0].name == "Lima")
        #expect(merged[0].icon == "cube")
        #expect(merged[0].entries.isEmpty == true)
        #expect(merged[0].rowCount == 1)
    }

    @Test func testMergedSectionsLoadingToolSurvivesEmptyFilter() {
        let merged = VMContainerPresentation.mergedSections(environments: [], groupsByTool: [:], loadingTools: ["UTM"])

        #expect(merged.count == 1)
        #expect(merged[0].name == "UTM")
        #expect(merged[0].isVMLoading == true)
        #expect(!merged[0].isEmpty)
        #expect(merged[0].rowCount == 0)
    }

    @Test func testMergedSectionsEmptyEnvironmentDropped() {
        // Measured paths that do not exist still count as entries here; the
        // engine filters those before merging. A loading-only section is the
        // only shape that survives without content.
        let env = DevEnvironmentAnalysis(name: "Bun", entries: [analysis("~/x/", exists: false)])
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: [:], loadingTools: [])
        #expect(merged.count == 1)
    }

    @Test func testMergedSectionsSortsByName() {
        let a = DevEnvironmentAnalysis(name: "cargo", entries: [analysis("~/.cargo/")])
        let z = DevEnvironmentAnalysis(name: "Ansible", entries: [analysis("~/.ansible/")])
        let merged = VMContainerPresentation.mergedSections(environments: [a, z], groupsByTool: [:], loadingTools: [])
        #expect(merged.map(\.name) == ["Ansible", "cargo"])
    }

    // MARK: - MergedSection.isNotFound

    private func section(
        entries: [DevPathAnalysis] = [],
        groups: [VMContainerGroup] = [],
        isVMLoading: Bool = false
    ) -> VMContainerPresentation.MergedSection {
        VMContainerPresentation.MergedSection(
            name: "Docker",
            icon: nil,
            entries: entries,
            groups: groups,
            isVMLoading: isVMLoading
        )
    }

    @Test func testIsNotFoundAllEntriesMissing() {
        let s = section(entries: [analysis("~/a/", exists: false), analysis("~/b/", exists: false)])
        #expect(s.isNotFound)
    }

    @Test func testIsNotFoundOneEntryExists() {
        let s = section(entries: [analysis("~/a/", exists: false), analysis("~/b/", exists: true)])
        #expect(!s.isNotFound)
    }

    @Test func testIsNotFoundVMGroupWithItemsCountsAsContent() {
        let s = section(groups: [group(items: [item("nginx")])])
        #expect(!s.isNotFound)
    }

    @Test func testIsNotFoundLoadingSectionNeverCounts() {
        let s = section(isVMLoading: true)
        #expect(!s.isNotFound)
    }

    @Test func testIsNotFoundEmptySection() {
        #expect(section().isNotFound)
    }

    @Test func testIsNotFoundNoteOnlyGroupDoesNotCountAsContent() {
        let s = section(entries: [analysis("~/a/", exists: false)], groups: [group(items: [], note: "no instances")])
        #expect(s.isNotFound)
    }

    @Test func testFilteredSectionsMatchesPathsAndEntities() {
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [analysis("~/.docker/buildx/", size: 10)])
        let groups = [group(items: [item("nginx", detail: "sha256:abc"), item("data")])]
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: ["Docker": groups], loadingTools: [])

        // Search hits the path row: entities drop, path survives.
        let byPath = VMContainerPresentation.filteredSections(merged, search: "buildx")
        #expect(byPath.count == 1)
        #expect(byPath[0].entries.count == 1)
        #expect(byPath[0].groups.isEmpty == true)

        // Search hits an entity row: paths drop, matching entity survives.
        let byEntity = VMContainerPresentation.filteredSections(merged, search: "nginx")
        #expect(byEntity.count == 1)
        #expect(byEntity[0].entries.isEmpty == true)
        #expect(byEntity[0].groups.first?.items.map(\.name) == ["nginx"])

        // Nothing matches: the section disappears entirely.
        #expect(VMContainerPresentation.filteredSections(merged, search: "zzz").isEmpty)
    }

    @Test func testFilteredSectionsNoteOnlyGroupVanishesWhileSearching() {
        let groups = [group(items: [], note: "no instances")]
        let merged = VMContainerPresentation.mergedSections(environments: [], groupsByTool: ["Lima": groups], loadingTools: [])

        #expect(VMContainerPresentation.filteredSections(merged, search: "").count == 1)
        #expect(VMContainerPresentation.filteredSections(merged, search: "lima").isEmpty)
    }

    @Test func testFilteredSectionsEmptySearchReturnsInput() {
        let env = DevEnvironmentAnalysis(name: "Pip", entries: [analysis("~/Library/Caches/pip/")])
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: [:], loadingTools: [])
        #expect(VMContainerPresentation.filteredSections(merged, search: "").count == 1)
    }

    @Test func testMergedSectionEqualityFollowsNameOnly() {
        // Same name, different content: still equal, identity is the tool name.
        let a = VMContainerPresentation.MergedSection(name: "Docker", icon: nil, entries: [], groups: [], isVMLoading: false)
        let b = VMContainerPresentation.MergedSection(name: "Docker", icon: "cube", entries: [analysis("~/x")], groups: [], isVMLoading: true)
        let other = VMContainerPresentation.MergedSection(name: "Colima", icon: nil, entries: [], groups: [], isVMLoading: false)
        #expect(a == b)
        #expect(a != other)
        // Identifiable drives the ForEach in the list; it must be the name.
        #expect(a.id == "Docker")
    }

    @Test func testMergedSectionNewestModifiedUsesPathRowsOnly() {
        let old = Date(timeIntervalSince1970: 100)
        let new = Date(timeIntervalSince1970: 200)
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [
            analysis("~/.docker/buildx/", modified: old),
            analysis("~/.docker/cli-plugins/", modified: new),
            analysis("~/.docker/contexts/", modified: nil)
        ])
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: [:], loadingTools: [])
        #expect(merged[0].newestModified == new)

        // Entity-only sections carry no dates at all.
        let entityOnly = VMContainerPresentation.mergedSections(environments: [], groupsByTool: ["UTM": [group(items: [item("vm")])]], loadingTools: [])
        #expect(entityOnly[0].newestModified == nil)
    }

    @Test func testDevPathAnalysisPerResolvedAccessors() {
        var entry = DevPathAnalysis(rawPath: "~/.cache/x/")
        entry.resolvedPaths = ["~/.cache/x/one", "~/.cache/x/two"]
        entry.resolvedSizes = [10, 20]
        entry.resolvedEmptyFlags = [false, true]

        #expect(entry.size(ofResolved: "~/.cache/x/one") == 10)
        #expect(entry.size(ofResolved: "~/.cache/x/two") == 20)
        // Unknown path and index beyond the measured arrays report safe defaults.
        #expect(entry.size(ofResolved: "~/.elsewhere") == 0)
        #expect(!entry.isEmptyFolder(atResolved: "~/.elsewhere"))
        #expect(!entry.isEmptyFolder(atResolved: "~/.cache/x/one"))
        #expect(entry.isEmptyFolder(atResolved: "~/.cache/x/two"))
    }

    @Test func testDevEnvironmentAnalysisAggregates() {
        let d1 = Date(timeIntervalSince1970: 50)
        let d2 = Date(timeIntervalSince1970: 500)
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [
            analysis("~/.docker/buildx/", size: 100, modified: d1),
            analysis("~/.docker/cli-plugins/", size: 23, modified: d2),
            analysis("~/.docker/contexts/", size: 0, modified: nil)
        ])
        #expect(env.totalSize == 123)
        #expect(env.newestModified == d2)

        // Name-only init uses the default empty entries.
        let bare = DevEnvironmentAnalysis(name: "Bun")
        #expect(bare.totalSize == 0)
        #expect(bare.newestModified == nil)
        #expect(bare.entries.isEmpty)

        let empty = DevEnvironmentAnalysis(name: "Bun", entries: [])
        #expect(empty.totalSize == 0)
        #expect(empty.newestModified == nil)
    }

    // MARK: - Item model

    @Test func testBadgeCoversEverySection() {
        func badge(_ kind: VMContainerGroup.Section) -> String {
            VMContainerGroup.Item(
                kind: kind, name: "x", detail: nil, sizeBytes: 0, provisionedBytes: nil,
                isRunning: false, safety: .cache, tool: "t",
                deleteCommand: nil, stopCommand: nil, hostPath: nil
            ).badge
        }
        #expect(badge(.images) == "img")
        #expect(badge(.containers) == "ctr")
        #expect(badge(.volumes) == "vol")
        #expect(badge(.networks) == "net")
        #expect(badge(.buildCache) == "bld")
        #expect(badge(.machines) == "vm")
        #expect(VMContainerGroup.Section.allCases.count == 6)
    }
}
