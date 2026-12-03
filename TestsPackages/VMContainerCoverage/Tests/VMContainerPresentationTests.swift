//
//  VMContainerPresentationTests.swift
//  Branch coverage for the extracted sort/filter/render logic and the
//  row model's derived values.
//

import XCTest
import Foundation
@testable import VMContainerCoverage

final class VMContainerPresentationTests: XCTestCase {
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

    func testSortOptionTitlesAndIcons() {
        XCTAssertEqual(DevSortOption.allCases.map(\.title), ["Name", "Size", "Age", "Folder"])
        XCTAssertEqual(DevSortOption.allCases.map(\.systemImage), ["textformat", "number", "clock", "folder"])
        XCTAssertEqual(DevSortOption(rawValue: "size"), .size)
        XCTAssertNil(DevSortOption(rawValue: "bogus"))
    }

    // MARK: - sectionTitle

    func testSectionTitleVariants() {
        XCTAssertEqual(VMContainerPresentation.sectionTitle(for: group(backend: "")), "Docker")
        XCTAssertEqual(VMContainerPresentation.sectionTitle(for: group(backend: "Docker")), "Docker")
        XCTAssertEqual(
            VMContainerPresentation.sectionTitle(for: group(tool: "Docker", backend: "colima")),
            "Docker (colima)"
        )
    }

    // MARK: - sortedItems

    func testSortBySizeDescendsWithAndBreaksTiesByName() {
        let items = [
            item("beta", size: 100),
            item("delta", size: 300),
            item("ALPHA", size: 300),
            item("gamma", size: 200)
        ]
        let sorted = VMContainerPresentation.sortedItems(items, by: .size)
        XCTAssertEqual(sorted.map(\.name), ["ALPHA", "delta", "gamma", "beta"])
    }

    func testSortByNameAgeFolderFallBackToNameOrder() {
        let items = [item("zeta"), item("Beta"), item("alpha")]
        for option in [DevSortOption.name, .age, .folder] {
            XCTAssertEqual(VMContainerPresentation.sortedItems(items, by: option).map(\.name), ["alpha", "Beta", "zeta"])
        }
    }

    // MARK: - filteredVMItems

    func testFilterEmptySearchKeepsAll() {
        let items = [item("a"), item("b")]
        XCTAssertEqual(VMContainerPresentation.filteredVMItems(items, search: "").count, 2)
    }

    func testFilterMatchesNameAndDetail() {
        let items = [
            item("web-server", detail: "nginx"),
            item("database", detail: "postgres running"),
            item("cache", detail: nil)
        ]
        XCTAssertEqual(VMContainerPresentation.filteredVMItems(items, search: "SERV").map(\.name), ["web-server"])
        XCTAssertEqual(VMContainerPresentation.filteredVMItems(items, search: "postgres").map(\.name), ["database"])
        XCTAssertTrue(VMContainerPresentation.filteredVMItems(items, search: "nothing").isEmpty)
    }

    // MARK: - displayGroup

    func testDisplayGroupReturnsOriginalWhenNothingFiltered() {
        let original = group(items: [item("a"), item("b")])
        let display = VMContainerPresentation.displayGroup(for: original, filteredItems: original.items)
        XCTAssertEqual(display.tool, original.tool)
        XCTAssertEqual(display.items.count, 2)
    }

    func testDisplayGroupTrimsWhenFiltered() {
        let original = group(tool: "Lima", backend: "QEMU/VZ", items: [item("a", detail: "x"), item("b")], note: "note")
        let display = VMContainerPresentation.displayGroup(for: original, filteredItems: [original.items[0]])
        XCTAssertEqual(display.tool, "Lima")
        XCTAssertEqual(display.backend, "QEMU/VZ")
        XCTAssertEqual(display.note, "note")
        XCTAssertEqual(display.items.map(\.name), ["a"])
    }

    // MARK: - shouldRenderGroup

    func testShouldRenderVisibleItemsAlwaysRenders() {
        let g = group(items: [item("a")])
        XCTAssertNotNil(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: g.items, searchIsEmpty: false))
    }

    func testShouldRenderEmptyWithNoteOnlyWhenSearchEmpty() {
        let g = group(items: [], note: "no instances")
        XCTAssertNotNil(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: true))
        XCTAssertNil(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: false))
    }

    func testShouldRenderEmptyNoNoteNeverRenders() {
        let g = group(items: [], note: nil)
        XCTAssertNil(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: true))
        XCTAssertNil(VMContainerPresentation.shouldRenderGroup(group: g, filteredItems: [], searchIsEmpty: false))
    }

    // MARK: - detectedToolCount

    func testDetectedToolCountOnlyCountsToolsWithGroups() {
        XCTAssertEqual(VMContainerPresentation.detectedToolCount(for: [:]), 0)
        XCTAssertEqual(
            VMContainerPresentation.detectedToolCount(for: [
                "Docker": [group()],
                "Colima": [],
                "Lima": [group()]
            ]),
            2
        )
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

    func testMergedSectionsJoinCatalogAndScannerByToolName() {
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [analysis("~/.docker/buildx/", size: 500)])
        let groups = [group(items: [item("nginx", size: 300), item("data", size: 200)])]

        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: ["Docker": groups], loadingTools: [])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].name, "Docker")
        XCTAssertEqual(merged[0].entries.count, 1)
        XCTAssertEqual(merged[0].groups.count, 1)
        XCTAssertEqual(merged[0].totalSize, 1_000)
        XCTAssertEqual(merged[0].rowCount, 3)
        XCTAssertFalse(merged[0].isEmpty)
    }

    func testMergedSectionsEntityOnlyToolKeepsScannerIcon() {
        let groups = [group(tool: "Lima", backend: "QEMU", items: [item("vm-1")])]

        let merged = VMContainerPresentation.mergedSections(environments: [], groupsByTool: ["Lima": groups], loadingTools: [])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].name, "Lima")
        XCTAssertEqual(merged[0].icon, "cube")
        XCTAssertEqual(merged[0].entries.isEmpty, true)
        XCTAssertEqual(merged[0].rowCount, 1)
    }

    func testMergedSectionsLoadingToolSurvivesEmptyFilter() {
        let merged = VMContainerPresentation.mergedSections(environments: [], groupsByTool: [:], loadingTools: ["UTM"])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].name, "UTM")
        XCTAssertEqual(merged[0].isVMLoading, true)
        XCTAssertFalse(merged[0].isEmpty)
        XCTAssertEqual(merged[0].rowCount, 0)
    }

    func testMergedSectionsEmptyEnvironmentDropped() {
        // Measured paths that do not exist still count as entries here; the
        // engine filters those before merging. A loading-only section is the
        // only shape that survives without content.
        let env = DevEnvironmentAnalysis(name: "Bun", entries: [analysis("~/x/", exists: false)])
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: [:], loadingTools: [])
        XCTAssertEqual(merged.count, 1)
    }

    func testMergedSectionsSortsByName() {
        let a = DevEnvironmentAnalysis(name: "cargo", entries: [analysis("~/.cargo/")])
        let z = DevEnvironmentAnalysis(name: "Ansible", entries: [analysis("~/.ansible/")])
        let merged = VMContainerPresentation.mergedSections(environments: [a, z], groupsByTool: [:], loadingTools: [])
        XCTAssertEqual(merged.map(\.name), ["Ansible", "cargo"])
    }

    func testFilteredSectionsMatchesPathsAndEntities() {
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [analysis("~/.docker/buildx/", size: 10)])
        let groups = [group(items: [item("nginx", detail: "sha256:abc"), item("data")])]
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: ["Docker": groups], loadingTools: [])

        // Search hits the path row: entities drop, path survives.
        let byPath = VMContainerPresentation.filteredSections(merged, search: "buildx")
        XCTAssertEqual(byPath.count, 1)
        XCTAssertEqual(byPath[0].entries.count, 1)
        XCTAssertEqual(byPath[0].groups.isEmpty, true)

        // Search hits an entity row: paths drop, matching entity survives.
        let byEntity = VMContainerPresentation.filteredSections(merged, search: "nginx")
        XCTAssertEqual(byEntity.count, 1)
        XCTAssertEqual(byEntity[0].entries.isEmpty, true)
        XCTAssertEqual(byEntity[0].groups.first?.items.map(\.name), ["nginx"])

        // Nothing matches: the section disappears entirely.
        XCTAssertTrue(VMContainerPresentation.filteredSections(merged, search: "zzz").isEmpty)
    }

    func testFilteredSectionsNoteOnlyGroupVanishesWhileSearching() {
        let groups = [group(items: [], note: "no instances")]
        let merged = VMContainerPresentation.mergedSections(environments: [], groupsByTool: ["Lima": groups], loadingTools: [])

        XCTAssertEqual(VMContainerPresentation.filteredSections(merged, search: "").count, 1)
        XCTAssertTrue(VMContainerPresentation.filteredSections(merged, search: "lima").isEmpty)
    }

    func testFilteredSectionsEmptySearchReturnsInput() {
        let env = DevEnvironmentAnalysis(name: "Pip", entries: [analysis("~/Library/Caches/pip/")])
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: [:], loadingTools: [])
        XCTAssertEqual(VMContainerPresentation.filteredSections(merged, search: "").count, 1)
    }

    func testMergedSectionEqualityFollowsNameOnly() {
        // Same name, different content: still equal, identity is the tool name.
        let a = VMContainerPresentation.MergedSection(name: "Docker", icon: nil, entries: [], groups: [], isVMLoading: false)
        let b = VMContainerPresentation.MergedSection(name: "Docker", icon: "cube", entries: [analysis("~/x")], groups: [], isVMLoading: true)
        let other = VMContainerPresentation.MergedSection(name: "Colima", icon: nil, entries: [], groups: [], isVMLoading: false)
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, other)
        // Identifiable drives the ForEach in the list; it must be the name.
        XCTAssertEqual(a.id, "Docker")
    }

    func testMergedSectionNewestModifiedUsesPathRowsOnly() {
        let old = Date(timeIntervalSince1970: 100)
        let new = Date(timeIntervalSince1970: 200)
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [
            analysis("~/.docker/buildx/", modified: old),
            analysis("~/.docker/cli-plugins/", modified: new),
            analysis("~/.docker/contexts/", modified: nil)
        ])
        let merged = VMContainerPresentation.mergedSections(environments: [env], groupsByTool: [:], loadingTools: [])
        XCTAssertEqual(merged[0].newestModified, new)

        // Entity-only sections carry no dates at all.
        let entityOnly = VMContainerPresentation.mergedSections(environments: [], groupsByTool: ["UTM": [group(items: [item("vm")])]], loadingTools: [])
        XCTAssertNil(entityOnly[0].newestModified)
    }

    func testDevPathAnalysisPerResolvedAccessors() {
        var entry = DevPathAnalysis(rawPath: "~/.cache/x/")
        entry.resolvedPaths = ["~/.cache/x/one", "~/.cache/x/two"]
        entry.resolvedSizes = [10, 20]
        entry.resolvedEmptyFlags = [false, true]

        XCTAssertEqual(entry.size(ofResolved: "~/.cache/x/one"), 10)
        XCTAssertEqual(entry.size(ofResolved: "~/.cache/x/two"), 20)
        // Unknown path and index beyond the measured arrays report safe defaults.
        XCTAssertEqual(entry.size(ofResolved: "~/.elsewhere"), 0)
        XCTAssertFalse(entry.isEmptyFolder(atResolved: "~/.elsewhere"))
        XCTAssertFalse(entry.isEmptyFolder(atResolved: "~/.cache/x/one"))
        XCTAssertTrue(entry.isEmptyFolder(atResolved: "~/.cache/x/two"))
    }

    func testDevEnvironmentAnalysisAggregates() {
        let d1 = Date(timeIntervalSince1970: 50)
        let d2 = Date(timeIntervalSince1970: 500)
        let env = DevEnvironmentAnalysis(name: "Docker", entries: [
            analysis("~/.docker/buildx/", size: 100, modified: d1),
            analysis("~/.docker/cli-plugins/", size: 23, modified: d2),
            analysis("~/.docker/contexts/", size: 0, modified: nil)
        ])
        XCTAssertEqual(env.totalSize, 123)
        XCTAssertEqual(env.newestModified, d2)

        // Name-only init uses the default empty entries.
        let bare = DevEnvironmentAnalysis(name: "Bun")
        XCTAssertEqual(bare.totalSize, 0)
        XCTAssertNil(bare.newestModified)
        XCTAssertTrue(bare.entries.isEmpty)

        let empty = DevEnvironmentAnalysis(name: "Bun", entries: [])
        XCTAssertEqual(empty.totalSize, 0)
        XCTAssertNil(empty.newestModified)
    }

    // MARK: - Item model

    func testBadgeCoversEverySection() {
        func badge(_ kind: VMContainerGroup.Section) -> String {
            VMContainerGroup.Item(
                kind: kind, name: "x", detail: nil, sizeBytes: 0, provisionedBytes: nil,
                isRunning: false, safety: .cache, tool: "t",
                deleteCommand: nil, stopCommand: nil, hostPath: nil
            ).badge
        }
        XCTAssertEqual(badge(.images), "img")
        XCTAssertEqual(badge(.containers), "ctr")
        XCTAssertEqual(badge(.volumes), "vol")
        XCTAssertEqual(badge(.networks), "net")
        XCTAssertEqual(badge(.buildCache), "bld")
        XCTAssertEqual(badge(.machines), "vm")
        XCTAssertEqual(VMContainerGroup.Section.allCases.count, 6)
    }
}