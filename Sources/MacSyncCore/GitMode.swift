import Foundation

/// "Git repo mode": sync only the working tree, the way `git status` sees it.
/// Built on THIS Mac from the repo's .gitignore files (the other Mac's clone has the same ones).
public struct GitMode: Sendable, Equatable {
    /// File of rsync exclude patterns translated from .gitignore rules; passed with --exclude-from.
    public var excludeFile: String?
    /// Working-tree files (and their folders) that git includes but the patterns above would
    /// wrongly skip (`!negations`, tracked files matching an ignore rule, a parent repo's rules
    /// leaking into a submodule). Passed with --include-from BEFORE the excludes.
    public var includeFile: String?

    public init(excludeFile: String?, includeFile: String? = nil) {
        self.excludeFile = excludeFile
        self.includeFile = includeFile
    }

    /// True if `folder` is the top of a git repo (.git directory, or a .git file for submodules/worktrees).
    public static func isRepo(_ folder: String) -> Bool {
        let root = (folder as NSString).expandingTildeInPath
        return FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git"))
    }

    /// Builds the rule files for `repo` (on THIS Mac) and returns a GitMode using them.
    ///
    /// 1. Every .gitignore (repo, nested repos, submodules) translated to rsync patterns. These
    ///    also protect the other Mac's ignored build output, which may not exist here.
    /// 2. If git is available: the exact ignored paths git reports here (adds global excludes
    ///    etc.), and an include list for working-tree files the patterns would wrongly skip,
    ///    found by comparing `git ls-files` with what rsync would actually send.
    public static func prepare(repo: String, extraExcludes: [String] = RsyncCommand.defaultExcludes) async throws -> GitMode {
        let root = (repo as NSString).expandingTildeInPath
        var excludes = excludePatterns(repo: root)
        var includes: [String] = []

        if FileManager.default.isExecutableFile(atPath: gitPath) {
            var wanted: [String] = []
            for sub in repoRoots(root: root) {
                let abs = sub.isEmpty ? root : (root as NSString).appendingPathComponent(sub)
                let prefix = sub.isEmpty ? "" : sub + "/"
                for f in await gitList(abs, ["ls-files", "-z", "-co", "--exclude-standard"]) {
                    let rel = prefix + f
                    var isDir: ObjCBool = false
                    // skip submodule entries (directories); their files come from their own listing
                    if FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(rel), isDirectory: &isDir),
                       !isDir.boolValue {
                        wanted.append(rel)
                    }
                }
                for f in await gitList(abs, ["ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory"]) {
                    excludes.append("/" + prefix + f)
                }
            }
            let excludeFile = try writeTemp(excludes, name: "exclude")
            let sent = await localListing(root: root, excludeFile: excludeFile, extraExcludes: extraExcludes)
            let missing = wanted.filter { !sent.contains($0) }
            var dirs = Set<String>()
            for f in missing {
                var d = (f as NSString).deletingLastPathComponent
                while !d.isEmpty && dirs.insert(d).inserted { d = (d as NSString).deletingLastPathComponent }
            }
            includes = dirs.sorted().map { "/\($0)/" } + missing.map { "/\($0)" }
            let includeFile = includes.isEmpty ? nil : try writeTemp(includes, name: "include")
            return GitMode(excludeFile: excludeFile, includeFile: includeFile)
        }
        return GitMode(excludeFile: try writeTemp(excludes, name: "exclude"))
    }

    static let gitPath = "/usr/bin/git"

    private static func writeTemp(_ lines: [String], name: String) throws -> String {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsync-git-\(name)-\(UUID().uuidString).txt")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }

    /// NUL-separated output of a git command run in `dir` (empty on failure).
    private static func gitList(_ dir: String, _ args: [String]) async -> [String] {
        guard let r = try? await ProcessRunner().run(executable: gitPath, arguments: ["-C", dir] + args),
              r.succeeded else { return [] }
        return r.stdout.split(separator: "\0").map(String.init).filter { !$0.isEmpty }
    }

    /// Files rsync would send from `root` with the exclude rules (dry run into an empty folder).
    private static func localListing(root: String, excludeFile: String, extraExcludes: [String]) async -> Set<String> {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-empty-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        var args = ["-a", "-n", "--out-format=%n", "--exclude=.git", "--exclude-from=\(excludeFile)"]
        args += extraExcludes.map { "--exclude=\($0)" }
        args += [root.hasSuffix("/") ? root : root + "/", empty.path + "/"]
        guard let r = try? await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args) else { return [] }
        return Set(r.stdout.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasSuffix("/") })
    }

    /// The repo itself ("") and every nested repo/submodule below it (relative paths).
    static func repoRoots(root: String) -> [String] {
        var roots = [""]
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil) else { return roots }
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.path
        for case let url as URL in e where url.lastPathComponent == ".git" {
            e.skipDescendants()
            let dir = url.deletingLastPathComponent().standardizedFileURL.path
            if dir != rootPath { roots.append(String(dir.dropFirst(rootPath.count + 1))) }
        }
        return roots
    }

    /// All .gitignore rules in the repo (and nested repos/submodules), plus .git/info/exclude,
    /// translated to rsync exclude patterns anchored at the folder being synced.
    public static func excludePatterns(repo: String) -> [String] {
        let root = (repo as NSString).expandingTildeInPath
        var out: [String] = []
        let infoExclude = (root as NSString).appendingPathComponent(".git/info/exclude")
        if let text = try? String(contentsOfFile: infoExclude, encoding: .utf8) {
            out += translate(text, dir: "")
        }
        for rel in gitignoreFiles(root: root) {
            guard let text = try? String(contentsOfFile: (root as NSString).appendingPathComponent(rel), encoding: .utf8)
            else { continue }
            out += translate(text, dir: (rel as NSString).deletingLastPathComponent)
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// Relative paths of .gitignore files, not looking inside any .git folder.
    static func gitignoreFiles(root: String, limit: Int = 5000) -> [String] {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root),
                                                     includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [], errorHandler: nil) else { return [] }
        var found: [String] = []
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.path
        for case let url as URL in e {
            let name = url.lastPathComponent
            if name == ".git" { e.skipDescendants(); continue }
            if name == ".gitignore" {
                let full = url.standardizedFileURL.path
                found.append(String(full.dropFirst(rootPath.count + 1)))
                if found.count >= limit { break }
            }
        }
        return found.sorted()
    }

    /// Translates one .gitignore's text (located in `dir`, relative to the sync root; "" = root).
    ///
    /// - `name` (no slash) matches at any depth below `dir`.
    /// - `/name` or `a/b` (a slash before the end) is relative to `dir` only.
    /// - A trailing `/` (directories only) and `*`, `?`, `[…]`, `**` mean the same in rsync.
    /// - `!negations` are skipped: those files stay excluded, so they're never synced or deleted
    ///   (the safe direction).
    public static func translate(_ text: String, dir: String) -> [String] {
        var out: [String] = []
        let base = dir.isEmpty ? "" : "/" + dir
        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            var line = String(raw)
            while line.hasSuffix(" ") && !line.hasSuffix("\\ ") { line.removeLast() }
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("!") { continue }
            if line.hasPrefix("\\#") || line.hasPrefix("\\!") { line.removeFirst() }
            line = line.replacingOccurrences(of: "\\ ", with: " ")

            let dirOnly = line.hasSuffix("/")
            var core = dirOnly ? String(line.dropLast()) : line
            if core.isEmpty || core == "/" { continue }
            // "**/name" means name at any depth: same as an unanchored name.
            while core.hasPrefix("**/") { core.removeFirst(3) }
            if core.isEmpty { continue }
            let anchored = core.hasPrefix("/") || core.contains("/")
            if core.hasPrefix("/") { core.removeFirst() }
            let suffix = dirOnly ? "/" : ""

            if anchored {
                out.append("\(base)/\(core)\(suffix)")
            } else if dir.isEmpty {
                out.append("\(core)\(suffix)")                  // unanchored: any depth
            } else {
                out.append("\(base)/\(core)\(suffix)")          // directly inside dir
                out.append("\(base)/**/\(core)\(suffix)")       // or deeper
            }
        }
        return out
    }
}

/// Which branch/commit a repo is on, read straight from .git (no git binary needed).
public struct GitHead: Equatable, Sendable {
    public var branch: String?
    public var commit: String?

    public init(branch: String?, commit: String?) {
        self.branch = branch
        self.commit = commit
    }

    public var shortCommit: String? { commit.map { String($0.prefix(7)) } }

    /// "main @ a1b2c3d", "detached @ a1b2c3d", or "main".
    public var description: String {
        switch (branch, shortCommit) {
        case let (b?, c?): "\(b) @ \(c)"
        case let (nil, c?): "detached @ \(c)"
        case let (b?, nil): b
        default: "unknown"
        }
    }

    /// Reads HEAD from a repo folder (follows a `.git` file's "gitdir:" for submodules/worktrees).
    public static func read(repo: String) -> GitHead? {
        let root = (repo as NSString).expandingTildeInPath
        var gitDir = (root as NSString).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitDir, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue {
            guard let text = try? String(contentsOfFile: gitDir, encoding: .utf8),
                  let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir:") else { return nil }
            let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            gitDir = target.hasPrefix("/") ? target : (root as NSString).appendingPathComponent(target)
        }
        return read(gitDir: gitDir)
    }

    /// Reads HEAD from a .git directory (or a partial copy holding HEAD, packed-refs and refs/heads).
    public static func read(gitDir: String) -> GitHead? {
        guard let head = try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent("HEAD"), encoding: .utf8)
        else { return nil }
        let h = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard h.hasPrefix("ref:") else {
            return GitHead(branch: nil, commit: h.isEmpty ? nil : h)
        }
        let ref = h.dropFirst(4).trimmingCharacters(in: .whitespaces)
        let branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
        if let loose = try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent(ref), encoding: .utf8) {
            let c = loose.trimmingCharacters(in: .whitespacesAndNewlines)
            if !c.isEmpty { return GitHead(branch: branch, commit: c) }
        }
        if let packed = try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent("packed-refs"), encoding: .utf8) {
            for line in packed.split(whereSeparator: \.isNewline) where line.hasSuffix(" " + ref) {
                return GitHead(branch: branch, commit: String(line.split(separator: " ")[0]))
            }
        }
        return GitHead(branch: branch, commit: nil)   // new branch with no commits yet
    }
}
