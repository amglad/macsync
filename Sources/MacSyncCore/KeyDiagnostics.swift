import Foundation

/// Checks whether MacSync's key can be used without a prompt: if it has a passphrase, it must
/// be loaded in ssh-agent (e.g. by `/usr/bin/ssh-add --apple-use-keychain`). Used to explain
/// "Permission denied (publickey)" — a locked key is silently skipped because of BatchMode.
public struct KeyDiagnostics: Equatable, Sendable {
    public var exists: Bool
    public var hasPassphrase: Bool
    public var loadedInAgent: Bool
    public var fingerprint: String?

    /// Passphrase-protected and not in the agent: ssh can only use it if the keychain has the passphrase.
    public var probablyLocked: Bool { exists && hasPassphrase && !loadedInAgent }

    public static var unlockCommand: String {
        "\(RsyncCommand.sshAddPath) --apple-use-keychain ~/.ssh/macsync_ed25519"
    }

    public static func check(keyPath: String = RsyncCommand.keyPath) async -> KeyDiagnostics {
        guard FileManager.default.fileExists(atPath: keyPath) else {
            return KeyDiagnostics(exists: false, hasPassphrase: false, loadedInAgent: false, fingerprint: nil)
        }
        // An empty passphrase works only if the key has none. Never prompts (-P given, stdin is /dev/null).
        let noPass = try? await ProcessRunner().run(executable: RsyncCommand.sshKeygenPath,
                                                    arguments: ["-y", "-P", "", "-f", keyPath])
        let hasPassphrase = !(noPass?.succeeded ?? false)

        let fp = try? await ProcessRunner().run(executable: RsyncCommand.sshKeygenPath,
                                                arguments: ["-l", "-f", keyPath + ".pub"])
        let fingerprint = fp?.stdout.split(separator: " ").dropFirst().first.map(String.init)

        var loaded = false
        if let fingerprint {
            let agent = try? await ProcessRunner().run(executable: RsyncCommand.sshAddPath, arguments: ["-l"])
            loaded = agent?.stdout.contains(fingerprint) ?? false
        }
        return KeyDiagnostics(exists: true, hasPassphrase: hasPassphrase, loadedInAgent: loaded, fingerprint: fingerprint)
    }
}
