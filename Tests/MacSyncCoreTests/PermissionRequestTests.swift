import XCTest
@testable import MacSyncCore

/// The guard asks for permission (records a request) ONLY when a folder is refused because it
/// isn't on the allow list. Recording never grants access.
final class PermissionRequestTests: XCTestCase {
    var home: URL!
    var requests: PermissionRequests!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-req-\(UUID().uuidString)")
        for d in ["Projects/capture/deep/deeper", "Other", ".ssh", "Library"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try AllowList(homeDirectory: home.path).save([home.appendingPathComponent("Projects").path])
        requests = PermissionRequests(homeDirectory: home.path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    @discardableResult
    private func guardRun(_ command: String, from: String = "macsync@iron") async throws -> ProcessResult {
        try await ProcessRunner().run(executable: "/usr/bin/env", arguments: [
            "-i", "HOME=\(home.path)", "PATH=/usr/bin:/bin", "SSH_ORIGINAL_COMMAND=\(command)",
            "/bin/zsh", "-f", GuardTests.guardScript, "--from", from,
        ])
    }

    private var realHome: String { AllowList.realPath(home.path)! }

    func testRefusedNotAllowedFolderIsRecorded() async throws {
        let r = try await guardRun("rsync --server -r . 'Other/Sound Library/sound samples/'")
        XCTAssertNotEqual(r.exitCode, 0)
        XCTAssertTrue(r.stderr.contains("not an allowed folder"))
        let reqs = requests.load()
        XCTAssertEqual(reqs.count, 1)
        XCTAssertEqual(reqs.first?.path, realHome + "/Other/Sound Library/sound samples")
        XCTAssertEqual(reqs.first?.from, "macsync@iron")
        XCTAssertEqual(reqs.first?.mode, "receive")
        XCTAssertEqual(reqs.first?.fromName, "iron")
        // Recording grants nothing: still refused, and the allow list is unchanged.
        let again = try await guardRun("macsync-check 'Other/Sound Library/sound samples'")
        XCTAssertNotEqual(again.exitCode, 0)
        XCTAssertEqual(AllowList(homeDirectory: home.path).load(), [home.appendingPathComponent("Projects").path])
    }

    func testPolicyRefusalsAreNotRecorded() async throws {
        for cmd in ["macsync-check '.ssh'", "macsync-check 'Library/x'", "macsync-check '/'", "macsync-check '~'",
                    "macsync-check 'Projects/../Other'", "macsync-check '/Volumes/NoSuchDriveXYZ/x'",
                    "rsync --server -L . 'Other/x/'", "rsync --server . 'Other/x/'; id", "ls", "macsync-check '/Users'"] {
            try await guardRun(cmd)
        }
        XCTAssertTrue(requests.load().isEmpty, "\(requests.load())")
    }

    func testDedupeAndCap() async throws {
        try await guardRun("macsync-check 'Other/a'")
        try await guardRun("rsync --server --sender -r . 'Other/a/'")
        XCTAssertEqual(requests.load().count, 1, "same folder → one request")
        XCTAssertEqual(requests.load().first?.mode, "send", "newest wins")
        for i in 0..<30 { try await guardRun("macsync-check 'Other/n\(i)'") }
        let all = requests.load()
        XCTAssertEqual(all.count, 20, "capped")
        XCTAssertEqual(all.last?.path, realHome + "/Other/n29")
    }

    func testFromLabelIsSanitised() async throws {
        try await guardRun("macsync-check 'Other/x'", from: "evil\"; touch /tmp/pwned;'\tx")
        let from = requests.load().first?.from ?? ""
        XCTAssertTrue(from.allSatisfy { $0.isLetter || $0.isNumber || "@._-".contains($0) }, from)
        XCTAssertEqual(requests.load().first?.path, realHome + "/Other/x")
    }

    func testOddFolderNamesRoundTrip() async throws {
        try await guardRun("macsync-check 'Other/it'\\''s (old) [v2] *'")
        XCTAssertEqual(requests.load().first?.path, realHome + "/Other/it's (old) [v2] *")
        requests.remove(realHome + "/Other/it's (old) [v2] *")
        XCTAssertTrue(requests.load().isEmpty)
    }

    func testParentChoicesStopBeforeHome() throws {
        let target = realHome + "/Other/Sound Library/sounds/samples"
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true)
        let choices = requests.parentChoices(for: target, allowList: AllowList(homeDirectory: home.path))
        XCTAssertEqual(choices, [realHome + "/Other/Sound Library/sounds", realHome + "/Other/Sound Library", realHome + "/Other"])
    }

    func testAllowedParentCoversEveryDepthAndProjectsIsAllowed() async throws {
        // ~/Projects itself is an acceptable entry (it's only ~, /, /Users, /Volumes, ~/.ssh, ~/Library… that aren't).
        XCTAssertNil(AllowList(homeDirectory: home.path).problem(with: realHome + "/Projects"))
        for sub in ["Projects", "Projects/capture", "Projects/capture/deep/deeper", "Projects/new/not/yet/created"] {
            let r = try await guardRun("macsync-check '\(sub)'")
            XCTAssertEqual(r.exitCode, 0, "\(sub): \(r.stderr)")
        }
        XCTAssertTrue(requests.load().isEmpty)
    }
}
