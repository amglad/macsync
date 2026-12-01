import Foundation

/// A folder the other Mac tried to sync that isn't on this Mac's allow list yet.
/// Recorded by the guard (scripts/rsync-only.sh) in ~/.macsync/requests.tsv; the app asks the
/// person at THIS Mac whether to allow it. Recording a request grants nothing.
public struct PermissionRequest: Equatable, Hashable, Sendable, Identifiable {
    public var date: Date
    /// Label of the requesting Mac's key, e.g. "macsync@iron".
    public var from: String
    /// "receive" (the other Mac pushes here), "send" (it pulls from here) or "check" (Test connection).
    public var mode: String
    /// Absolute, symlink-resolved path on this Mac.
    public var path: String

    public var id: String { path }

    /// "iron" from "macsync@iron".
    public var fromName: String {
        let name = from.split(separator: "@").last.map(String.init) ?? from
        return name.isEmpty || name == "unknown" ? "The other Mac" : name
    }

    public var verb: String {
        switch mode {
        case "receive": "push to"
        case "send": "pull from"
        default: "sync"
        }
    }
}

public struct PermissionRequests: Sendable {
    public let fileURL: URL
    public let homeDirectory: String

    public init(homeDirectory: String = NSHomeDirectory()) {
        self.homeDirectory = homeDirectory
        fileURL = URL(fileURLWithPath: homeDirectory).appendingPathComponent(".macsync/requests.tsv")
    }

    public func load() -> [PermissionRequest] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4, let t = TimeInterval(parts[0]), parts[3].hasPrefix("/") else { return nil }
            return PermissionRequest(date: Date(timeIntervalSince1970: t), from: parts[1], mode: parts[2], path: parts[3])
        }
    }

    /// Removes the request for `path` (after it was answered).
    public func remove(_ path: String) {
        let kept = load().filter { $0.path != path }
        let body = kept.map { "\(Int($0.date.timeIntervalSince1970))\t\($0.from)\t\($0.mode)\t\($0.path)\n" }.joined()
        let tmp = fileURL.appendingPathExtension("app-tmp")
        do {
            try body.write(to: tmp, atomically: false, encoding: .utf8)
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    /// Folders between the requested one and the home folder (or /), nearest first, that
    /// could be allowed instead, e.g. ~/Sound Library/sounds, ~/Sound Library.
    public func parentChoices(for path: String, allowList: AllowList) -> [String] {
        var out: [String] = []
        var p = (path as NSString).deletingLastPathComponent
        while p != "/" && !p.isEmpty {
            if allowList.problem(with: p) == nil, FileManager.default.fileExists(atPath: p) { out.append(p) }
            p = (p as NSString).deletingLastPathComponent
        }
        return out
    }
}
