import Foundation

/// Which files get a line diff: code and text, judged by name and by content.
public enum DiffSupport {
    public static let maxFileBytes: Int64 = 2_000_000
    public static let maxDiffLines = 5_000

    static let textExtensions: Set<String> = [
        "swift", "m", "mm", "h", "hh", "hpp", "hxx", "c", "cc", "cpp", "cxx", "ipp", "inl", "tpp",
        "cmake", "txt", "md", "markdown", "rst", "json", "jsonc", "yaml", "yml", "toml", "xml", "plist",
        "jucer", "py", "pyi", "js", "mjs", "cjs", "ts", "tsx", "jsx", "vue", "svelte", "html", "htm", "css",
        "scss", "sass", "less", "sh", "bash", "zsh", "fish", "rb", "go", "rs", "java", "kt", "kts", "scala",
        "gradle", "groovy", "xcconfig", "pbxproj", "xcscheme", "xcsettings", "xcworkspacedata", "entitlements",
        "strings", "stringsdict", "ini", "cfg", "conf", "config", "csv", "tsv", "sql", "lua", "php", "pl",
        "r", "dart", "cs", "fs", "vb", "ps1", "bat", "cmd", "mk", "make", "ninja", "gn", "gni", "bzl",
        "proto", "graphql", "gql", "glsl", "vert", "frag", "metal", "hlsl", "wgsl", "cu", "asm", "s",
        "tex", "bib", "env", "lock", "properties", "editorconfig", "svg", "preset", "patch", "diff", "log",
    ]
    static let textNames: Set<String> = [
        "makefile", "gnumakefile", "cmakelists.txt", "podfile", "gemfile", "rakefile", "dockerfile",
        "brewfile", "fastfile", "appfile", "package.swift", "license", "licence", "readme", "authors",
        "changelog", "copying", "notice", "codeowners", "procfile", "justfile", "vagrantfile",
    ]

    /// Could this be a code/text file, going by its name?
    public static func isTextName(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        if textNames.contains(name) { return true }
        if name.hasPrefix(".") && !name.dropFirst().contains(".") { return true }   // .gitignore, .clang-format …
        let ext = (name as NSString).pathExtension
        return !ext.isEmpty && textExtensions.contains(ext)
    }

    /// True if the data looks like text: no NUL bytes in the first 8 KB.
    public static func looksLikeText(_ data: Data) -> Bool {
        !data.prefix(8192).contains(0)
    }
}

public struct DiffLine: Hashable, Sendable {
    public enum Kind: Sendable { case context, added, removed, hunk, note }
    public var kind: Kind
    public var text: String
    public var oldNumber: Int?
    public var newNumber: Int?
}

public struct FileDiff: Sendable {
    public var lines: [DiffLine]
    public var added: Int
    public var removed: Int
    /// Set when the diff was cut short.
    public var truncated: Bool

    public var isEmpty: Bool { added == 0 && removed == 0 }
}

/// Parses `diff -u` / `git diff --no-index` output.
public enum UnifiedDiff {
    public static func parse(_ text: String, maxLines: Int = DiffSupport.maxDiffLines) -> FileDiff {
        var lines: [DiffLine] = []
        var old = 0, new = 0, added = 0, removed = 0
        var inHunk = false
        var truncated = false
        // Split on "\n" at the byte level. (Swift treats "\r\n" as ONE Character, so splitting a
        // String on "\n" leaves Windows-style (CRLF) lines glued together — that made whole hunks
        // of CRLF files look like a single unchanged line.) Then drop each line's trailing "\r".
        for var line in text.components(separatedBy: "\n") {
            if line.hasSuffix("\r") { line.removeLast() }
            if line.hasPrefix("@@") {
                // @@ -a,b +c,d @@ optional section
                let parts = line.split(separator: " ")
                if parts.count >= 3 {
                    old = Int(parts[1].dropFirst().split(separator: ",")[0]) ?? 0
                    new = Int(parts[2].dropFirst().split(separator: ",")[0]) ?? 0
                }
                inHunk = true
                lines.append(DiffLine(kind: .hunk, text: line))
            } else if !inHunk {
                continue                                           // file headers (diff --git, ---, +++ …)
            } else if line.hasPrefix("+") {
                lines.append(DiffLine(kind: .added, text: String(line.dropFirst()), newNumber: new))
                new += 1; added += 1
            } else if line.hasPrefix("-") {
                lines.append(DiffLine(kind: .removed, text: String(line.dropFirst()), oldNumber: old))
                old += 1; removed += 1
            } else if line.hasPrefix(" ") {
                lines.append(DiffLine(kind: .context, text: String(line.dropFirst()), oldNumber: old, newNumber: new))
                old += 1; new += 1
            } else if line.hasPrefix("\\") {
                lines.append(DiffLine(kind: .note, text: line))   // "\ No newline at end of file"
            }
            if lines.count >= maxLines { truncated = true; break }
        }
        return FileDiff(lines: lines, added: added, removed: removed, truncated: truncated)
    }
}

/// Produces the diff for one file of a preview: "what the target will become".
public enum DiffEngine {
    public enum Result: Sendable {
        case diff(FileDiff)
        /// Same bytes on both sides (only dates/permissions differ).
        case identical
        case notText(before: Int64?, after: Int64?)
        case tooLarge(Int64)
        case failed(String)
    }

    /// - Parameters:
    ///   - before: the target's current copy (nil if the file doesn't exist there yet)
    ///   - after: the source's copy (nil if the file is being deleted)
    public static func diff(path: String, before: String?, after: String?) async -> Result {
        let fm = FileManager.default
        func size(_ p: String?) -> Int64? {
            guard let p else { return nil }
            return (try? fm.attributesOfItem(atPath: p)[.size] as? NSNumber)?.int64Value
        }
        let bs = size(before), as_ = size(after)
        guard DiffSupport.isTextName(path) else { return .notText(before: bs, after: as_) }
        if max(bs ?? 0, as_ ?? 0) > DiffSupport.maxFileBytes { return .tooLarge(max(bs ?? 0, as_ ?? 0)) }
        for p in [before, after].compactMap({ $0 }) {
            guard let h = FileHandle(forReadingAtPath: p) else { return .failed("Couldn't read \(p)") }
            let head = (try? h.read(upToCount: 8192)) ?? Data()
            try? h.close()
            if !DiffSupport.looksLikeText(head) { return .notText(before: bs, after: as_) }
        }
        let a = before ?? "/dev/null", b = after ?? "/dev/null"
        // git diff gives nicer hunks; fall back to diff(1) if git isn't installed.
        let useGit = FileManager.default.isExecutableFile(atPath: "/usr/bin/git")
        let exe = useGit ? "/usr/bin/git" : "/usr/bin/diff"
        // Pin the settings that could change git's output, whatever is in ~/.gitconfig.
        let args = useGit
            ? ["-c", "core.quotepath=off", "-c", "color.ui=never", "-c", "diff.noprefix=false", "-c", "diff.mnemonicprefix=false",
               "diff", "--no-index", "--no-color", "--no-ext-diff", "--no-textconv", "-U3", "--", a, b]
            : ["-u", a, b]
        guard let r = try? await ProcessRunner().run(executable: exe, arguments: args) else {
            return .failed("Couldn't run \(exe)")
        }
        // exit 0 = same, 1 = different; anything else is an error
        guard r.exitCode == 0 || r.exitCode == 1 else {
            return .failed(r.stderr.isEmpty ? "diff exited with \(r.exitCode)" : r.stderr)
        }
        if r.exitCode == 0 { return .identical }
        let parsed = UnifiedDiff.parse(r.stdout)
        if parsed.isEmpty {
            // diff says the files differ but we found no changed lines: don't pretend "+0 −0".
            return .failed("The files differ, but macsync couldn't read the line changes.\n\n"
                           + String(r.stdout.prefix(600)))
        }
        return .diff(parsed)
    }
}

extension RsyncCommand {
    /// Copies ONE file from the other Mac into `dest` (read-only there; through the guard).
    public static func singleFileFetchArguments(remotePath: String, relativeFile: String, remote: RemoteSettings,
                                                into dest: String, sshCommand: String = defaultSSHCommand) -> [String] {
        var base = normalizedRemotePath(remotePath)
        if base == "./" { base = "" }
        return ["-a", "-e", sshCommand,
                "\(remote.destination):\(shellQuote(base + relativeFile))",
                dest.hasSuffix("/") ? dest : dest + "/"]
    }

    /// An rsync exclude rule matching exactly `relativePath` at the top of the transfer.
    /// rsync only treats `\` as an escape when the pattern has wildcards, so escape only then.
    public static func exactExclude(_ relativePath: String) -> String {
        let wild = CharacterSet(charactersIn: "*?[")
        var p = relativePath
        if p.rangeOfCharacter(from: wild) != nil {
            p = p.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "*", with: "\\*")
                .replacingOccurrences(of: "?", with: "\\?")
                .replacingOccurrences(of: "[", with: "\\[")
        }
        return "/" + p
    }
}
