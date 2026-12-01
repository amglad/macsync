import Foundation

/// The folders on THIS Mac that the other Mac's MacSync key may sync, stored one absolute path
/// per line in ~/.macsync/allowed-folders. The guard script (scripts/rsync-only.sh) reads the
/// same file and is what actually enforces it; this type just edits it. Empty means nothing is
/// allowed.
public struct AllowList: Sendable {
    public let fileURL: URL
    public let homeDirectory: String

    public init(homeDirectory: String = NSHomeDirectory()) {
        self.homeDirectory = homeDirectory
        fileURL = URL(fileURLWithPath: homeDirectory).appendingPathComponent(".macsync/allowed-folders")
    }

    public static let header = """
    # MacSync: folders on this Mac that the OTHER Mac may push to / pull from over SSH.
    # One absolute path per line. Anything inside a listed folder is included.
    # Empty = nothing allowed. Edit with MacSync's "Allow the other Mac to sync this folder"
    # checkbox or `scripts/setup-ssh.sh allow|disallow <folder>`.
    """

    public func load() -> [String] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") }
    }

    public func save(_ folders: [String]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let body = AllowList.header + "\n" + folders.map { $0 + "\n" }.joined()
        try body.write(to: fileURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// True if `folder` (or a folder containing it) is on the list.
    public func allows(_ folder: String) -> Bool {
        guard let target = AllowList.realPath(folder) else { return false }
        return load().contains { entry in
            guard let r = AllowList.realPath(entry), problem(with: r) == nil else { return false }
            return target == r || target.hasPrefix(r + "/")
        }
    }

    public func contains(_ folder: String) -> Bool {
        guard let r = AllowList.realPath(folder) else { return false }
        return load().contains { AllowList.realPath($0) == r }
    }

    @discardableResult
    public func add(_ folder: String) throws -> String {
        let expanded = (folder as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue,
              let real = AllowList.realPath(expanded) else {
            throw AllowListError.invalid("\(folder) is not an existing folder.")
        }
        if let problem = problem(with: real) { throw AllowListError.invalid(problem) }
        var list = load()
        if !list.contains(where: { AllowList.realPath($0) == real }) {
            list.append(real)
            try save(list)
        }
        return real
    }

    public func remove(_ folder: String) throws {
        let real = AllowList.realPath(folder)
        let list = load().filter { $0 != folder && (real == nil || AllowList.realPath($0) != real) }
        try save(list)
    }

    /// Same rules as `too_broad` in the guard script.
    public func problem(with realPath: String) -> String? {
        let home = AllowList.realPath(homeDirectory) ?? homeDirectory
        let parts = realPath.split(separator: "/").map(String.init)
        if parts.isEmpty { return "/ is the whole disk — choose a specific project folder." }
        if parts.count == 1 { return "\(realPath) is too broad — choose a specific project folder." }
        if parts.count == 2, ["Users", "Volumes", "private"].contains(parts[0]) {
            return "\(realPath) is too broad — choose a specific project folder."
        }
        if parts.count == 3, parts[0] == "private" {
            return "\(realPath) is too broad — choose a specific project folder."
        }
        if home == realPath || home.hasPrefix(realPath + "/") {
            return "Your whole home folder (or anything above it) can't be allowed — choose a specific project folder."
        }
        for d in [".ssh", ".macsync", "Library"] {
            let p = home + "/" + d
            if realPath == p || realPath.hasPrefix(p + "/") { return "~/\(d) can never be allowed." }
        }
        return nil
    }

    /// realpath(3): absolute path with every symlink followed. nil if it doesn't exist.
    public static func realPath(_ path: String) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        guard let r = realpath(expanded, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }
}

public enum AllowListError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let s): s }
    }
}
