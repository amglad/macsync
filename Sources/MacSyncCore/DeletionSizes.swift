import Foundation

/// rsync doesn't print sizes for "*deleting" lines, so the preview fills them in:
/// - Pull: the files to delete are on this Mac, so just read their sizes.
/// - Push: the files are on the other Mac. A second dry run in the other direction
///   (other Mac → this Mac, without --delete) lists exactly those files with their sizes.
public enum DeletionSizes {
    public static func fill(
        _ preview: RsyncPreview,
        pair: SyncPair,
        remote: RemoteSettings,
        direction: SyncDirection,
        git: GitMode? = nil,
        sshCommand: String = RsyncCommand.defaultSSHCommand
    ) async -> RsyncPreview {
        guard preview.changes.contains(where: { $0.kind == .deleted && !$0.isDirectory }) else { return preview }
        var sizes: [String: Int64] = [:]

        switch direction {
        case .pull:
            let root = RsyncCommand.localSpec(pair.localPath)
            for c in preview.changes where c.kind == .deleted && !c.isDirectory {
                let attrs = try? FileManager.default.attributesOfItem(atPath: root + c.path)
                sizes[c.path] = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            }
        case .push:
            let args = RsyncCommand.arguments(pair: pair, remote: remote, direction: .pull,
                                              dryRun: true, delete: false, git: git, sshCommand: sshCommand)
            guard let r = try? await ProcessRunner().run(executable: RsyncCommand.rsyncPath, arguments: args),
                  r.succeeded else { return preview }
            for c in RsyncParser.parse(r.stdout, withSizes: true).changes where !c.isDirectory {
                if let s = c.size { sizes[c.path] = s }
            }
        }

        var out = preview
        out.changes = preview.changes.map { c in
            guard c.kind == .deleted, !c.isDirectory, let s = sizes[c.path] else { return c }
            var c = c
            c.size = s
            return c
        }
        return out
    }
}

public enum ByteText {
    public static func string(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
