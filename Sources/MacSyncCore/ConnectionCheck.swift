import Foundation

/// Interprets the result of `ssh <other Mac> id`, which a locked-down Mac must refuse.
public enum LockdownStatus: Equatable, Sendable {
    /// Connected, and the guard refused the command: the key can only run rsync on allowed folders.
    case lockedDown
    /// Connected and `id` RAN: this key has full shell access on the other Mac.
    case fullShell(String)
    /// Reached the other Mac but it didn't accept MacSync's key.
    case keyNotAccepted(String)
    /// Couldn't reach the other Mac at all (off, asleep, wrong name, Remote Login off…).
    case unreachable(String)

    public static func classify(_ r: ProcessResult) -> LockdownStatus {
        let err = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.exitCode == 0 { return .fullShell(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if err.contains("macsync-guard:") { return .lockedDown }
        let lower = err.lowercased()
        if lower.contains("permission denied") || lower.contains("too many authentication failures") {
            return .keyNotAccepted(err)
        }
        return .unreachable(err.isEmpty ? "ssh exited with code \(r.exitCode)." : err)
    }
}

/// Interprets `ssh <other Mac> macsync-check '<folder>'`.
public enum FolderCheck: Equatable, Sendable {
    case allowed
    case notAllowed(String)
    case unknown(String)

    public static func classify(_ r: ProcessResult) -> FolderCheck {
        if r.exitCode == 0, r.stdout.contains("macsync-guard: allowed") { return .allowed }
        if let line = r.stderr.split(separator: "\n").first(where: { $0.contains("macsync-guard: refused:") }) {
            let reason = line.components(separatedBy: "macsync-guard: refused:").last ?? String(line)
            return .notAllowed(reason.trimmingCharacters(in: .whitespaces))
        }
        let err = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unknown(err.isEmpty ? "No answer from the guard (exit \(r.exitCode))." : err)
    }
}
