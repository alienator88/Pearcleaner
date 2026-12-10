//
//  GitCleanupService.swift
//  Pearcleaner
//

import Foundation

enum GitCleanupError: LocalizedError {
    case gitMissing
    case gitFailed(String)
    case scanFolderUnreadable(String)
    case mainWorktreeProtected
    case branchProtected(String)
    case dirtyWorktree(String)
    case staleEntry(String)

    var errorDescription: String? {
        switch self {
        case .gitMissing:
            return String(localized: "git isn't available. Pearcleaner uses the git command-line tool; install Xcode Command Line Tools and try again.")
        case .gitFailed(let message):
            return String(localized: "git failed: \(String(message))")
        case .scanFolderUnreadable(let name):
            return String(localized: "Pearcleaner can't read \(String(name)). Check folder permissions in Finder (Get Info) and try again.")
        case .mainWorktreeProtected:
            return String(localized: "The main worktree cannot be removed.")
        case .branchProtected(let name):
            return String(localized: "Branch \(String(name)) is the default branch, checked out in a worktree, or not fully merged, so it cannot be deleted.")
        case .dirtyWorktree(let path):
            return String(localized: "Worktree \(String(path)) has uncommitted changes.")
        case .staleEntry(let path):
            return String(localized: "Stale entry \(String(path)) must be pruned, not removed.")
        }
    }
}

protocol GitCleanupServicing {
    func scanBaseFolder(_ url: URL, depth: Int) async throws -> [GitRepoInfo]
    func loadWorktrees(repo: GitRepoInfo) async throws -> [WorktreeEntry]
    func loadBranches(repo: GitRepoInfo) async throws -> [BranchEntry]
    func removeWorktree(_ entry: WorktreeEntry, force: Bool) async throws
    func deleteBranch(_ entry: BranchEntry, allowUnmerged: Bool) async throws
    func pruneWorktrees(repo: GitRepoInfo) async throws
    func switchMainCheckout(_ entry: WorktreeEntry) async throws
    func removeRepository(_ repo: GitRepoInfo, worktrees: [WorktreeEntry]) async throws
}

final class GitCleanupService: GitCleanupServicing {
    private static let gitPath = "/usr/bin/git"

    init() {}

    // MARK: - Process plumbing

    private func runGit(_ arguments: [String], cwd: URL? = nil) async throws -> String {
        guard FileManager.default.fileExists(atPath: Self.gitPath) else {
            throw GitCleanupError.gitMissing
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.gitPath)
        process.arguments = arguments
        if let cwd {
            process.currentDirectoryURL = cwd
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        // Drain both pipes while the process runs. A child that writes more
        // than the pipe buffer (~64KiB) blocks on write until a reader drains
        // it, so a read that starts only after exit never sees that child
        // exit and the scan hangs for good.
        async let outData = readToEnd(outPipe)
        async let errData = readToEnd(errPipe)
        // terminationHandler is registered before run() so the exit signal
        // can never be missed even if the child exits immediately
        let exitStatus: Int32 = try await withCheckedThrowingContinuation { continuation in
            let state = ExitState()
            process.terminationHandler = { process in
                guard state.claim() else { return }
                continuation.resume(returning: process.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                if state.claim() {
                    // no child exists, so the pipes never see EOF on their
                    // own; closing the write ends releases the drain tasks
                    outPipe.fileHandleForWriting.closeFile()
                    errPipe.fileHandleForWriting.closeFile()
                    continuation.resume(throwing: error)
                }
            }
        }
        let outResult: Data = await outData
        let errResult: Data = await errData
        guard exitStatus == 0 else {
            let err = String(data: errResult, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw GitCleanupError.gitFailed(err.isEmpty ? "exit \(exitStatus)" : err)
        }
        return String(data: outResult, encoding: .utf8) ?? ""
    }

    private func readToEnd(_ pipe: Pipe) async -> Data {
        // The readability handler runs on the pipe's dispatch queue while the
        // continuation resumes elsewhere, so a captured accumulator var is a
        // data race to the compiler even though the callbacks are ordered;
        // the locked buffer makes the ordering explicit and Swift 6 clean.
        final class Buffer: @unchecked Sendable {
            private let lock = NSLock()
            private var data = Data()
            func append(_ chunk: Data) {
                lock.lock()
                data.append(chunk)
                lock.unlock()
            }
            func take() -> Data {
                lock.lock()
                defer { lock.unlock() }
                return data
            }
        }
        let buffer = Buffer()
        return await withCheckedContinuation { continuation in
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    // EOF: the writer end closed. Clear the handler first so
                    // no further callback can race the resumed continuation.
                    handle.readabilityHandler = nil
                    continuation.resume(returning: buffer.take())
                } else {
                    buffer.append(chunk)
                }
            }
        }
    }

    private final class ExitState: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    // MARK: - Scan

    func scanBaseFolder(_ url: URL, depth: Int) async throws -> [GitRepoInfo] {
        var repos: [GitRepoInfo] = []
        var seen = Set<String>()
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw GitCleanupError.scanFolderUnreadable(url.lastPathComponent)
        }

        // The selected folder itself is a repo candidate: picking a repo
        // directory directly must find that repo, not only its children.
        func addRepoIfPresent(_ dir: URL) async {
            let gitPath = dir.appendingPathComponent(".git")
            var gitIsDir = false
            if let val = try? gitPath.resourceValues(forKeys: [.isDirectoryKey]) { gitIsDir = val.isDirectory ?? false }
            if gitIsDir {
                if let repo = await describeRepo(at: dir), !seen.contains(repo.id) {
                    seen.insert(repo.id)
                    repos.append(repo)
                }
                return
            }
            // a .git file marks a linked worktree; resolve its owning repo
            // so selecting the worktree folder directly still finds the repo
            guard fm.fileExists(atPath: gitPath.path),
                  let out = try? await runGit(["rev-parse", "--git-common-dir"], cwd: dir) else { return }
            let commonDir = out.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !commonDir.isEmpty else { return }
            let commonURL = commonDir.hasPrefix("/")
                ? URL(fileURLWithPath: commonDir)
                : dir.appendingPathComponent(commonDir).standardizedFileURL
            let root = commonURL.deletingLastPathComponent()
            guard let repo = await describeRepo(at: root), !seen.contains(repo.id) else { return }
            seen.insert(repo.id)
            repos.append(repo)
        }

        func walk(_ dir: URL, level: Int) async {
            guard level <= depth else { return }
            var children: [URL] = []
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                children = items
            } else {
                return
            }
            for child in children {
                var childIsDir = false
                if let val = try? child.resourceValues(forKeys: [.isDirectoryKey]), val.isDirectory == true { childIsDir = true }
                if !childIsDir { continue }
                // .git is hidden and excluded by skipsHiddenFiles; repos are dirs
                // that contain a .git dir (or a .git file for linked worktrees)
                let gitPath = child.appendingPathComponent(".git")
                var gitIsDir = false
                if let val = try? gitPath.resourceValues(forKeys: [.isDirectoryKey]) { gitIsDir = val.isDirectory ?? false }
                let gitIsFile = fm.fileExists(atPath: gitPath.path) && !gitIsDir
                if gitIsDir {
                    if let repo = await self.describeRepo(at: child), !seen.contains(repo.id) {
                        seen.insert(repo.id)
                        repos.append(repo)
                    }
                    // a repo directory never contains another repo at the top
                    // level; keep scanning siblings, not the repo itself
                    continue
                }
                if gitIsFile {
                    // a .git file marks a linked worktree of some other repo;
                    // the owning repo is discovered on its own and lists this
                    // folder as a worktree row, so it must not become a group
                    continue
                }
                await walk(child, level: level + 1)
            }
        }
        await addRepoIfPresent(url)
        await walk(url, level: 0)
        return repos.sorted { $0.path < $1.path }
    }

    private func describeRepo(at dir: URL) async -> GitRepoInfo? {
        var isBare = false
        if let out = try? await runGit(["rev-parse", "--is-bare-repository"], cwd: dir) {
            isBare = out.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        }
        // HEAD would report the checked-out branch, not the trunk, hiding
        // the return-to-default action exactly when it is needed
        let defaultBranch = await defaultBranchName(repoID: dir.path)
        // git resolves /var to /private/var etc, so normalize the repo root
        // the same way git reports worktree paths
        let path = dir.standardizedFileURL.resolvingSymlinksInPath().path
        let normalized = path.hasPrefix("/var/") ? "/private" + path : path
        return GitRepoInfo(
            id: normalized,
            path: normalized,
            name: dir.lastPathComponent,
            defaultBranch: defaultBranch,
            isBare: isBare
        )
    }

    // MARK: - Worktrees

    func loadWorktrees(repo: GitRepoInfo) async throws -> [WorktreeEntry] {
        // --porcelain output is stanzas separated by blank lines; each stanza
        // starts with a "worktree <path>" attribute line
        let out = try await runGit(["worktree", "list", "--porcelain"], cwd: URL(fileURLWithPath: repo.path))
        var entries: [WorktreeEntry] = []
        var stanzas: [[String]] = []
        var current: [String] = []
        for line in out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { stanzas.append(current); current = [] }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { stanzas.append(current) }
        let stanzasWork = stanzas
        for (index, stanza) in stanzasWork.enumerated() {
            var path: String? = nil
            var head: String? = nil
            var branch: String? = nil
            var bare = false
            var detached = false
            for line in stanza {
                if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
                else if line.hasPrefix("HEAD ") { head = String(line.dropFirst("HEAD ".count)) }
                // porcelain emits the full ref (refs/heads/x); strip to the short name
                else if line.hasPrefix("branch ") { branch = String(line.dropFirst("branch ".count)).replacingOccurrences(of: "refs/heads/", with: "") }
                else if line == "bare" { bare = true }
                else if line == "detached" { detached = true }
            }
            guard let wtPath = path else { continue }
            let mainFlag = index == 0
            let stale = !FileManager.default.fileExists(atPath: wtPath)
            let size = stale || bare ? 0 : directorySize(URL(fileURLWithPath: wtPath))
            var dirty = 0
            if !stale && !bare {
                dirty = await dirtyFileCount(URL(fileURLWithPath: wtPath))
            }
            let (date, author, subject, committer, email) = await lastCommit(cwd: URL(fileURLWithPath: wtPath), sha: head)
            var commitCount = 0
            if !stale && !bare {
                if let out = try? await runGit(["rev-list", "--count", "HEAD"], cwd: URL(fileURLWithPath: wtPath)) {
                    commitCount = Int(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                }
            }
            var createdAt: Date? = nil
            if !stale {
                let gitPath = URL(fileURLWithPath: wtPath).appendingPathComponent(".git")
                if let attrs = try? FileManager.default.attributesOfItem(atPath: gitPath.path),
                   let mtime = attrs[.modificationDate] as? Date {
                    createdAt = mtime
                }
            }
            let shortSHA: String? = detached ? head.map { String($0.prefix(7)) } : nil
            entries.append(WorktreeEntry(
                id: wtPath,
                repoID: repo.id,
                path: wtPath,
                branch: branch,
                detachedSHA: shortSHA,
                isMainWorktree: mainFlag,
                isStale: stale,
                dirtyFileCount: dirty,
                sizeBytes: size,
                lastCommitDate: date,
                lastCommitAuthor: author,
                lastCommitSubject: subject,
                lastCommitCommitter: committer,
                lastCommitEmail: email,
                commitCount: commitCount,
                createdAt: createdAt
            ))
        }
        return entries
    }

    private func branchCheckoutMap(repo: GitRepoInfo) async throws -> [String: String] {
        // map of branch name -> worktree path holding it
        var map: [String: String] = [:]
        let out = try await runGit(["worktree", "list", "--porcelain"], cwd: URL(fileURLWithPath: repo.path))
        var currentPath: String? = nil
        for line in out.split(separator: "\n").map(String.init) {
            if line.hasPrefix("worktree ") { currentPath = String(line.dropFirst("worktree ".count)) }
            if line.hasPrefix("branch "), let p = currentPath {
                map[String(line.dropFirst("branch ".count)).replacingOccurrences(of: "refs/heads/", with: "")] = p
            }
        }
        return map
    }

    private func isBranchCheckedOut(_ name: String, repo: URL) async -> Bool {
        guard let out = try? await runGit(["worktree", "list", "--porcelain"], cwd: repo) else { return false }
        for line in out.split(separator: "\n").map(String.init) {
            if line.hasPrefix("branch ") {
                let branch = String(line.dropFirst("branch ".count)).replacingOccurrences(of: "refs/heads/", with: "")
                if branch == name { return true }
            }
        }
        return false
    }

    private func dirtyFileCount(_ dir: URL) async -> Int {
        guard let out = try? await runGit(["status", "--porcelain"], cwd: dir) else { return 0 }
        return out.split(separator: "\n").filter { !$0.isEmpty }.count
    }

    private func lastCommit(cwd: URL, sha: String?) async -> (Date?, String?, String?, String?, String?) {
        // %x09 is a tab, used as a parse-safe separator
        guard let sha else { return (nil, nil, nil, nil, nil) }
        guard let out = try? await runGit(["show", "-s", "--format=%cI%x09%an%x09%s%x09%cn%x09%ce", sha], cwd: cwd) else {
            return (nil, nil, nil, nil, nil)
        }
        let parts = out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t", maxSplits: 4).map(String.init)
        guard parts.count == 5 else { return (nil, nil, nil, nil, nil) }
        let date = ISO8601DateFormatter().date(from: parts[0])
        return (date, parts[1], parts[2], parts[3], parts[4])
    }

    // MARK: - Branches

    func loadBranches(repo: GitRepoInfo) async throws -> [BranchEntry] {
        guard let defaultBranch = repo.defaultBranch else { return [] }
        let out = try await runGit(["for-each-ref", "--format=%(refname:short)%09%(objectname)%09%(committerdate:iso-strict)%09%(authorname)%09%(contents:subject)%09%(committername)%09%(committeremail)", "refs/heads/"], cwd: URL(fileURLWithPath: repo.path))
        let checkoutMap = try await branchCheckoutMap(repo: repo)
        // One --merged call per repo instead of one per branch: a repo with
        // 40 branches spawned 40 identical git processes before
        let mergedNames: Set<String>
        if let mergedOut = try? await runGit(["branch", "--merged", defaultBranch, "--format", "%(refname:short)"], cwd: URL(fileURLWithPath: repo.path)) {
            mergedNames = Set(mergedOut.split(separator: "\n").map(String.init))
        } else {
            mergedNames = []
        }
        var entries: [BranchEntry] = []
        for line in out.split(separator: "\n").map(String.init) {
            let parts = line.split(separator: "\t", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 7 else { continue }
            let name = parts[0]
            let isDefault = name == defaultBranch
            let checkedOut = checkoutMap[name] != nil
            var merged = true
            var squash = false
            var ahead = 0
            var behind = 0
            if !isDefault {
                merged = mergedNames.contains(name)
                // squash merges put the PR content into the default branch
                // without making the branch tip an ancestor of it, so
                // git branch --merged never lists them; git cherry marks each
                // branch commit "-" when a patch-equivalent commit exists in
                // the default branch, so all-"-" means squash-merged
                if !merged, !checkedOut,
                   let cherryOut = try? await runGit(["cherry", defaultBranch, name], cwd: URL(fileURLWithPath: repo.path)) {
                    let marks = cherryOut.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).prefix(1) }
                    squash = !marks.isEmpty && marks.allSatisfy { $0 == "-" }
                }
                if let cntOut = try? await runGit(["rev-list", "--left-right", "--count", "\(defaultBranch)...\(name)"], cwd: URL(fileURLWithPath: repo.path)) {
                    let counts = cntOut.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t").map(String.init)
                    if counts.count == 2, let l = Int(counts[0].trimmingCharacters(in: .whitespaces)), let r = Int(counts[1].trimmingCharacters(in: .whitespaces)) {
                        behind = l
                        ahead = r
                    }
                }
            }
            let date = ISO8601DateFormatter().date(from: parts[2])
            var commitCount = 0
            if let cntOut = try? await runGit(["rev-list", "--count", name], cwd: URL(fileURLWithPath: repo.path)) {
                commitCount = Int(cntOut.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            }
            var creationDate: Date? = nil
            if let reflogOut = try? await runGit(["reflog", "show", "--format=%cd", "--date=iso-strict", name], cwd: URL(fileURLWithPath: repo.path)) {
                if let lastLine = reflogOut.split(separator: "\n").map(String.init).filter({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }).last {
                    creationDate = ISO8601DateFormatter().date(from: lastLine.trimmingCharacters(in: .whitespaces))
                }
            }
            entries.append(BranchEntry(
                id: repo.id + "/" + name,
                repoID: repo.id,
                name: name,
                isDefault: isDefault,
                isMergedIntoDefault: merged,
                aheadOfDefault: ahead,
                behindDefault: behind,
                checkedOutInWorktree: checkedOut,
                mergedViaSquash: squash,
                lastCommitDate: date,
                lastCommitAuthor: parts[3],
                lastCommitSubject: parts[4],
                creationDate: creationDate,
                committer: parts[5],
                // for-each-ref wraps emails in angle brackets, %ce does not
                committerEmail: parts[6].trimmingCharacters(in: CharacterSet(charactersIn: "<>")),
                commitCount: commitCount
            ))
        }
        return entries.sorted { $0.name < $1.name }
    }

    // MARK: - Mutations (all user-confirmed upstream)

    func removeWorktree(_ entry: WorktreeEntry, force: Bool) async throws {
        guard !entry.isMainWorktree else { throw GitCleanupError.mainWorktreeProtected }
        guard !entry.isStale else { throw GitCleanupError.staleEntry(entry.path) }
        let repo = URL(fileURLWithPath: entry.repoID)
        do {
            if force {
                _ = try await runGit(["worktree", "remove", "--force", entry.path], cwd: repo)
            } else {
                _ = try await runGit(["worktree", "remove", entry.path], cwd: repo)
            }
        } catch GitCleanupError.gitFailed(let message) where message.contains("dirty") {
            throw GitCleanupError.dirtyWorktree(entry.path)
        }
    }

    func deleteBranch(_ entry: BranchEntry, allowUnmerged: Bool = false) async throws {
        // Live checkout check: the scan snapshot may be stale when the paired
        // worktree was removed in the same batch just before this call.
        let stillCheckedOut = await isBranchCheckedOut(entry.name, repo: URL(fileURLWithPath: entry.repoID))
        guard !entry.isDefault && !stillCheckedOut
            && (entry.isMergedIntoDefault || entry.mergedViaSquash || allowUnmerged) else {
            throw GitCleanupError.branchProtected(entry.name)
        }
        // -d only for normal merges: git refuses unmerged branches, never -D.
        // Squash-merged branches fail the -d ancestry check, but the patch is
        // already in the default branch, so -D is safe for them.
        if entry.mergedViaSquash && !entry.isMergedIntoDefault {
            _ = try await runGit(["branch", "-D", entry.name], cwd: URL(fileURLWithPath: entry.repoID))
        } else if entry.isMergedIntoDefault {
            _ = try await runGit(["branch", "-d", entry.name], cwd: URL(fileURLWithPath: entry.repoID))
        } else {
            _ = try await runGit(["branch", "-D", entry.name], cwd: URL(fileURLWithPath: entry.repoID))
        }
    }

    func pruneWorktrees(repo: GitRepoInfo) async throws {
        _ = try await runGit(["worktree", "prune"], cwd: URL(fileURLWithPath: repo.id))
    }

    func switchMainCheckout(_ entry: WorktreeEntry) async throws {
        guard entry.isMainWorktree else { throw GitCleanupError.mainWorktreeProtected }
        guard entry.dirtyFileCount == 0 else { throw GitCleanupError.dirtyWorktree(entry.path) }
        guard let defaultBranch = await defaultBranchName(repoID: entry.repoID) else {
            throw GitCleanupError.gitFailed("no default branch found")
        }
        guard entry.branch != defaultBranch else {
            throw GitCleanupError.gitFailed("already on \(defaultBranch)")
        }
        let cwd = URL(fileURLWithPath: entry.path)
        // the branch ref may be gone (deleted while checked out elsewhere or
        // straight after a branch cleanup), recreate it from the checkout
        let refExists: Bool
        do {
            _ = try await runGit(["rev-parse", "--verify", "refs/heads/\(defaultBranch)"], cwd: cwd)
            refExists = true
        } catch {
            refExists = false
        }
        if refExists {
            _ = try await runGit(["switch", defaultBranch], cwd: cwd)
        } else {
            _ = try await runGit(["switch", "-c", defaultBranch], cwd: cwd)
        }
    }

    // Whole-repo removal. The repo root alone is not enough: linked
    // worktrees live outside repo.path (siblings or anywhere else), and
    // deleting the .git folder without them would leave folders that git
    // still thinks are live worktrees. So the Trash set is the root plus
    // every linked worktree path that is not already inside the root.
    func removeRepository(_ repo: GitRepoInfo, worktrees: [WorktreeEntry]) async throws {
        // dedup inline: the app's normalizedDeletionURLs lives in UndoManager,
        // which the SPM harness does not compile, so this stays self-contained
        let fm = FileManager.default
        var unique = Set<String>()
        for path in [repo.path] + worktrees.map({ $0.path }) {
            // resolvingSymlinksInPath matches how repo.path was normalized
            // during the scan (/var -> /private/var), otherwise the same folder
            // enters twice and trashing the first copy fails the second
            unique.insert(URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path)
        }
        let kept = unique.filter { path in
            // a path inside another kept path disappears with its parent;
            // dropping it avoids a guaranteed-failure trash call
            !unique.contains { other in
                other != path && path.hasPrefix(other + "/")
            }
        }
        // shallow first: trashing a nested path before its parent would
        // make the parent trash fail with a missing item
        for path in kept.sorted() {
            let url = URL(fileURLWithPath: path)
            var resultingURL: NSURL? = nil
            do {
                try fm.trashItem(at: url, resultingItemURL: &resultingURL)
            } catch {
                throw GitCleanupError.gitFailed(String(localized: "Moving \(String(url.lastPathComponent)) to the Trash failed: \(String(error.localizedDescription))"))
            }
        }
    }

    private func defaultBranchName(repoID: String) async -> String? {
        let cwd = URL(fileURLWithPath: repoID)
        // HEAD follows the current checkout, so it is only the last resort;
        // prefer the configured remote HEAD, then conventional main/master
        let candidates: [String] = [
            "refs/remotes/origin/HEAD",
            "refs/heads/main",
            "refs/heads/master",
        ]
        for ref in candidates {
            if let out = try? await runGit(["symbolic-ref", "--short", ref], cwd: cwd) {
                let name = out.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { return name.replacingOccurrences(of: "origin/", with: "") }
            } else if ref.hasPrefix("refs/heads/"),
                      (try? await runGit(["rev-parse", "--verify", ref], cwd: cwd)) != nil {
                return String(ref.dropFirst("refs/heads/".count))
            }
        }
        if let out = try? await runGit(["symbolic-ref", "--short", "HEAD"], cwd: cwd) {
            let name = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        return nil
    }

    // MARK: - Sizing

    private func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
