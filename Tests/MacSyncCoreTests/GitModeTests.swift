import XCTest
@testable import MacSyncCore

final class GitModeTests: XCTestCase {
    var root: URL!
    var local: URL!
    var remoteHome: URL!
    var remoteRepo: URL!
    var fakeSSH: URL!
    let remote = RemoteSettings(host: "other-mac", user: "")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-git-\(UUID().uuidString)")
        local = root.appendingPathComponent("FruitClip")
        remoteHome = root.appendingPathComponent("remote home")
        remoteRepo = remoteHome.appendingPathComponent("Projects/FruitClip")
        fakeSSH = root.appendingPathComponent("fake-ssh")
        try FileManager.default.createDirectory(at: remoteHome.appendingPathComponent(".macsync"), withIntermediateDirectories: true)
        try AllowList(homeDirectory: remoteHome.path).save([remoteHome.appendingPathComponent("Projects").path])
        try FileManager.default.createDirectory(at: remoteRepo, withIntermediateDirectories: true)
        // Real guard in front, like sshd's forced command.
        let script = """
        #!/bin/sh
        while [ "$1" = "-o" ] || [ "$1" = "-i" ]; do shift 2; done
        shift
        export SSH_ORIGINAL_COMMAND="$*"
        export HOME='\(remoteHome.path)'
        cd "$HOME" || exit 1
        exec /bin/zsh -f '\(GuardTests.guardScript)' --from macsync@iron
        """
        try script.write(to: fakeSSH, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSSH.path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ text: String, _ base: URL, _ rel: String, date: Date? = nil) throws {
        let url = base.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
    }

    /// Two "clones" of the same repo: same tracked content but different file dates, different
    /// .git internals, different ignored build output, a submodule — plus a few real changes.
    private func makeClones() throws {
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        for (base, date) in [(local!, Date()), (remoteRepo!, old)] {
            try write("build/\n*.log\n/_cmake_version\n!keep.log\n# comment\n", base, ".gitignore", date: date)
            try write("out/\n", base, "sub/.gitignore", date: date)
            try write("int main(){}\n", base, "src/main.cpp", date: date)       // identical content
            try write("same\n", base, "sub/code.h", date: date)
            try write("gen/\n", base, "ext/mod/.gitignore", date: date)
            try write("gitdir: ../../.git/modules/mod\n", base, "ext/mod/.git", date: date)   // submodule gitfile
            try write("lib\n", base, "ext/mod/lib.c", date: date)
            try write("ref: refs/heads/main\n", base, ".git/HEAD")
        }
        // .git noise and ignored output differ on each side (must be invisible)
        try write("log A\n", local, ".git/logs/HEAD");           try write("log B with more\n", remoteRepo, ".git/logs/HEAD")
        try write("objA", local, ".git/modules/mod/x");          try write("objBB", remoteRepo, ".git/modules/mod/x")
        try write("bin", local, "build/app.o");                  try write("other bin", remoteRepo, "build/old.o")
        try write("3.28", local, "_cmake_version");              try write("3.31", remoteRepo, "_cmake_version")
        try write("o", local, "sub/out/a");                      try write("oo", remoteRepo, "sub/deep/out/b")
        try write("g", local, "ext/mod/gen/g.c");                try write("gg", remoteRepo, "ext/mod/gen/h.c")
        try write("x", local, "debug.log");                      try write("y", remoteRepo, "trace.log")
        // The real local changes
        try write("int helper(){ return 2; }\n", local, "src/helper.cpp")     // modified
        try write("int helper(){ return 1; }\n", remoteRepo, "src/helper.cpp")
        try write("todo\n", local, "notes.txt")                                // new, untracked
        try write("stale\n", remoteRepo, "stale.txt")                          // only on the other Mac
        try write("aaaa", local, "ext/mod/lib2.c")                             // change inside submodule
        // Heads
        try write("1111111111111111111111111111111111111111\n", local, ".git/refs/heads/main")
        try write("# pack-refs\n2222222222222222222222222222222222222222 refs/heads/main\n", remoteRepo, ".git/packed-refs")
    }

    private func preview(_ dir: SyncDirection, git: Bool) async throws -> RsyncPreview {
        let pair = SyncPair(name: "FruitClip", localPath: local.path, remotePath: "~/Projects/FruitClip")
        let mode: GitMode? = git ? try await GitMode.prepare(repo: local.path) : nil
        let args = RsyncCommand.arguments(pair: pair, remote: remote, direction: dir, dryRun: true, delete: true,
                                          git: mode, sshCommand: fakeSSH.path)
        let r = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
        XCTAssertTrue(r.succeeded, r.stderr)
        return RsyncParser.parse(r.stdout, withSizes: true)
    }

    private func contentChanges(_ p: RsyncPreview) -> [String] {
        p.changes.filter { $0.kind != .metadata && !$0.isDirectory }.map { "\($0.kind.rawValue) \($0.path)" }.sorted()
    }

    func testGitModeShowsOnlyRealWorkingTreeChanges() async throws {
        try makeClones()
        let whole = try await preview(.push, git: false)
        XCTAssertGreaterThan(contentChanges(whole).count, 10, "whole-folder mode sees all the noise")

        let push = try await preview(.push, git: true)
        XCTAssertEqual(contentChanges(push), [
            "created ext/mod/lib2.c", "created notes.txt", "deleted stale.txt", "updated src/helper.cpp",
        ])
        let pull = try await preview(.pull, git: true)
        XCTAssertEqual(contentChanges(pull), [
            "created stale.txt", "deleted ext/mod/lib2.c", "deleted notes.txt", "updated src/helper.cpp",
        ])
    }

    func testGitModeRealSyncLeavesGitAndIgnoredFilesAlone() async throws {
        try makeClones()
        let pair = SyncPair(name: "FruitClip", localPath: local.path, remotePath: "~/Projects/FruitClip")
        let args = RsyncCommand.arguments(pair: pair, remote: remote, direction: .push, dryRun: false, delete: true,
                                          git: try await GitMode.prepare(repo: local.path), sshCommand: fakeSSH.path)
        let r = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
        XCTAssertTrue(r.succeeded, r.stderr)
        func read(_ rel: String) -> String? { try? String(contentsOf: remoteRepo.appendingPathComponent(rel), encoding: .utf8) }
        XCTAssertEqual(read("src/helper.cpp"), "int helper(){ return 2; }\n")
        XCTAssertEqual(read("notes.txt"), "todo\n")
        XCTAssertNil(read("stale.txt"))
        // untouched: the other Mac's .git, ignored build output, submodule gitfile
        XCTAssertEqual(read(".git/logs/HEAD"), "log B with more\n")
        XCTAssertEqual(read("build/old.o"), "other bin")
        XCTAssertEqual(read("_cmake_version"), "3.31")
        XCTAssertEqual(read("sub/deep/out/b"), "oo")
        XCTAssertEqual(read("ext/mod/gen/h.c"), "gg")
        XCTAssertEqual(read("trace.log"), "y")
        XCTAssertNil(read("build/app.o"))
        // and a second preview is clean (dates now match too)
        let again = try await preview(.push, git: true)
        XCTAssertEqual(contentChanges(again), [])
    }

    func testHeadsLocalAndRemoteThroughGuard() async throws {
        try makeClones()
        XCTAssertEqual(GitHead.read(repo: local.path), GitHead(branch: "main", commit: "1111111111111111111111111111111111111111"))
        let tmp = root.appendingPathComponent("remote-head")
        let args = RsyncCommand.gitHeadFetchArguments(remotePath: "~/Projects/FruitClip", remote: remote, into: tmp.path,
                                                      sshCommand: fakeSSH.path)
        let r = try await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args)
        XCTAssertTrue(r.succeeded, r.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("logs").path), "only HEAD/refs copied")
        let head = GitHead.read(gitDir: tmp.path)
        XCTAssertEqual(head?.description, "main @ 2222222")
        XCTAssertEqual(GitHead(branch: nil, commit: "abcdef0123").description, "detached @ abcdef0")
    }

    /// With a real git repo: files git tracks that a .gitignore pattern would hide (a `!negation`,
    /// a tracked file matching an ignore rule, a parent repo's rule inside a nested repo) are
    /// still synced, and nothing git ignores is.
    func testRealGitRepoIncludesTrackedFilesThatPatternsWouldHide() async throws {
        let git = "/usr/bin/git"
        guard FileManager.default.isExecutableFile(atPath: git) else { throw XCTSkip("no git") }
        func run(_ dir: URL, _ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: git)
            p.arguments = ["-C", dir.path, "-c", "user.email=t@t", "-c", "user.name=t"] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, args.joined(separator: " "))
        }
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try run(local, "init", "-q")
        try write("JuceLibraryCode\n*.gen\n!keep.gen\nout/\n", local, ".gitignore")
        try write("tracked anyway", local, "JuceLibraryCode/Header.h")        // matches a rule but is tracked
        try write("k", local, "keep.gen")                                       // negated
        try write("x", local, "skip.gen")                                       // ignored
        try write("o", local, "out/o.txt")                                      // ignored
        try write("src", local, "src/a.c")
        try run(local, "add", "-A"); try run(local, "add", "-f", "JuceLibraryCode/Header.h")
        try run(local, "commit", "-qm", "init")
        // nested repo whose own files include a JuceLibraryCode folder (parent rule must not apply)
        let nested = local.appendingPathComponent("ext/Core")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try run(nested, "init", "-q")
        try write("inner", nested, "JuceLibraryCode/Inner.h")
        try run(nested, "add", "-A"); try run(nested, "commit", "-qm", "n")

        let p = try await preview(.push, git: true)
        let created = Set(p.changes.filter { $0.kind == .created && !$0.isDirectory }.map(\.path))
        XCTAssertEqual(created, [".gitignore", "JuceLibraryCode/Header.h", "keep.gen", "src/a.c", "ext/Core/JuceLibraryCode/Inner.h"])
    }

    func testGitignoreTranslation() {
        XCTAssertEqual(GitMode.translate("build/\n*.o\n/top\na/b\n**/deep\n!keep\n# c\n\n", dir: ""),
                       ["build/", "*.o", "/top", "/a/b", "deep"])
        XCTAssertEqual(GitMode.translate("out/\n/only-here\nx/y\n", dir: "sub/dir"),
                       ["/sub/dir/out/", "/sub/dir/**/out/", "/sub/dir/only-here", "/sub/dir/x/y"])
    }
}
