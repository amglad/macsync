import Foundation

/// One line of `rsync --itemize-changes` output.
public struct RsyncChange: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable, CaseIterable {
        case created, updated, deleted, metadata

        public var title: String {
            switch self {
            case .created: "New"
            case .updated: "Changed"
            case .deleted: "Deleted"
            case .metadata: "Attributes only"
            }
        }
    }

    public var kind: Kind
    public var path: String
    public var isDirectory: Bool
    /// Raw itemize code, e.g. `>f.st......`.
    public var code: String
    /// File size in bytes, when the output carries it (`--out-format=%i %l %n`); nil otherwise.
    /// For deletions it's filled in separately (rsync doesn't print it).
    public var size: Int64?

    public var id: String { "\(kind.rawValue):\(path)" }

    public init(kind: Kind, path: String, isDirectory: Bool, code: String, size: Int64? = nil) {
        self.kind = kind
        self.path = path
        self.isDirectory = isDirectory
        self.code = code
        self.size = size
    }
}

public struct RsyncPreview: Sendable {
    public var changes: [RsyncChange]
    /// "Number of files" from `--stats` (files + folders on the sending side), if present.
    public var sourceFileCount: Int?

    public init(changes: [RsyncChange], sourceFileCount: Int? = nil) {
        self.changes = changes
        self.sourceFileCount = sourceFileCount
    }

    /// Bytes that will be copied (new + changed files).
    public var bytesToCopy: Int64 {
        changes.reduce(0) { $0 + (($1.kind == .created || $1.kind == .updated) && !$1.isDirectory ? ($1.size ?? 0) : 0) }
    }

    /// Bytes that will be deleted on the target, if known.
    public var bytesToDelete: Int64? {
        let dels = changes.filter { $0.kind == .deleted && !$0.isDirectory }
        if dels.isEmpty { return 0 }
        if dels.contains(where: { $0.size == nil }) { return nil }
        return dels.reduce(0) { $0 + ($1.size ?? 0) }
    }

    /// Files (not folders) that would be deleted.
    public var deletedFileCount: Int { changes.filter { $0.kind == .deleted && !$0.isDirectory }.count }

    /// Rough number of entries already on the target: source entries that aren't new, plus the ones to delete.
    public var estimatedTargetCount: Int? {
        guard let src = sourceFileCount else { return nil }
        return max(0, src - count(.created)) + count(.deleted)
    }

    /// Big deletions need an explicit confirmation: more than 100 files, or more than 10% of the
    /// target (ignored for fewer than 5 files, so tiny folders don't nag).
    public var isLargeDeletion: Bool {
        let n = count(.deleted)
        if n > RsyncPreview.largeDeletionCount { return true }
        guard n >= 5, let target = estimatedTargetCount, target > 0 else { return false }
        return Double(n) / Double(target) > RsyncPreview.largeDeletionFraction
    }

    public static let largeDeletionCount = 100
    public static let largeDeletionFraction = 0.10

    public func changes(_ kind: RsyncChange.Kind) -> [RsyncChange] { changes.filter { $0.kind == kind } }
    public func count(_ kind: RsyncChange.Kind) -> Int { changes.reduce(0) { $0 + ($1.kind == kind ? 1 : 0) } }

    /// Lines the real run is expected to print (used for the progress bar).
    public func expectedLineCount(includeDeletes: Bool) -> Int {
        changes.filter { includeDeletes || $0.kind != .deleted }.count
    }

    public var isEmpty: Bool { changes.isEmpty }
}

/// Parses itemized output from openrsync (macOS 15+) and samba rsync 2.6.9 / 3.x.
///
/// MacSync runs rsync with `--out-format=%i %l %n` (see `RsyncCommand.outFormat`), so each line
/// is `<itemize code> <size> <path>`. Pass `withSizes: false` for plain `--itemize-changes` output.
public enum RsyncParser {
    public static func parse(_ output: String, withSizes: Bool = false) -> RsyncPreview {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        var changes = lines.compactMap { parseLine($0, withSizes: withSizes) }
        // When the target folder itself doesn't exist yet, openrsync's dry run prints
        // "cd+++++++ ./" and then shows files as "<f......." — they're all new.
        if lines.contains(where: { $0.hasPrefix("cd+++") && $0.hasSuffix(" ./") }) {
            changes = changes.map { c in
                var c = c
                if c.kind != .deleted { c.kind = .created }
                return c
            }
        }
        return RsyncPreview(changes: changes, sourceFileCount: statsFileCount(lines))
    }

    /// "Number of files: 1,234" (samba 3 adds " (reg: …)").
    static func statsFileCount(_ lines: [String]) -> Int? {
        guard let line = lines.first(where: { $0.hasPrefix("Number of files:") }) else { return nil }
        let digits = line.dropFirst("Number of files:".count)
            .drop(while: { $0 == " " })
            .prefix(while: { $0.isNumber || $0 == "," })
            .filter(\.isNumber)
        return Int(digits)
    }

    /// Returns nil for lines that aren't itemized changes (warnings, stats, blank lines).
    public static func parseLine(_ rawLine: String, withSizes: Bool = false) -> RsyncChange? {
        let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))

        // "*deleting   path/to/file" (samba pads with spaces, openrsync uses one).
        if line.hasPrefix("*deleting") {
            let path = line.dropFirst("*deleting".count).trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { return nil }
            return RsyncChange(kind: .deleted, path: path, isDirectory: path.hasSuffix("/"), code: "*deleting")
        }

        // "YXcstpoguax path": Y = update type, X = file type, rest = attribute flags.
        guard let space = line.firstIndex(of: " ") else { return nil }
        let code = String(line[..<space])
        guard code.count >= 9, code.count <= 11 else { return nil }
        let chars = Array(code)
        guard "<>ch.".contains(chars[0]), "fdLDS".contains(chars[1]) else { return nil }
        let flagChars = chars.dropFirst(2)
        guard flagChars.allSatisfy({ ".+? acdgkloprstuxzbn".contains($0) }) else { return nil }

        var path = String(line[line.index(after: space)...])
        var size: Int64?
        if withSizes {
            // "<size> <path>"
            guard let sp = path.firstIndex(of: " "), let n = Int64(path[..<sp]) else { return nil }
            size = n
            path = String(path[path.index(after: sp)...])
        }
        // Symlinks: "name -> target"
        if chars[1] == "L", let arrow = path.range(of: " -> ") {
            path = String(path[..<arrow.lowerBound])
        }
        guard !path.isEmpty, path != "./" else { return nil }

        let isDirectory = chars[1] == "d"
        let kind: RsyncChange.Kind
        if flagChars.allSatisfy({ $0 == "+" }) {
            kind = .created
        } else if chars[0] == "." || (chars[0] == "c" && isDirectory) || chars[0] == "h" {
            // "." = no content transfer, only attributes (times/perms) differ.
            kind = .metadata
        } else {
            kind = .updated
        }
        return RsyncChange(kind: kind, path: path, isDirectory: isDirectory, code: code, size: size)
    }
}
