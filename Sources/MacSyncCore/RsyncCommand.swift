import Foundation

/// Builds rsync / ssh invocations. Kept free of UI so it can be unit-tested.
public enum RsyncCommand {
    public static let rsyncPath = "/usr/bin/rsync"
    public static let sshPath = "/usr/bin/ssh"

    /// Never prompt for a password (BatchMode) and fail fast when the other Mac is unreachable.
    public static let sshOptions = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5"]

    /// Build output and per-machine junk that should never be carried between Macs.
    /// `.git`, `.env` and other untracked files are deliberately NOT excluded.
    public static let defaultExcludes = [
        ".DS_Store",
        "build/",
        "Builds/",
        "DerivedData/",
        ".build/",
        "*.xcuserstate",
        "cmake-build-*/",
    ]

    /// Arguments for `/usr/bin/rsync` (excluding the executable itself).
    ///
    /// Only flags supported by both macOS's openrsync and samba rsync are used:
    /// `-a`, `--delete`, `--dry-run`, `--itemize-changes`, `--exclude`, `-e`.
    public static func arguments(
        pair: SyncPair,
        remote: RemoteSettings,
        direction: SyncDirection,
        dryRun: Bool,
        delete: Bool,
        sshCommand: String = defaultSSHCommand
    ) -> [String] {
        var args = ["-a", "--itemize-changes"]
        if delete { args.append("--delete") }
        if dryRun { args.append("--dry-run") }
        for pattern in excludes(for: pair) {
            args.append("--exclude=\(pattern)")
        }
        args += ["-e", sshCommand]

        let local = localSpec(pair.localPath)
        let remoteSpec = remoteSpec(pair.remotePath, remote: remote)
        switch direction {
        case .push: args += [local, remoteSpec]
        case .pull: args += [remoteSpec, local]
        }
        return args
    }

    public static var defaultSSHCommand: String {
        ([sshPath] + sshOptions).joined(separator: " ")
    }

    public static func excludes(for pair: SyncPair) -> [String] {
        var seen = Set<String>()
        return (defaultExcludes + pair.extraExcludes)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Local folder with a trailing slash so its *contents* mirror into the target.
    /// Local paths are passed straight to rsync as an argv entry, so spaces need no quoting.
    public static func localSpec(_ path: String) -> String {
        var p = (path as NSString).expandingTildeInPath
        if !p.hasSuffix("/") { p += "/" }
        return p
    }

    /// `user@host:'path/'`, quoted for the remote shell.
    ///
    /// rsync hands the remote path to ssh, which runs it through the other Mac's login shell,
    /// so spaces and quotes must be shell-escaped. A leading `~` cannot be expanded inside quotes,
    /// so `~/foo` is turned into `foo` — ssh sessions start in the home folder, and rsync
    /// resolves relative remote paths from there.
    public static func remoteSpec(_ path: String, remote: RemoteSettings) -> String {
        "\(remote.destination):\(shellQuote(normalizedRemotePath(path)))"
    }

    public static func normalizedRemotePath(_ path: String) -> String {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p == "~" || p.isEmpty {
            p = "."
        } else if p.hasPrefix("~/") {
            p = String(p.dropFirst(2))
            if p.isEmpty { p = "." }
        }
        if !p.hasSuffix("/") { p += "/" }
        return p
    }

    /// POSIX single-quote escaping: `it's` → `'it'\''s'`.
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Arguments for `/usr/bin/ssh` to check the connection.
    public static func testConnectionArguments(remote: RemoteSettings) -> [String] {
        sshOptions + [remote.destination, "true"]
    }

    /// Human-readable command line, for logs.
    public static func displayString(executable: String, arguments: [String]) -> String {
        ([executable] + arguments).map { arg in
            arg.rangeOfCharacter(from: CharacterSet(charactersIn: " '\"$\\*")) == nil ? arg : shellQuote(arg)
        }.joined(separator: " ")
    }
}
