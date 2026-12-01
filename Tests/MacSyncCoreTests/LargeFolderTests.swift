import XCTest
@testable import MacSyncCore

final class LargeFolderTests: XCTestCase {
    var root: URL!
    var local: URL!
    var remoteHome: URL!
    var fakeSSH: URL!
    let remote = RemoteSettings(host: "fake-host", user: "")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-large-\(UUID().uuidString)")
        local = root.appendingPathComponent("Sound Library")
        remoteHome = root.appendingPathComponent("remote home")
        fakeSSH = root.appendingPathComponent("fake-ssh")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteHome.appendingPathComponent("Sound Library"), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        while [ "$1" = "-o" ] || [ "$1" = "-i" ]; do shift 2; done
        shift
        cd '\(remoteHome.path)' || exit 1
        exec /bin/sh -c "$*"
        """
        try script.write(to: fakeSSH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func file(_ url: URL, bytes: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    private func preview(_ pair: SyncPair, _ dir: SyncDirection) async throws -> RsyncPreview {
        let args = RsyncCommand.arguments(pair: pair, remote: remote, direction: dir, dryRun: true, delete: true,
                                          sshCommand: fakeSSH.path)
        let r = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
        XCTAssertTrue(r.succeeded, r.stderr)
        let p = RsyncParser.parse(r.stdout, withSizes: true)
        return await DeletionSizes.fill(p, pair: pair, remote: remote, direction: dir, sshCommand: fakeSSH.path)
    }

    func testPreviewReportsBytesToCopyAndDelete() async throws {
        let remoteLib = remoteHome.appendingPathComponent("Sound Library")
        try file(local.appendingPathComponent("Kicks/kick 01.wav"), bytes: 300_000)
        try file(local.appendingPathComponent("Snares/snare.wav"), bytes: 50_000)
        try file(local.appendingPathComponent("same.wav"), bytes: 1_000)
        try FileManager.default.copyItem(at: local.appendingPathComponent("same.wav"), to: remoteLib.appendingPathComponent("same.wav"))
        // Keep mtimes equal so rsync's size+date check skips it.
        let attrs = try FileManager.default.attributesOfItem(atPath: local.appendingPathComponent("same.wav").path)
        try FileManager.default.setAttributes([.modificationDate: attrs[.modificationDate]!], ofItemAtPath: remoteLib.appendingPathComponent("same.wav").path)
        try file(remoteLib.appendingPathComponent("Old/old pad.wav"), bytes: 70_000)
        try file(remoteLib.appendingPathComponent("gone.txt"), bytes: 5)

        let pair = SyncPair(name: "lib", localPath: local.path, remotePath: "~/Sound Library")
        let push = try await preview(pair, .push)
        XCTAssertEqual(push.bytesToCopy, 350_000, "\(push.changes)")
        XCTAssertEqual(push.bytesToDelete, 70_005, "\(push.changes)")
        XCTAssertFalse(push.changes.contains { $0.path == "same.wav" }, "unchanged files are skipped")
        XCTAssertNotNil(push.sourceFileCount)

        // Pull the other way: deletions are local files, sized from disk.
        let pull = try await preview(pair, .pull)
        XCTAssertEqual(pull.bytesToCopy, 70_005)
        XCTAssertEqual(pull.bytesToDelete, 350_000)
    }

    func testLargeDeletionRule() {
        func p(deleted: Int, source: Int, created: Int = 0) -> RsyncPreview {
            var changes = (0..<deleted).map { RsyncChange(kind: .deleted, path: "d\($0)", isDirectory: false, code: "*deleting") }
            changes += (0..<created).map { RsyncChange(kind: .created, path: "c\($0)", isDirectory: false, code: ">f+++++++", size: 1) }
            return RsyncPreview(changes: changes, sourceFileCount: source)
        }
        XCTAssertTrue(p(deleted: 101, source: 100_000).isLargeDeletion, "> 100 files")
        XCTAssertFalse(p(deleted: 100, source: 100_000).isLargeDeletion)
        XCTAssertTrue(p(deleted: 10, source: 50).isLargeDeletion, "10 of ~60 is > 10%")
        XCTAssertFalse(p(deleted: 5, source: 100).isLargeDeletion, "5 of 105 is < 10%")
        XCTAssertFalse(p(deleted: 4, source: 3).isLargeDeletion, "fewer than 5 never nags")
        XCTAssertTrue(p(deleted: 30, source: 1).isLargeDeletion, "near-empty source wiping the target")
    }

    func testStatsFileCountParsing() {
        XCTAssertEqual(RsyncParser.parse("Number of files: 3\n").sourceFileCount, 3)
        XCTAssertEqual(RsyncParser.parse("Number of files: 12,345 (reg: 12,000, dir: 345)\n").sourceFileCount, 12345)
        XCTAssertNil(RsyncParser.parse(">f+++++++ 5 a\n", withSizes: true).sourceFileCount)
    }

    func testSizedLineParsing() {
        let c = RsyncParser.parseLine(">f.st.... 1048576 Kicks/01 Kick 808.wav", withSizes: true)
        XCTAssertEqual(c?.size, 1_048_576)
        XCTAssertEqual(c?.path, "Kicks/01 Kick 808.wav")
        XCTAssertEqual(c?.kind, .updated)
    }

    func testMissingVolumeDetection() throws {
        XCTAssertNil(VolumeCheck.missingVolume(for: "/Users/someone/Projects/x"))
        XCTAssertEqual(VolumeCheck.missingVolume(for: "/Volumes/NoSuchDrive-\(UUID().uuidString.prefix(6))/Library").map { $0.hasPrefix("NoSuchDrive") }, true)

        // A plain folder pretending to be a drive (same device as its parent) counts as not connected.
        let fakeVolumes = root.appendingPathComponent("Volumes")
        try FileManager.default.createDirectory(at: fakeVolumes.appendingPathComponent("Samples/Library"), withIntermediateDirectories: true)
        XCTAssertEqual(VolumeCheck.missingVolume(for: fakeVolumes.path + "/Samples/Library", volumesRoot: fakeVolumes.path), "Samples")

        // A real mounted volume counts as connected (macOS normally has /Volumes/Recovery mounted).
        let mounted = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes"))?
            .first { VolumeCheck.isMountPoint("/Volumes/" + $0, parent: "/Volumes") }
        guard let mounted else { throw XCTSkip("no mounted volume under /Volumes to test with") }
        XCTAssertNil(VolumeCheck.missingVolume(for: "/Volumes/\(mounted)/some folder"))
    }
}
