//
//  VMContainerPresentationTests.swift
//  Branch coverage for the extracted sort/filter/render logic and the
//  row model's derived values.
//

import XCTest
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
        XCTAssertEqual(badge(.buildCache), "bld")
        XCTAssertEqual(badge(.machines), "vm")
        XCTAssertEqual(VMContainerGroup.Section.allCases.count, 5)
    }
}