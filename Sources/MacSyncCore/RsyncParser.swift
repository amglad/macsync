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

    public var id: String { "\(kind.rawValue):\(path)" }
}

public struct RsyncPreview: Sendable {
    public var changes: [RsyncChange]

    public init(changes: [RsyncChange]) { self.changes = changes }

    public func changes(_ kind: RsyncChange.Kind) -> [RsyncChange] { changes.filter { $0.kind == kind } }
    public func count(_ kind: RsyncChange.Kind) -> Int { changes.reduce(0) { $0 + ($1.kind == kind ? 1 : 0) } }

    /// Lines the real run is expected to print (used for the progress bar).
    public func expectedLineCount(includeDeletes: Bool) -> Int {
        changes.filter { includeDeletes || $0.kind != .deleted }.count
    }

    public var isEmpty: Bool { changes.isEmpty }
}

/// Parses itemized output from openrsync (macOS 15+) and samba rsync 2.6.9 / 3.x.
public enum RsyncParser {
    public static func parse(_ output: String) -> RsyncPreview {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        var changes = lines.compactMap(parseLine)
        // When the target folder itself doesn't exist yet, openrsync's dry run prints
        // "cd+++++++ ./" and then shows files as "<f......." — they're all new.
        if lines.contains(where: { $0.hasPrefix("cd+++") && $0.hasSuffix(" ./") }) {
            changes = changes.map { c in
                var c = c
                if c.kind != .deleted { c.kind = .created }
                return c
            }
        }
        return RsyncPreview(changes: changes)
    }

    /// Returns nil for lines that aren't itemized changes (warnings, stats, blank lines).
    public static func parseLine(_ rawLine: String) -> RsyncChange? {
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
        return RsyncChange(kind: kind, path: path, isDirectory: isDirectory, code: code)
    }
}
