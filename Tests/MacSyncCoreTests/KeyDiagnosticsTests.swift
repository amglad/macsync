import XCTest
@testable import MacSyncCore

final class KeyDiagnosticsTests: XCTestCase {
    func testDetectsPassphraseAndMissingKey() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func makeKey(_ name: String, passphrase: String) async throws -> String {
            let path = dir.appendingPathComponent(name).path
            let r = try await ProcessRunner().run(executable: RsyncCommand.sshKeygenPath,
                                                  arguments: ["-q", "-t", "ed25519", "-N", passphrase, "-C", name, "-f", path])
            XCTAssertTrue(r.succeeded, r.stderr)
            return path
        }

        let locked = await KeyDiagnostics.check(keyPath: try await makeKey("locked", passphrase: "correct horse"))
        XCTAssertTrue(locked.exists)
        XCTAssertTrue(locked.hasPassphrase)
        XCTAssertFalse(locked.loadedInAgent, "a fresh temp key is never in the agent")
        XCTAssertTrue(locked.probablyLocked)
        XCTAssertTrue(locked.fingerprint?.hasPrefix("SHA256:") ?? false)

        let open = await KeyDiagnostics.check(keyPath: try await makeKey("open", passphrase: ""))
        XCTAssertFalse(open.hasPassphrase)
        XCTAssertFalse(open.probablyLocked)

        let missing = await KeyDiagnostics.check(keyPath: dir.appendingPathComponent("nope").path)
        XCTAssertFalse(missing.exists)
        XCTAssertFalse(missing.probablyLocked)
    }

    func testAppUsesAppleToolsAndKeychainOptions() {
        XCTAssertEqual(RsyncCommand.sshPath, "/usr/bin/ssh")
        XCTAssertEqual(RsyncCommand.sshAddPath, "/usr/bin/ssh-add")
        XCTAssertEqual(RsyncCommand.rsyncPath, "/usr/bin/rsync")
        let opts = RsyncCommand.sshOptions().joined(separator: " ")
        for o in ["UseKeychain=yes", "AddKeysToAgent=yes", "BatchMode=yes", "IdentitiesOnly=yes", "PasswordAuthentication=no"] {
            XCTAssertTrue(opts.contains(o), o)
        }
        XCTAssertTrue(RsyncCommand.defaultSSHCommand.hasPrefix("/usr/bin/ssh "))
    }
}
