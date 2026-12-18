//
//  DevPathCatalogTests.swift
//  Branch coverage for the declarative catalog: kinds, the added
//  environments, the rule engine and the PathLibrary facade.
//

import XCTest
import Foundation
@testable import VMContainerCoverage

final class DevPathCatalogTests: XCTestCase {

    // MARK: - DevPathKind

    func testKindTitlesIconsAndDestructiveness() {
        XCTAssertEqual(DevPathKind.allCases.count, 6)
        for kind in DevPathKind.allCases {
            XCTAssertFalse(kind.title.isEmpty)
            XCTAssertFalse(kind.icon.isEmpty)
        }
        XCTAssertTrue(DevPathKind.vmDisks.isDestructive)
        XCTAssertTrue(DevPathKind.sessions.isDestructive)
        for kind in [DevPathKind.cache, .logs, .packages, .toolchains] {
            XCTAssertFalse(kind.isDestructive)
        }
        XCTAssertEqual(DevPathKind(rawValue: "vmDisks"), .vmDisks)
        XCTAssertNil(DevPathKind(rawValue: "nope"))
    }

    // MARK: - Catalog shape

    func testCatalogEnvironmentsSortedUniqueAndPopulated() {
        let environments = DevPathCatalog.environments
        XCTAssertEqual(environments.count, DevPathCatalog.allEnvironments.count)
        XCTAssertEqual(environments.map(\.name), environments.map(\.name).sorted())
        XCTAssertEqual(Set(environments.map(\.name)).count, environments.count, "duplicate environment name")
        for environment in environments {
            XCTAssertFalse(environment.entries.isEmpty, "empty entries for \(environment.name)")
        }
        let allEntries = environments.flatMap(\.entries)
        XCTAssertEqual(Set(allEntries.map(\.id)).count, allEntries.count, "duplicate entry id across catalog")
        for entry in allEntries {
            XCTAssertTrue(entry.path.hasPrefix("~") || entry.path.hasPrefix("/"), entry.path)
        }
    }

    func testNewEnvironmentsPresent() {
        // The catalog extension shipped with this branch: every environment
        // it added must survive in the sorted projection.
        let added = [
            "Ansible", "Bun", "Colima", "GitHub CLI", "Jadx", "LLVM", "Neovim",
            "Pipx", "PowerShell", "Terragrunt", "Tflint", "Tree-sitter",
            "TypeScript", "yt-dlp"
        ]
        let names = Set(DevPathCatalog.environments.map(\.name))
        for name in added {
            XCTAssertTrue(names.contains(name), "missing environment \(name)")
        }
    }

    func testColimaSplitFromDocker() {
        // Colima artifacts used to hide under Docker; they are their own
        // environment now, and Docker no longer claims them.
        let docker = DevPathCatalog.environments.first { $0.name == "Docker" }
        XCTAssertNotNil(docker)
        XCTAssertFalse(docker!.entries.contains { $0.path.contains(".colima") })
        let colima = DevPathCatalog.environments.first { $0.name == "Colima" }
        XCTAssertNotNil(colima)
        XCTAssertTrue(colima!.entries.contains { $0.path.hasPrefix("~/.colima/_lima/") })
    }

    func testEntryIdentity() {
        let entry = DevPathEntry("~/.cache/nvim/", .cache)
        XCTAssertEqual(entry.id, entry.path)
        let a = DevEnvironment(name: "X", entries: [entry])
        let b = DevEnvironment(name: "X", entries: [DevPathEntry("~/.cache/nvim/", .cache)])
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.id, a.name)
    }

    // MARK: - Rules

    func testKindRuleMatchesOwnKindOnly() {
        let rule = KindRule(kind: .vmDisks)
        XCTAssertEqual(rule.id, "kind.vmDisks")
        XCTAssertEqual(rule.title, DevPathKind.vmDisks.title)
        XCTAssertTrue(rule.matches(DevPathEntry("~/.colima/_lima/", .vmDisks)))
        XCTAssertFalse(rule.matches(DevPathEntry("~/.cache/nvim/", .cache)))
    }

    func testSearchRuleEmptyTermMatchesEverything() {
        XCTAssertEqual(SearchRule(term: "nvim").title, "Search")
        let rule = SearchRule(term: "")
        XCTAssertEqual(rule.id, "search")
        XCTAssertTrue(rule.matches(DevPathEntry("~/.cache/nvim/", .cache)))
        let termRule = SearchRule(term: "nvim")
        XCTAssertTrue(termRule.matches(DevPathEntry("~/.cache/nvim/", .cache)))
        XCTAssertFalse(termRule.matches(DevPathEntry("~/.cargo/registry/", .packages)))
    }

    func testFilterEngineAndComposesAndDefaults() {
        let engine = DevPathFilterEngine(rules: [
            KindRule(kind: .cache),
            SearchRule(term: "docker")
        ])
        let entries = [
            DevPathEntry("~/.docker/buildx/", .cache),
            DevPathEntry("~/.docker/contexts/", .cache),
            DevPathEntry("~/.cargo/registry/", .packages),
            DevPathEntry("~/.cache/docker-slim/", .cache)
        ]
        XCTAssertEqual(engine.apply(to: entries).map(\.path), [
            "~/.docker/buildx/", "~/.docker/contexts/", "~/.cache/docker-slim/"
        ])
        // The search is a substring match, so it narrows further.
        XCTAssertEqual(
            DevPathFilterEngine(rules: [KindRule(kind: .cache), SearchRule(term: "buildx")])
                .apply(to: entries).map(\.path),
            ["~/.docker/buildx/"]
        )
        // AND composition: no rules passes everything through.
        XCTAssertEqual(DevPathFilterEngine(rules: []).apply(to: entries).count, entries.count)
        // Conflicting rules yield nothing.
        XCTAssertTrue(DevPathFilterEngine(rules: [KindRule(kind: .cache), KindRule(kind: .logs)])
            .apply(to: entries).isEmpty)
        XCTAssertEqual(DevPathFilterEngine.defaultRules(searchTerm: "z").count, 1)
    }

    // MARK: - PathLibrary facade

    func testPathLibraryProjectsCatalogWithSortedPaths() {
        let paths = PathLibrary.getPaths()
        XCTAssertEqual(paths.count, DevPathCatalog.environments.count)
        let docker = paths.first { $0.name == "Docker" }
        XCTAssertNotNil(docker)
        XCTAssertEqual(docker!.paths, docker!.paths.sorted())
        XCTAssertFalse(docker!.paths.contains { $0.contains(".colima") })
        // Unknown names report empty, views rely on that.
        XCTAssertEqual(PathLibrary.entries(for: "NoSuchTool"), [])
        let colimaEntries = PathLibrary.entries(for: "Colima")
        XCTAssertFalse(colimaEntries.isEmpty)
        XCTAssertTrue(colimaEntries.allSatisfy { $0.path.hasPrefix("~/.colima") })
    }

    func testPathEnvIdentityIsPerInstance() {
        // Equality is synthesized over every stored property, id included,
        // and id is a fresh UUID per instance: two value-identical PathEnv
        // are distinct, exactly like the app treats them.
        let a = PathEnv(name: "Docker", paths: ["~/.docker/buildx/"])
        let b = PathEnv(name: "Docker", paths: ["~/.docker/buildx/"])
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, a)
        XCTAssertEqual(a.name, b.name)
        XCTAssertEqual(a.paths, b.paths)
        XCTAssertNotEqual(a.id, b.id)
    }
}
