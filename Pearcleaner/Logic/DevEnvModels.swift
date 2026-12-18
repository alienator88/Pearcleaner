//
//  DevEnvModels.swift
//  Pearcleaner
//
//  Measured-state models for the Development view. Foundation-only so the
//  coverage package compiles them without the @MainActor engine and its
//  SwiftUI/console dependencies.
//

import Foundation

/// Measured state of one catalog path. Wildcard entries carry the concrete
/// matches with per-path sizes, so rows show each match's real size while
/// sorting uses the entry's aggregate.
struct DevPathAnalysis: Identifiable, Equatable, Sendable {
    let id: String
    let rawPath: String
    var resolvedPaths: [String] = []
    /// Size per resolved path, same order as `resolvedPaths`.
    var resolvedSizes: [Int64] = []
    /// True per resolved path when the folder holds nothing but .DS_Store,
    /// same order as `resolvedPaths`. Measured by the engine so rows never
    /// stat the disk on the main thread.
    var resolvedEmptyFlags: [Bool] = []
    /// Aggregate across resolved paths; the sort key for this row.
    var sizeBytes: Int64 = 0
    var modifiedDate: Date?
    var exists: Bool = false

    init(rawPath: String) {
        self.id = rawPath
        self.rawPath = rawPath
    }

    /// Size of one concrete match, indexed alongside `resolvedPaths`.
    func size(ofResolved path: String) -> Int64 {
        guard let index = resolvedPaths.firstIndex(of: path), index < resolvedSizes.count else { return 0 }
        return resolvedSizes[index]
    }

    /// Whether one concrete match is an empty folder. Unknown paths report
    /// false so the destructive action stays reachable, not silently locked.
    func isEmptyFolder(atResolved path: String) -> Bool {
        guard let index = resolvedPaths.firstIndex(of: path), index < resolvedEmptyFlags.count else { return false }
        return resolvedEmptyFlags[index]
    }
}

/// All measured paths of one development environment, plus the aggregate
/// the group-level sort uses.
struct DevEnvironmentAnalysis: Equatable, Sendable {
    let name: String
    var entries: [DevPathAnalysis] = []

    var totalSize: Int64 {
        entries.map(\.sizeBytes).reduce(0, +)
    }

    /// Newest modification across entries; nil when nothing exists yet.
    var newestModified: Date? {
        entries.compactMap(\.modifiedDate).max()
    }
}