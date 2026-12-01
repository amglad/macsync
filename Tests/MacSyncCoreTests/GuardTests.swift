import XCTest
@testable import MacSyncCore

/// Tests scripts/rsync-only.sh, the guard that the receiving Mac runs for MacSync's key.
///
/// A fake `ssh` stands in for sshd's `command="..."` forced command: it puts the requested
/// command line into SSH_ORIGINAL_COMMAND and runs the guard inside a temp "remote home".
/// The guard then starts the real /usr/bin/rsync in server mode, so allowed syncs are real
/// end-to-end runs of macOS's openrsync.
final class GuardTests: XCTestCase {
    var root: URL!
    var local: URL!
    var remoteHome: URL!
    var allowedRemote: URL!
    var fakeSSH: URL!
    var canary: URL!
    let remote = RemoteSettings(host: "other-mac", user: "")

    static let guardScript: String = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/rsync-only.sh").path
    }()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-guard-\(UUID().uuidString)")
        local = root.appendingPathComponent("local capture")
        remoteHome = root.appendingPathComponent("remote home")
        allowedRemote = remoteHome.appendingPathComponent("Projects/capture")
        canary = root.appendingPathComponent("PWNED")
        for d in [local!, allowedRemote!, remoteHome.appendingPathComponent("Projects/secret"),
                  remoteHome.appendingPathComponent(".ssh"), root.appendingPathComponent("outside")] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try "top secret".write(to: remoteHome.appendingPathComponent("Projects/secret/s.txt"), atomically: true, encoding: .utf8)
        try "keys".write(to: remoteHome.appendingPathComponent(".ssh/authorized_keys"), atomically: true, encoding: .utf8)
        try "outside".write(to: root.appendingPathComponent("outside/o.txt"), atomically: true, encoding: .utf8)
        // A symlink inside the allowed folder that points outside it.
        try FileManager.default.createSymbolicLink(at: allowedRemote.appendingPathComponent("escape"),
                                                   withDestinationURL: root.appendingPathComponent("outside"))

        // The remote Mac allows exactly one folder (plus some broad junk entries that must be ignored).
        let list = AllowList(homeDirectory: remoteHome.path)
        try list.save([allowedRemote.path, "/", remoteHome.path, "/Users"])

        fakeSSH = root.appendingPathComponent("fake-ssh")
        let script = """
        #!/bin/sh
        # Fake ssh + sshd forced command: skip options, drop the host, run the guard.
        while [ "$1" = "-o" ] || [ "$1" = "-i" ]; do shift 2; done
        shift
        export SSH_ORIGINAL_COMMAND="$*"
        export HOME='\(remoteHome.path)'
        cd "$HOME" || exit 1
        exec /bin/zsh -f '\(Self.guardScript)'
        """
        try script.write(to: fakeSSH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    /// Runs the guard directly with a raw SSH_ORIGINAL_COMMAND (what an attacker holding the key could send).
    private func guardRun(_ command: String) async throws -> ProcessResult {
        try await ProcessRunner().run(executable: "/usr/bin/env", arguments: [
            "-i", "HOME=\(remoteHome.path)", "PATH=/usr/bin:/bin", "SSH_ORIGINAL_COMMAND=\(command)",
            "/bin/zsh", "-f", Self.guardScript,
        ])
    }

    private func assertRefused(_ command: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let r = try await guardRun(command)
        XCTAssertNotEqual(r.exitCode, 0, "should be refused: \(command)", file: file, line: line)
        XCTAssertTrue(r.stderr.contains("macsync-guard: refused"), "no refusal message for \(command): \(r.stderr)", file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: canary.path), "command ran: \(command)", file: file, line: line)
    }

    private func rsync(_ pair: SyncPair, _ dir: SyncDirection, dryRun: Bool) async throws -> ProcessResult {
        let args = RsyncCommand.arguments(pair: pair, remote: remote, direction: dir, dryRun: dryRun, delete: true,
                                          sshCommand: fakeSSH.path)
        return try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
    }

    private func ssh(_ args: [String]) async throws -> ProcessResult {
        try await ProcessRunner().run(executable: fakeSSH.path, arguments: args)
    }

    // MARK: Allowed

    func testAllowedPushAndPullThroughGuard() async throws {
        try "uncommitted".write(to: local.appendingPathComponent("main.cpp"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: local.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "ref".write(to: local.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        let pair = SyncPair(name: "capture", localPath: local.path, remotePath: "~/Projects/capture")

        let preview = try await rsync(pair, .push, dryRun: true)
        XCTAssertTrue(preview.succeeded, preview.stderr)
        let paths = Set(RsyncParser.parse(preview.stdout, withSizes: true).changes.map(\.path))
        XCTAssertTrue(paths.contains("main.cpp"))
        XCTAssertTrue(paths.contains("escape"), "the remote symlink shows up as a deletion, not followed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: allowedRemote.appendingPathComponent("main.cpp").path))

        let push = try await rsync(pair, .push, dryRun: false)
        XCTAssertTrue(push.succeeded, push.stderr)
        XCTAssertEqual(try String(contentsOf: allowedRemote.appendingPathComponent("main.cpp")), "uncommitted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: allowedRemote.appendingPathComponent(".git/HEAD").path))
        // --delete removed the symlink itself; what it pointed to is untouched.
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("outside/o.txt")), "outside")

        try "edited on the mini".write(to: allowedRemote.appendingPathComponent("main.cpp"), atomically: true, encoding: .utf8)
        let pull = try await rsync(pair, .pull, dryRun: false)
        XCTAssertTrue(pull.succeeded, pull.stderr)
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("main.cpp")), "edited on the mini")

        let log = try String(contentsOf: remoteHome.appendingPathComponent(".macsync/guard.log"))
        XCTAssertTrue(log.contains("ALLOWED receive"))
        XCTAssertTrue(log.contains("ALLOWED send"))
    }

    func testSubfolderOfAllowedFolderIsAllowed() async throws {
        try "x".write(to: local.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        let pair = SyncPair(name: "sub", localPath: local.path, remotePath: "~/Projects/capture/new sub folder")
        let r = try await rsync(pair, .push, dryRun: false)
        XCTAssertTrue(r.succeeded, r.stderr)
        XCTAssertTrue(FileManager.default.fileExists(atPath: allowedRemote.appendingPathComponent("new sub folder/x.txt").path))
    }

    // MARK: Refused syncs

    func testPushToFolderOutsideAllowListIsRefused() async throws {
        try "evil".write(to: local.appendingPathComponent("s.txt"), atomically: true, encoding: .utf8)
        for remotePath in ["~/Projects/secret", "~/Projects", "~", "~/.ssh", "~/Projects/capture/escape"] {
            let pair = SyncPair(name: "x", localPath: local.path, remotePath: remotePath)
            let r = try await rsync(pair, .push, dryRun: false)
            XCTAssertFalse(r.succeeded, "push to \(remotePath) should fail")
            XCTAssertTrue(r.stderr.contains("macsync-guard: refused"), "\(remotePath): \(r.stderr)")
        }
        XCTAssertEqual(try String(contentsOf: remoteHome.appendingPathComponent("Projects/secret/s.txt")), "top secret")
        XCTAssertEqual(try String(contentsOf: remoteHome.appendingPathComponent(".ssh/authorized_keys")), "keys")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("outside/o.txt")), "outside")
    }

    func testPullFromFolderOutsideAllowListIsRefused() async throws {
        let pair = SyncPair(name: "x", localPath: local.path, remotePath: "~/Projects/secret")
        let r = try await rsync(pair, .pull, dryRun: false)
        XCTAssertFalse(r.succeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("s.txt").path))
    }

    func testDotDotAndSymlinkEscapesAreRefused() async throws {
        try await assertRefused("rsync --server -g -l -o -p -D -r -t --dirs . 'Projects/capture/../secret/'")
        try await assertRefused("rsync --server --sender -g -l -o -p -D -r -t --dirs . 'Projects/capture/../../.ssh/'")
        try await assertRefused("rsync --server . '\(allowedRemote.path)/../secret/'")
        try await assertRefused("rsync --server --sender -r . 'Projects/capture/escape/'")
        try await assertRefused("rsync --server -r . 'Projects/capture/escape/new/'")
        try await assertRefused("rsync --server -r . /")
        try await assertRefused("rsync --server -r . '~'")
    }

    // MARK: Refused commands

    func testArbitraryCommandsAreRefused() async throws {
        let canaryPath = canary.path
        for c in ["", "ls", "id", "bash", "sh", "zsh -i", "/bin/sh -c 'touch \(canaryPath)'",
                  "touch \(canaryPath)", "scp -t /tmp", "cat .ssh/authorized_keys", "rsync",
                  "rsync --version", "rsync --daemon", "/opt/homebrew/bin/rsync --server . 'Projects/capture/'",
                  "macsync-check", "macsync-check a b"] {
            try await assertRefused(c)
        }
    }

    func testShellMetacharacterInjectionIsRefused() async throws {
        let c = canary.path
        for cmd in [
            "rsync --server . 'Projects/capture/'; touch \(c)",
            "rsync --server . 'Projects/capture/' && touch \(c)",
            "rsync --server . 'Projects/capture/' | touch \(c)",
            "rsync --server . 'Projects/capture/' > \(c)",
            "rsync --server . \"Projects/capture/$(touch \(c))\"",
            "rsync --server . `touch \(c)`",
            "rsync --server . 'Projects/capture/'\ntouch \(c)",
            "rsync --server . Projects/capture/\\;touch",
            "rsync --server . ${HOME}",
            "macsync-check 'Projects/capture'; touch \(c)",
        ] {
            try await assertRefused(cmd)
        }
    }

    func testDangerousRsyncOptionsAreRefused() async throws {
        for opt in ["-L", "-K", "-k", "-R", "--copy-links", "--keep-dirlinks", "--rsync-path=/bin/sh",
                    "-e", "--files-from=/etc/passwd", "--remove-source-files", "--temp-dir=/tmp",
                    "--link-dest=/", "--log-file=/tmp/x", "--log-format=%f", "-logDtprLe.iLsf"] {
            try await assertRefused("rsync --server \(opt) -r . 'Projects/capture/'")
        }
        try await assertRefused("rsync --server -r . 'Projects/capture/' 'Projects/secret/'")
    }

    func testMissingDriveIsRefused() async throws {
        for cmd in ["macsync-check '/Volumes/NoSuchDriveXYZ/Library'",
                    "rsync --server -r . '/Volumes/NoSuchDriveXYZ/Library/'",
                    "rsync --server --sender -r . '/Volumes/NoSuchDriveXYZ/Library/'"] {
            let r = try await guardRun(cmd)
            XCTAssertNotEqual(r.exitCode, 0)
            XCTAssertTrue(r.stderr.contains("NoSuchDriveXYZ” drive isn't connected"), r.stderr)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/Volumes/NoSuchDriveXYZ"))
    }

    func testSambaStyleCombinedFlagsAreAccepted() async throws {
        // Only checks the guard's parsing via macsync-check-equivalent path: a combined-flag
        // command is not refused by the option filter (rsync itself then runs with no peer).
        let r = try await guardRun("rsync --server -logDtpre.iLsfxC --delete . 'Projects/capture/'")
        XCTAssertFalse(r.stderr.contains("macsync-guard: refused"), r.stderr)
    }

    // MARK: App-side checks

    func testLockdownAndFolderCheckClassification() async throws {
        let id = try await ssh(RsyncCommand.testConnectionArguments(remote: remote))
        XCTAssertEqual(LockdownStatus.classify(id), .lockedDown)

        let ok = try await ssh(RsyncCommand.checkFolderArguments(remotePath: "~/Projects/capture", remote: remote))
        XCTAssertEqual(FolderCheck.classify(ok), .allowed)

        let no = try await ssh(RsyncCommand.checkFolderArguments(remotePath: "~/Projects/secret", remote: remote))
        guard case .notAllowed(let reason) = FolderCheck.classify(no) else { return XCTFail("\(no)") }
        XCTAssertTrue(reason.contains("not an allowed folder"))
    }

    func testUnrestrictedKeyIsReportedAsFullShell() {
        let r = ProcessResult(exitCode: 0, stdout: "uid=501(mitchglad)", stderr: "", wasCancelled: false)
        XCTAssertEqual(LockdownStatus.classify(r), .fullShell("uid=501(mitchglad)"))
        let denied = ProcessResult(exitCode: 255, stdout: "", stderr: "mitchglad@mini: Permission denied (publickey).", wasCancelled: false)
        guard case .keyNotAccepted = LockdownStatus.classify(denied) else { return XCTFail() }
    }
}

final class AllowListTests: XCTestCase {
    func testAddRemoveAndBroadPaths() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-allow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let proj = home.appendingPathComponent("Projects/capture")
        try FileManager.default.createDirectory(at: proj.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        let list = AllowList(homeDirectory: home.path)

        XCTAssertTrue(list.load().isEmpty, "empty by default")
        XCTAssertFalse(list.allows(proj.path))

        for broad in ["/", "/Users", "/Volumes", home.path, home.appendingPathComponent(".ssh").path, home.deletingLastPathComponent().path] {
            XCTAssertThrowsError(try list.add(broad), broad)
        }
        XCTAssertThrowsError(try list.add(home.appendingPathComponent("missing").path))

        try list.add(proj.path)
        try list.add(proj.path) // idempotent
        XCTAssertEqual(list.load().count, 1)
        XCTAssertTrue(list.allows(proj.path))
        XCTAssertTrue(list.allows(proj.appendingPathComponent("sub").path))
        XCTAssertFalse(list.allows(home.appendingPathComponent("Projects").path))

        try list.remove(proj.path)
        XCTAssertFalse(list.allows(proj.path))
        XCTAssertTrue(list.load().isEmpty)
    }
}
