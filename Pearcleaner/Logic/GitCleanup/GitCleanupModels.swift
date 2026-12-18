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

    func isSelectableForCleanup(unmergedUnlocked: Bool) -> Bool {
        guard !isDefault, !["main", "master"].contains(name.lowercased()) else { return false }
        return isMergedIntoDefault || mergedViaSquash || unmergedUnlocked
    }
}

// Sort order for the branch list in the Git Cleanup view. Lives here so the
// coverage harness compiles it too.
enum BranchSort: String, CaseIterable, Identifiable, Hashable {
    case name
    case lastCommit
    case checkout
    case repoName

    // newest first is the natural default for a date-keyed list
    var defaultDirection: SortDirection {
        switch self {
        case .name, .checkout, .repoName: .ascending
        case .lastCommit: .descending
        }
    }

    var id: String { rawValue }

    var localizedName: String {
        switch self {
        case .name: String(localized: "Name")
        case .lastCommit: String(localized: "Last commit")
        case .checkout: String(localized: "Main checkout")
        case .repoName: String(localized: "Repo name")
        }
    }

    // direction defaults to ascending so existing callers keep their order;
    // pinned rows (default branch, checkout segment heads) stay pinned in
    // every direction: flipping direction reorders the sortable mass, it
    // must not demote the row the user's eye is anchored on
    func sorted(_ entries: [BranchEntry], checkoutBranch: String? = nil, direction: SortDirection = .ascending) -> [BranchEntry] {
        switch self {
        case .name:
            // service already delivers ascending name order; the direction
            // re-sort is what makes descending actually flip it
            return direction.sorted(entries) { $0.name < $1.name }
        case .checkout:
            // segment order is fixed (checked-out branch, then default, then
            // the rest); the direction only turns each segment's name ordering
            return entries.filter { $0.name == checkoutBranch }
                + entries.filter { $0.name != checkoutBranch && $0.isDefault }
                + direction.sorted(entries.filter { $0.name != checkoutBranch && !$0.isDefault }) { $0.name < $1.name }
        case .lastCommit:
            // default branch pinned first, the rest ordered by date with the
            // direction applied. Ascending = oldest first, descending = newest
            // first. Nil dates sink and the name tiebreak stays ascending in
            // both directions
            let rest = entries.filter { !$0.isDefault }
            return entries.filter { $0.isDefault }
                + rest.sorted { a, b in
                    switch (a.lastCommitDate, b.lastCommitDate) {
                    case let (da?, db?):
                        if da != db { return direction.applied(to: da < db) }
                    case (_?, nil): return true
                    case (nil, _?): return false
                    default: break
                    }
                    return a.name < b.name
                }
        case .repoName:
            // repo-level key; branch rows keep the plain name order
            return direction.sorted(entries) { $0.name < $1.name }
        }
    }

    // Same order applied to the repo list itself. .lastCommit uses the
    // newest commit across the repo's worktrees, .checkout pulls repos whose
    // main checkout left the default branch to the top.
    func sortedRepos(_ repos: [GitRepoInfo], worktrees: [String: [WorktreeEntry]], direction: SortDirection = .ascending) -> [GitRepoInfo] {
        func mainBranch(_ repo: GitRepoInfo) -> String? {
            worktrees[repo.id]?.first { $0.isMainWorktree }?.branch
        }
        switch self {
        case .name, .repoName:
            // Total order via the id tiebreak: equal-name repos would
            // otherwise compare false both ways, and Swift's sort is not
            // stable, so a refresh reshuffles them and the list jumps
            return direction.sorted(repos) { $0.name != $1.name ? $0.name < $1.name : $0.id < $1.id }
        case .lastCommit:
            // newest-across-worktrees primary with the direction applied;
            // nil dates sink, name then id tiebreak keeps the order total
            // so refreshes re-sort into the same sequence
            return repos.sorted { a, b in
                let da = worktrees[a.id]?.compactMap { $0.lastCommitDate }.max()
                let db = worktrees[b.id]?.compactMap { $0.lastCommitDate }.max()
                switch (da, db) {
                case let (x?, y?):
                    if x != y { return direction.applied(to: x < y) }
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
                return a.name != b.name ? a.name < b.name : a.id < b.id
            }
        case .checkout:
            // off-default group stays first regardless of direction; the
            // direction only flips name order inside each group
            let offDefault: (GitRepoInfo) -> Bool = { repo in
                guard let def = repo.defaultBranch else { return false }
                return mainBranch(repo) != def
            }
            let byNameThenID: (GitRepoInfo, GitRepoInfo) -> Bool = { a, b in
                a.name != b.name ? a.name < b.name : a.id < b.id
            }
            return direction.sorted(repos.filter(offDefault), by: byNameThenID)
                + direction.sorted(repos.filter { !offDefault($0) }, by: byNameThenID)
        }
    }
}

// MARK: - Branch filter

// Lives here so the coverage harness compiles it too, matching BranchSort.
enum BranchFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case defaultBranch
    case merged
    case unmerged
    case checkedOut
    case offDefaultCheckout

    var id: String { rawValue }

    var localizedName: String {
        switch self {
        case .all: String(localized: "All")
        case .defaultBranch: String(localized: "default branch")
        case .merged: String(localized: "merged")
        case .unmerged: String(localized: "unmerged")
        case .checkedOut: String(localized: "checked out")
        case .offDefaultCheckout: String(localized: "not on default branch")
        }
    }

    func matches(_ entry: BranchEntry) -> Bool {
        switch self {
        case .all: true
        case .defaultBranch: entry.isDefault
        case .merged: entry.isMergedIntoDefault || entry.mergedViaSquash
        case .unmerged: !entry.isDefault && !entry.isMergedIntoDefault && !entry.mergedViaSquash
        case .checkedOut: entry.checkedOutInWorktree
        // hides whole repos, not branch rows
        case .offDefaultCheckout: true
        }
    }

    // Repo level filter. Only .offDefaultCheckout hides repos: their main
    // checkout sits on something other than the default branch, including
    // a detached HEAD (branch nil).
    func matchesRepo(_ repo: GitRepoInfo, mainWorktree: WorktreeEntry?) -> Bool {
        switch self {
        case .all, .defaultBranch, .merged, .unmerged, .checkedOut: true
        case .offDefaultCheckout:
            repo.defaultBranch != nil && mainWorktree != nil && mainWorktree!.branch != repo.defaultBranch
        }
    }
}
