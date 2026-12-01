import XCTest
@testable import MacSyncCore

/// Runs the real /usr/bin/rsync with the exact arguments the app builds, but swaps ssh for a
/// tiny fake that executes the "remote" command locally, inside a temp "remote home" folder,
/// through /bin/sh — the same way sshd hands the command to the login shell. This checks
/// remote-path quoting (spaces, `~`), push/pull direction, --delete, excludes and dry-run parsing
/// without needing Remote Login turned on.
final class EndToEndTests: XCTestCase {
    var root: URL!
    var local: URL!
    var remoteHome: URL!
    var fakeSSH: URL!
    let remote = RemoteSettings(host: "fake-host", user: "")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-e2e-\(UUID().uuidString)")
        local = root.appendingPathComponent("local proj")
        remoteHome = root.appendingPathComponent("remote home")
        fakeSSH = root.appendingPathComponent("fake-ssh")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteHome.appendingPathComponent("Projects"), withIntermediateDirectories: true)

        let script = """
        #!/bin/sh
        # Fake ssh: skip "-o value" pairs, drop the host, run the rest in the fake remote home.
        while [ "$1" = "-o" ]; do shift 2; done
        shift
        cd "$FAKE_REMOTE_HOME" || exit 1
        exec /bin/sh -c "$*"
        """
        try script.write(to: fakeSSH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
        setenv("FAKE_REMOTE_HOME", remoteHome.path, 1)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func rsync(_ pair: SyncPair, _ dir: SyncDirection, dryRun: Bool, delete: Bool = true) async throws -> ProcessResult {
        let args = RsyncCommand.arguments(pair: pair, remote: remote, direction: dir, dryRun: dryRun, delete: delete,
                                          sshCommand: fakeSSH.path)
        let r = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
        XCTAssertTrue(r.succeeded, "rsync failed: \(r.stderr)")
        return r
    }

    func testPushPreviewThenSyncThenPull() async throws {
        // Local working copy with uncommitted stuff, a .git dir, and build junk.
        try write("main", local.appendingPathComponent("src/main.cpp"))
        try write("SECRET=1", local.appendingPathComponent(".env"))
        try write("ref: refs/heads/main", local.appendingPathComponent(".git/HEAD"))
        try write("junk", local.appendingPathComponent("Builds/MacOSX/out.o"))
        try write("junk", local.appendingPathComponent(".DS_Store"))
        try write("junk", local.appendingPathComponent("cmake-build-debug/x"))

        // Remote copy with a stale file that --delete should remove.
        let remoteProj = remoteHome.appendingPathComponent("Projects/My Plugin")
        try write("old", remoteProj.appendingPathComponent("stale.txt"))
        try write("keep me", remoteProj.appendingPathComponent("Builds/remote-only.o")) // excluded → untouched

        let pair = SyncPair(name: "My Plugin", localPath: local.path, remotePath: "~/Projects/My Plugin")

        // 1. Dry run: nothing must change on disk.
        let preview = RsyncParser.parse(try await rsync(pair, .push, dryRun: true).stdout, withSizes: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: remoteProj.appendingPathComponent("src/main.cpp").path))
        let paths = Set(preview.changes.map(\.path))
        XCTAssertTrue(paths.contains("src/main.cpp"))
        XCTAssertTrue(paths.contains(".env"))
        XCTAssertTrue(paths.contains(".git/HEAD"))
        XCTAssertFalse(paths.contains { $0.hasPrefix("Builds") || $0.contains(".DS_Store") || $0.hasPrefix("cmake-build") })
        XCTAssertEqual(preview.changes(.deleted).map(\.path), ["stale.txt"])

        // 2. Real push.
        _ = try await rsync(pair, .push, dryRun: false)
        XCTAssertEqual(try String(contentsOf: remoteProj.appendingPathComponent("src/main.cpp")), "main")
        XCTAssertTrue(FileManager.default.fileExists(atPath: remoteProj.appendingPathComponent(".env").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: remoteProj.appendingPathComponent("stale.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: remoteProj.appendingPathComponent("Builds/remote-only.o").path))

        // 3. Now in sync: a second dry run shows no content changes.
        let again = RsyncParser.parse(try await rsync(pair, .push, dryRun: true).stdout, withSizes: true)
        XCTAssertEqual(again.count(.created) + again.count(.updated) + again.count(.deleted), 0, "\(again.changes)")

        // 4. Edit on the "other Mac", then pull it back, with delete turned off.
        try write("main v2 from mini", remoteProj.appendingPathComponent("src/main.cpp"))
        try write("local only", local.appendingPathComponent("notes.txt"))
        let pullPreview = RsyncParser.parse(try await rsync(pair, .pull, dryRun: true).stdout, withSizes: true)
        XCTAssertTrue(pullPreview.changes.contains { $0.path == "src/main.cpp" && $0.kind == .updated })
        XCTAssertEqual(pullPreview.changes(.deleted).map(\.path), ["notes.txt"])
        _ = try await rsync(pair, .pull, dryRun: false, delete: false)
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("src/main.cpp")), "main v2 from mini")
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appendingPathComponent("notes.txt").path))
    }

    func testPushToMissingRemoteFolderCreatesIt() async throws {
        try write("hi", local.appendingPathComponent("a.txt"))
        let pair = SyncPair(name: "x", localPath: local.path, remotePath: "~/Projects/Brand New's Folder")
        let preview = RsyncParser.parse(try await rsync(pair, .push, dryRun: true).stdout, withSizes: true)
        XCTAssertEqual(preview.changes(.created).map(\.path), ["a.txt"], "\(preview.changes)")
        _ = try await rsync(pair, .push, dryRun: false)
        let dest = remoteHome.appendingPathComponent("Projects/Brand New's Folder/a.txt")
        XCTAssertEqual(try String(contentsOf: dest), "hi")
    }

    func testPullIntoMissingLocalFolder() async throws {
        let remoteProj = remoteHome.appendingPathComponent("Projects/Remote Only")
        try write("r", remoteProj.appendingPathComponent("r.txt"))
        let target = root.appendingPathComponent("new local")
        let pair = SyncPair(name: "x", localPath: target.path, remotePath: "~/Projects/Remote Only")
        let preview = RsyncParser.parse(try await rsync(pair, .pull, dryRun: true).stdout, withSizes: true)
        XCTAssertTrue(preview.changes.contains { $0.path == "r.txt" })
        _ = try await rsync(pair, .pull, dryRun: false)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("r.txt")), "r")
    }
}
