import XCTest
@testable import MacSyncCore

final class DiffTests: XCTestCase {
    func testUnifiedDiffParsing() {
        let text = """
        diff --git a/x b/x
        --- a/x
        +++ b/x
        @@ -1,4 +1,5 @@ func main
         keep 1
        -old 2
        +new 2
        +added 3
         keep 4
        @@ -10,2 +11,2 @@
         ctx
        -gone
        \\ No newline at end of file
        """
        let d = UnifiedDiff.parse(text)
        XCTAssertEqual(d.added, 2)
        XCTAssertEqual(d.removed, 2)
        XCTAssertEqual(d.lines.first?.kind, .hunk)
        let old2 = d.lines.first { $0.text == "old 2" }
        XCTAssertEqual(old2?.oldNumber, 2); XCTAssertNil(old2?.newNumber)
        let add3 = d.lines.first { $0.text == "added 3" }
        XCTAssertEqual(add3?.newNumber, 3)
        let keep4 = d.lines.first { $0.text == "keep 4" }
        XCTAssertEqual(keep4?.oldNumber, 3); XCTAssertEqual(keep4?.newNumber, 4)
        XCTAssertEqual(d.lines.first { $0.text == "gone" }?.oldNumber, 11)
        XCTAssertEqual(d.lines.last?.kind, .note)
        XCTAssertTrue(UnifiedDiff.parse(String(repeating: "@@ -1 +1 @@\n+x\n", count: 4000), maxLines: 100).truncated)
    }

    /// Regression: CRLF (Windows line ending) files showed "+0 −0". Swift treats "\r\n" as one
    /// Character, so splitting on "\n" glued the whole hunk into one context line.
    func testCRLFDiffIsParsed() {
        let text = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@\n keep\r\n-old\r\n+new\r\n end\r\n"
        let d = UnifiedDiff.parse(text)
        XCTAssertEqual(d.added, 1)
        XCTAssertEqual(d.removed, 1)
        XCTAssertEqual(d.lines.first { $0.kind == .removed }?.text, "old", "no stray \\r")
        XCTAssertEqual(d.lines.filter { $0.kind == .context }.map(\.text), ["keep", "end"])
    }

    func testDiffEngineOnCRLFFilesAndIdenticalFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-crlf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.cpp"), b = dir.appendingPathComponent("b.cpp"), c = dir.appendingPathComponent("c.cpp")
        var lines = (1...40).map { "    line \($0);" }
        try (lines.joined(separator: "\r\n") + "\r\n").write(to: a, atomically: true, encoding: .utf8)
        try (lines.joined(separator: "\r\n") + "\r\n").write(to: c, atomically: true, encoding: .utf8)
        for i in [3, 4, 5, 20, 21, 22, 23, 38] { lines[i] = "    changed \(i);" }
        try (lines.joined(separator: "\r\n") + "\r\n").write(to: b, atomically: true, encoding: .utf8)
        guard case .diff(let d) = await DiffEngine.diff(path: "a.cpp", before: a.path, after: b.path) else { return XCTFail() }
        XCTAssertEqual(d.added, 8)
        XCTAssertEqual(d.removed, 8)
        guard case .identical = await DiffEngine.diff(path: "a.cpp", before: a.path, after: c.path) else { return XCTFail("identical") }
    }

    func testTextClassification() {
        for p in ["Source/PluginProcessor.cpp", "a.h", "CMakeLists.txt", "Makefile", ".gitignore", "x.jucer",
                  "Package.swift", "proj.pbxproj", "README", "settings.json", "a/b/.clang-format"] {
            XCTAssertTrue(DiffSupport.isTextName(p), p)
        }
        for p in ["kick.wav", "pad.aif", "logo.png", "Plugin.vst3", "lib.a", "app.zip", "font.ttf", "noext"] {
            XCTAssertFalse(DiffSupport.isTextName(p), p)
        }
        XCTAssertTrue(DiffSupport.looksLikeText(Data("hello\nworld".utf8)))
        XCTAssertFalse(DiffSupport.looksLikeText(Data([0x52, 0x49, 0x46, 0x46, 0x00, 0x01])))
    }

    func testExactExcludeEscaping() {
        XCTAssertEqual(RsyncCommand.exactExclude("src/a.cpp"), "/src/a.cpp")
        XCTAssertEqual(RsyncCommand.exactExclude("a[1]*?.txt"), "/a\\[1]\\*\\?.txt")
        XCTAssertEqual(RsyncCommand.exactExclude("back\\slash.txt"), "/back\\slash.txt", "no wildcards → literal")
    }

    func testDiffEngineOnFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-diff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("a.cpp"), b = dir.appendingPathComponent("b.cpp")
        try "int x = 1;\nint y = 2;\n".write(to: a, atomically: true, encoding: .utf8)
        try "int x = 1;\nint y = 3;\n".write(to: b, atomically: true, encoding: .utf8)
        guard case .diff(let d) = await DiffEngine.diff(path: "a.cpp", before: a.path, after: b.path) else { return XCTFail() }
        XCTAssertEqual(d.added, 1); XCTAssertEqual(d.removed, 1)
        guard case .diff(let created) = await DiffEngine.diff(path: "a.cpp", before: nil, after: b.path) else { return XCTFail() }
        XCTAssertEqual(created.added, 2); XCTAssertEqual(created.removed, 0)
        guard case .diff(let deleted) = await DiffEngine.diff(path: "a.cpp", before: a.path, after: nil) else { return XCTFail() }
        XCTAssertEqual(deleted.removed, 2)
        // a ".cpp" that's actually binary, and an audio file, are not diffed
        let bin = dir.appendingPathComponent("weird.cpp")
        try Data([0x00, 0x01, 0x02]).write(to: bin)
        guard case .notText = await DiffEngine.diff(path: "weird.cpp", before: nil, after: bin.path) else { return XCTFail() }
        guard case .notText = await DiffEngine.diff(path: "kick.wav", before: nil, after: bin.path) else { return XCTFail() }
    }
}

/// Skipping files and fetching one file for a diff, through the real guard.
final class SkipAndFetchTests: XCTestCase {
    var root: URL!, local: URL!, remoteHome: URL!, remoteRepo: URL!, fakeSSH: URL!
    let remote = RemoteSettings(host: "other-mac", user: "")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-skip-\(UUID().uuidString)")
        local = root.appendingPathComponent("proj")
        remoteHome = root.appendingPathComponent("remote home")
        remoteRepo = remoteHome.appendingPathComponent("Projects/proj")
        fakeSSH = root.appendingPathComponent("fake-ssh")
        for d in [local!, remoteRepo!, remoteHome.appendingPathComponent(".macsync")] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try AllowList(homeDirectory: remoteHome.path).save([remoteHome.appendingPathComponent("Projects").path])
        try """
        #!/bin/sh
        while [ "$1" = "-o" ] || [ "$1" = "-i" ]; do shift 2; done
        shift
        export SSH_ORIGINAL_COMMAND="$*"
        export HOME='\(remoteHome.path)'
        cd "$HOME" || exit 1
        exec /bin/zsh -f '\(GuardTests.guardScript)' --from macsync@iron
        """.write(to: fakeSSH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func put(_ s: String, _ base: URL, _ rel: String) throws {
        let u = base.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: u, atomically: true, encoding: .utf8)
    }

    func testSkippedFilesAreNeitherCopiedNorDeleted() async throws {
        try put("keep me", local, "send.cpp")
        try put("don't send", local, "skip [me]*.cpp")
        try put("local only", local, "skipped/new.h")
        try put("remote only", remoteRepo, "stays.txt")
        try put("remote only 2", remoteRepo, "goes.txt")
        let pair = SyncPair(name: "p", localPath: local.path, remotePath: "~/Projects/proj")
        let args = RsyncCommand.arguments(pair: pair, remote: remote, direction: .push, dryRun: false, delete: true,
                                          skip: ["skip [me]*.cpp", "skipped/new.h", "stays.txt"], sshCommand: fakeSSH.path)
        let r = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
        XCTAssertTrue(r.succeeded, r.stderr)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: remoteRepo.appendingPathComponent("send.cpp").path))
        XCTAssertFalse(fm.fileExists(atPath: remoteRepo.appendingPathComponent("skip [me]*.cpp").path))
        XCTAssertFalse(fm.fileExists(atPath: remoteRepo.appendingPathComponent("skipped/new.h").path))
        XCTAssertTrue(fm.fileExists(atPath: remoteRepo.appendingPathComponent("stays.txt").path), "skipped deletion keeps the file")
        XCTAssertFalse(fm.fileExists(atPath: remoteRepo.appendingPathComponent("goes.txt").path))
    }

    func testSingleFileFetchThroughGuard() async throws {
        try put("int remote = 1;\n", remoteRepo, "Source/My File.cpp")
        let tmp = root.appendingPathComponent("fetch")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let args = RsyncCommand.singleFileFetchArguments(remotePath: "~/Projects/proj", relativeFile: "Source/My File.cpp",
                                                         remote: remote, into: tmp.path, sshCommand: fakeSSH.path)
        let r = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
        XCTAssertTrue(r.succeeded, r.stderr)
        XCTAssertEqual(try String(contentsOf: tmp.appendingPathComponent("My File.cpp"), encoding: .utf8), "int remote = 1;\n")
        // A file outside the allowed folders is refused
        let bad = RsyncCommand.singleFileFetchArguments(remotePath: "~/.ssh", relativeFile: "authorized_keys",
                                                        remote: remote, into: tmp.path, sshCommand: fakeSSH.path)
        let r2 = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: bad)
        XCTAssertFalse(r2.succeeded)
    }
}
