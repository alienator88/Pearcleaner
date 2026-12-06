//
//  GitCleanupModels.swift
//  Pearcleaner
//

import Foundation

struct GitRepoInfo: Identifiable, Hashable {
    let id: String          // absolute path
    let path: String        // repo root (dir containing .git, or the .git file's target for linked worktrees)
    let name: String        // last path component
    let defaultBranch: String?
    let isBare: Bool
}

struct WorktreeEntry: Identifiable, Hashable {
    let id: String          // absolute worktree path
    let repoID: String
    let path: String
    let branch: String?     // nil + detachedSHA != nil when detached
    let detachedSHA: String?
    let isMainWorktree: Bool
    let isStale: Bool       // admin entry, directory missing
    let dirtyFileCount: Int
    let sizeBytes: Int64
    let lastCommitDate: Date?
    let lastCommitAuthor: String?
    let lastCommitSubject: String?
    let lastCommitCommitter: String?
    let lastCommitEmail: String?
    let commitCount: Int
    let createdAt: Date?
    var isRemovable: Bool { !isMainWorktree && !isStale }
}

struct BranchEntry: Identifiable, Hashable {
    let id: String          // repoID + "/" + name
    let repoID: String
    let name: String
    let isDefault: Bool
    let isMergedIntoDefault: Bool
    let aheadOfDefault: Int
    let behindDefault: Int
    let checkedOutInWorktree: Bool
    let mergedViaSquash: Bool
    let lastCommitDate: Date?
    let lastCommitAuthor: String?
    let lastCommitSubject: String?
    let creationDate: Date?
    let committer: String?
    let committerEmail: String?
    let commitCount: Int
    // mergedIntoDefault covers normal merges (tip is an ancestor of the
    // default branch). Squash merges never satisfy that, so the patch check
    // below is the other safe signal: the content is already in the default
    // branch. Unmerged branches stay locked unless the user opts in, because
    // deleting them with -D loses commits that exist nowhere else.
    var isDeletable: Bool {
        !isDefault && !checkedOutInWorktree
            && (isMergedIntoDefault || mergedViaSquash)
    }

    func isDeletable(unmergedUnlocked: Bool) -> Bool {
        if isDefault || checkedOutInWorktree { return false }
        return isMergedIntoDefault || mergedViaSquash || unmergedUnlocked
    }
}

// Sort order for the branch list in the Git Cleanup view. Lives here so the
// coverage harness compiles it too.
enum BranchSort: String, CaseIterable, Identifiable, Hashable {
    case name
    case lastCommit
    case checkout

    var id: String { rawValue }

    var localizedName: String {
        switch self {
        case .name: String(localized: "Name")
        case .lastCommit: String(localized: "Last commit")
        case .checkout: String(localized: "Main checkout")
        }
    }

    func sorted(_ entries: [BranchEntry], checkoutBranch: String? = nil) -> [BranchEntry] {
        switch self {
        case .name:
            // already alphabetical from the service
            return entries
        case .checkout:
            // branch checked out in the main folder first, then the default
            // branch, then the rest in name order
            return entries.filter { $0.name == checkoutBranch }
                + entries.filter { $0.name != checkoutBranch && $0.isDefault }
                + entries.filter { $0.name != checkoutBranch && !$0.isDefault }.sorted { $0.name < $1.name }
        case .lastCommit:
            return entries.sorted { a, b in
                if a.isDefault != b.isDefault { return a.isDefault }
                switch (a.lastCommitDate, b.lastCommitDate) {
                case let (da?, db?):
                    if da != db { return da > db }
                case (nil, nil): break
                case (nil, _): return false
                default: return true
                }
                return a.name < b.name
            }
        }
    }
}
