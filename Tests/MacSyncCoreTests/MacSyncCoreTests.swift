import XCTest
@testable import MacSyncCore

final class RsyncCommandTests: XCTestCase {
    let remote = RemoteSettings(host: "mac-mini.local", user: "mitchglad")

    func testRemotePathNormalization() {
        XCTAssertEqual(RsyncCommand.normalizedRemotePath("~/Projects/My Plugin"), "Projects/My Plugin/")
        XCTAssertEqual(RsyncCommand.normalizedRemotePath("~"), "./")
        XCTAssertEqual(RsyncCommand.normalizedRemotePath("~/"), "./")
        XCTAssertEqual(RsyncCommand.normalizedRemotePath("/Users/x/dir/"), "/Users/x/dir/")
    }

    func testRemoteSpecQuotesSpacesAndQuotes() {
        XCTAssertEqual(RsyncCommand.remoteSpec("~/My Stuff", remote: remote), "mitchglad@mac-mini.local:'My Stuff/'")
        XCTAssertEqual(RsyncCommand.remoteSpec("~/it's", remote: remote), "mitchglad@mac-mini.local:'it'\\''s/'")
    }

    func testPushAndPullArguments() {
        let pair = SyncPair(name: "p", localPath: "/Users/me/a b", remotePath: "~/a b", extraExcludes: ["*.log"])
        let push = RsyncCommand.arguments(pair: pair, remote: remote, direction: .push, dryRun: true, delete: true)
        XCTAssertEqual(Array(push.suffix(2)), ["/Users/me/a b/", "mitchglad@mac-mini.local:'a b/'"])
        XCTAssertTrue(push.contains("--dry-run"))
        XCTAssertTrue(push.contains("--delete"))
        XCTAssertTrue(push.contains("--exclude=*.log"))
        XCTAssertTrue(push.contains("--exclude=DerivedData/"))
        XCTAssertFalse(push.contains { $0.contains(".git") })

        let pull = RsyncCommand.arguments(pair: pair, remote: remote, direction: .pull, dryRun: false, delete: false)
        XCTAssertEqual(Array(pull.suffix(2)), ["mitchglad@mac-mini.local:'a b/'", "/Users/me/a b/"])
        XCTAssertFalse(pull.contains("--dry-run"))
        XCTAssertFalse(pull.contains("--delete"))
    }
}

final class RsyncParserTests: XCTestCase {
    func testOpenrsyncOutput() {
        let out = """
        *deleting old/o.txt
        *deleting old/
        >f.s..... a.txt
        cd+++++++ .git/
        >f+++++++ .git/HEAD
        <f+++++++ pushed file.txt
        .d..t.... sub/
        cL+++++++ link -> target
        Number of files: 6
        """
        let p = RsyncParser.parse(out)
        XCTAssertEqual(p.count(.deleted), 2)
        XCTAssertEqual(p.count(.updated), 1)
        XCTAssertEqual(p.count(.created), 4)
        XCTAssertEqual(p.count(.metadata), 1)
        XCTAssertTrue(p.changes.contains { $0.path == "pushed file.txt" && $0.kind == .created })
        XCTAssertTrue(p.changes.contains { $0.path == "link" })
    }

    func testSambaRsync3Output() {
        let out = """
        *deleting   gone.txt
        >f.st...... main.cpp
        >f+++++++++ new file.h
        cd+++++++++ newdir/
        sent 1,234 bytes  received 56 bytes
        """
        let p = RsyncParser.parse(out)
        XCTAssertEqual(p.changes.map(\.path), ["gone.txt", "main.cpp", "new file.h", "newdir/"])
        XCTAssertEqual(p.changes.map(\.kind), [.deleted, .updated, .created, .created])
    }
}
