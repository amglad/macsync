import Foundation

/// A folder on this Mac paired with a folder on the other Mac.
public struct SyncPair: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Absolute path on this Mac.
    public var localPath: String
    /// Path on the other Mac. May start with `~` (relative to the remote home folder).
    public var remotePath: String
    /// Extra rsync exclude patterns, on top of the defaults.
    public var extraExcludes: [String]

    public init(id: UUID = UUID(), name: String, localPath: String, remotePath: String, extraExcludes: [String] = []) {
        self.id = id
        self.name = name
        self.localPath = localPath
        self.remotePath = remotePath
        self.extraExcludes = extraExcludes
    }

    // Tolerate hand-edited JSON that omits optional fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        localPath = try c.decode(String.self, forKey: .localPath)
        remotePath = try c.decode(String.self, forKey: .remotePath)
        extraExcludes = try c.decodeIfPresent([String].self, forKey: .extraExcludes) ?? []
    }

    public var displayName: String {
        name.isEmpty ? (localPath as NSString).lastPathComponent : name
    }
}

public enum SyncDirection: String, Sendable {
    /// This Mac → other Mac.
    case push
    /// Other Mac → this Mac.
    case pull

    public var title: String { self == .push ? "Push" : "Pull" }
    public var arrowDescription: String { self == .push ? "This Mac → Other Mac" : "Other Mac → This Mac" }
}

/// Connection settings for the other Mac.
public struct RemoteSettings: Hashable, Sendable {
    public var host: String
    public var user: String

    public init(host: String, user: String) {
        self.host = host
        self.user = user
    }

    /// `user@host`, or just `host` when no user is set.
    public var destination: String {
        let h = host.trimmingCharacters(in: .whitespaces)
        let u = user.trimmingCharacters(in: .whitespaces)
        return u.isEmpty ? h : "\(u)@\(h)"
    }
}

/// Loads and saves sync pairs as JSON in ~/Library/Application Support/MacSync/pairs.json.
public struct PairStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = PairStore.defaultURL) {
        self.fileURL = fileURL
    }

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MacSync", isDirectory: true).appendingPathComponent("pairs.json")
    }

    public func load() throws -> [SyncPair] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([SyncPair].self, from: data)
    }

    public func save(_ pairs: [SyncPair]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(pairs).write(to: fileURL, options: .atomic)
    }
}
