import Foundation

/// Builds rsync / ssh invocations. Kept free of UI so it can be unit-tested.
public enum RsyncCommand {
    public static let rsyncPath = "/usr/bin/rsync"
    // Always Apple's own tools: Homebrew's OpenSSH lacks the macOS keychain options.
    public static let sshPath = "/usr/bin/ssh"
    public static let sshAddPath = "/usr/bin/ssh-add"
    public static let sshKeygenPath = "/usr/bin/ssh-keygen"

    /// MacSync's own SSH key, separate from any other key on this Mac.
    /// Created by `scripts/setup-ssh.sh client`.
    public static var keyPath: String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".ssh/macsync_ed25519")
    }

    /// - Use only MacSync's key (never other keys or the agent's other identities).
    /// - Never prompt for, or fall back to, a password (BatchMode).
    /// - Read the key's passphrase from the macOS keychain if it has one (UseKeychain), and load
    ///   it into the agent for next time (AddKeysToAgent). BatchMode still never prompts.
    /// - Trust a host the first time, then refuse if its identity ever changes.
    /// - Fail fast when the other Mac is unreachable.
    public static func sshOptions(keyPath: String = keyPath) -> [String] {
        [
            "-i", keyPath,
            "-o", "IdentitiesOnly=yes",
            "-o", "BatchMode=yes",
            "-o", "PasswordAuthentication=no",
            "-o", "KbdInteractiveAuthentication=no",
            "-o", "UseKeychain=yes",
            "-o", "AddKeysToAgent=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=5",
        ]
    }

    public static var keyExists: Bool { FileManager.default.fileExists(atPath: keyPath) }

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
    /// `-a`, `--delete`, `--dry-run`, `--out-format`, `--stats`, `--exclude`, `-e`.
    public static func arguments(
        pair: SyncPair,
        remote: RemoteSettings,
        direction: SyncDirection,
        dryRun: Bool,
        delete: Bool,
        git: GitMode? = nil,
        skip: [String] = [],
        sshCommand: String = defaultSSHCommand
    ) -> [String] {
        // --out-format and --stats only affect what rsync prints on THIS Mac; neither is sent to
        // the other Mac (so the rsync-only guard there is unaffected).
        var args = ["-a", "--out-format=\(outFormat)"]
        if delete { args.append("--delete") }
        if dryRun { args += ["--dry-run", "--stats"] }
        // Files the user chose to skip: first, so no include rule can bring them back. An
        // excluded file is neither copied nor deleted.
        for path in skip { args.append("--exclude=\(exactExclude(path))") }
        if let git {
            // Git mode: compare by content (separate clones have different file dates), skip
            // every .git (repo + submodules) and everything .gitignore'd. Rules are matched in
            // order, so the include list (files git tracks that a pattern would hide) comes first.
            // Filter rules travel inside rsync's protocol, not on the other Mac's command line;
            // only -c reaches it.
            args.append("--checksum")
            if let file = git.includeFile { args.append("--include-from=\(file)") }
            args.append("--exclude=.git")
            if let file = git.excludeFile { args.append("--exclude-from=\(file)") }
        }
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

    /// The `-e` value for rsync. openrsync splits it on spaces, so the key path must not
    /// contain spaces (it lives in ~/.ssh, and macOS home folders have none).
    /// Itemize code, size in bytes, path.
    public static let outFormat = "%i %l %n"

    public static var defaultSSHCommand: String {
        ([sshPath] + sshOptions()).joined(separator: " ")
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

    /// Arguments for `/usr/bin/ssh` to check the connection. On a locked-down Mac this
    /// command must be REFUSED by the rsync-only guard; if it succeeds, the key has full shell access.
    public static func testConnectionArguments(remote: RemoteSettings) -> [String] {
        sshOptions() + [remote.destination, "id"]
    }

    /// Copies just HEAD, packed-refs and refs/heads from the other Mac's repo into `dest`
    /// (read-only on the other Mac; goes through the rsync-only guard like any pull).
    public static func gitHeadFetchArguments(remotePath: String, remote: RemoteSettings, into dest: String,
                                             sshCommand: String = defaultSSHCommand) -> [String] {
        var p = normalizedRemotePath(remotePath)
        if p == "./" { p = "" }
        return ["-a",
                "--include=/HEAD", "--include=/packed-refs", "--include=/refs/", "--include=/refs/heads/",
                "--include=/refs/heads/**", "--exclude=*",
                "-e", sshCommand,
                "\(remote.destination):\(shellQuote(p + ".git/"))",
                dest.hasSuffix("/") ? dest : dest + "/"]
    }

    /// Asks the other Mac's guard whether `remotePath` is an allowed folder (runs nothing else).
    public static func checkFolderArguments(remotePath: String, remote: RemoteSettings) -> [String] {
        sshOptions() + [remote.destination, "macsync-check " + shellQuote(normalizedRemotePath(remotePath))]
    }

    /// Human-readable command line, for logs.
    public static func displayString(executable: String, arguments: [String]) -> String {
        ([executable] + arguments).map { arg in
            arg.rangeOfCharacter(from: CharacterSet(charactersIn: " '\"$\\*")) == nil ? arg : shellQuote(arg)
        }.joined(separator: " ")
    }
}
