import Foundation
import Observation
import MacSyncCore

/// State of the one sync operation that can run at a time.
enum SyncPhase {
    case idle
    case previewing
    case previewReady(RsyncPreview)
    case syncing(done: Int, expected: Int, preview: RsyncPreview)
    case finished(success: Bool, message: String)
}

@MainActor
struct SyncJob: Identifiable {
    let id = UUID()
    let pair: SyncPair
    let direction: SyncDirection
    let remote: RemoteSettings
    var phase: SyncPhase = .previewing
    var allowDelete = true
    var log = ""
}

enum ConnectionStatus: Equatable {
    case unknown
    case testing
    case noKey
    case result(LockdownStatus)
}

@MainActor
@Observable
final class AppModel {
    // MARK: Settings (UserDefaults)

    var remoteHost: String {
        didSet { UserDefaults.standard.set(remoteHost, forKey: "remoteHost"); connection = .unknown }
    }
    var remoteUser: String {
        didSet { UserDefaults.standard.set(remoteUser, forKey: "remoteUser"); connection = .unknown }
    }
    var remote: RemoteSettings { RemoteSettings(host: remoteHost, user: remoteUser) }

    // MARK: One-off sync form (remembered between launches, nothing else is saved)

    var localPath: String {
        didSet { UserDefaults.standard.set(localPath, forKey: "quickLocalPath") }
    }
    var remotePath: String {
        didSet { UserDefaults.standard.set(remotePath, forKey: "quickRemotePath"); remoteFolderCheck = nil }
    }

    /// Last few local/remote combinations, so repeat syncs are one click.
    /// Stored in ~/Library/Application Support/MacSync/pairs.json (older saved pairs show up here).
    private(set) var recents: [SyncPair] = []
    var storeError: String?
    private let store = PairStore()
    static let maxRecents = 5

    // MARK: Runtime state

    var job: SyncJob?
    var connection: ConnectionStatus = .unknown
    /// Does the other Mac allow the "Other Mac" folder currently in the form?
    var remoteFolderCheck: FolderCheck?
    /// Filled in when the other Mac rejects the key, to tell "locked key" from "key not installed".
    var keyDiagnostics: KeyDiagnostics?

    // MARK: Allow list (folders on THIS Mac the other Mac may sync)

    let allowList = AllowList()
    private(set) var allowedFolders: [String] = []
    var allowListError: String?
    private var runner: ProcessRunner?

    init() {
        let host = UserDefaults.standard.string(forKey: "remoteHost")
        remoteHost = (host == nil || host == "mac-mini.local") ? "" : host!
        remoteUser = UserDefaults.standard.string(forKey: "remoteUser") ?? NSUserName()
        localPath = UserDefaults.standard.string(forKey: "quickLocalPath") ?? ""
        remotePath = UserDefaults.standard.string(forKey: "quickRemotePath") ?? ""
        do {
            recents = Array(try store.load().prefix(Self.maxRecents))
        } catch {
            // An unreadable old file just means no recents; it's overwritten on the next sync.
            recents = []
        }
        refreshAllowList()
    }

    func refreshAllowList() {
        allowedFolders = allowList.load()
    }

    func addAllowedFolder(_ path: String) {
        do {
            try allowList.add(path)
            allowListError = nil
        } catch {
            allowListError = error.localizedDescription
        }
        refreshAllowList()
    }

    func removeAllowedFolder(_ path: String) {
        do {
            try allowList.remove(path)
            allowListError = nil
        } catch {
            allowListError = error.localizedDescription
        }
        refreshAllowList()
    }

    var isBusy: Bool {
        guard let job else { return false }
        switch job.phase {
        case .previewing, .syncing: return true
        default: return false
        }
    }

    // MARK: Recents

    func useRecent(_ pair: SyncPair) {
        localPath = pair.localPath
        remotePath = pair.remotePath
    }

    func removeRecent(_ pair: SyncPair) {
        recents.removeAll { $0.id == pair.id }
        persistRecents()
    }

    func clearRecents() {
        recents = []
        persistRecents()
    }

    private func remember(_ pair: SyncPair) {
        recents.removeAll { $0.localPath == pair.localPath && $0.remotePath == pair.remotePath }
        recents.insert(pair, at: 0)
        recents = Array(recents.prefix(Self.maxRecents))
        persistRecents()
    }

    private func persistRecents() {
        do {
            try store.save(recents)
            storeError = nil
        } catch {
            storeError = "Couldn't save recent syncs: \(error.localizedDescription)"
        }
    }

    /// Other-Mac paths used before, for the dropdown.
    var recentRemotePaths: [String] {
        var seen = Set<String>()
        return recents.map(\.remotePath).filter { seen.insert($0).inserted }
    }

    // MARK: Connection test

    func testConnection() {
        let remote = self.remote
        guard !remote.host.trimmingCharacters(in: .whitespaces).isEmpty else {
            connection = .result(.unreachable("Enter the other Mac's host name first."))
            return
        }
        guard RsyncCommand.keyExists else {
            connection = .noKey
            return
        }
        connection = .testing
        remoteFolderCheck = nil
        keyDiagnostics = nil
        let folder = remotePath.trimmingCharacters(in: .whitespaces)
        Task {
            // 1. Try to run `id` on the other Mac. A locked-down Mac must refuse it.
            let r = try? await ProcessRunner().run(
                executable: RsyncCommand.sshPath,
                arguments: RsyncCommand.testConnectionArguments(remote: remote)
            )
            guard remote == self.remote else { return } // settings changed meanwhile
            let status = r.map(LockdownStatus.classify) ?? .unreachable("ssh could not be started.")
            if case .keyNotAccepted = status {
                let diag = await KeyDiagnostics.check()
                guard remote == self.remote else { return }
                keyDiagnostics = diag
            }
            connection = .result(status)

            // 2. Ask the guard whether the "Other Mac" folder in the menu is allowed.
            guard status == .lockedDown, !folder.isEmpty else { return }
            let c = try? await ProcessRunner().run(
                executable: RsyncCommand.sshPath,
                arguments: RsyncCommand.checkFolderArguments(remotePath: folder, remote: remote)
            )
            guard remote == self.remote, folder == self.remotePath.trimmingCharacters(in: .whitespaces) else { return }
            remoteFolderCheck = c.map(FolderCheck.classify) ?? .unknown("ssh could not be started.")
        }
    }

    // MARK: One-off sync

    func start(_ direction: SyncDirection) {
        let local = (localPath.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        let remote = remotePath.trimmingCharacters(in: .whitespaces)
        let pair = SyncPair(name: (local as NSString).lastPathComponent, localPath: local, remotePath: remote)
        if direction == .push, !local.isEmpty, !FileManager.default.fileExists(atPath: local) {
            var job = SyncJob(pair: pair, direction: direction, remote: self.remote)
            job.phase = .finished(success: false, message: "\(local) doesn't exist on this Mac, so there's nothing to push.")
            self.job = job
            return
        }
        startPreview(pair: pair, direction: direction)
    }

    // MARK: Sync

    /// Step 1: dry run to build a preview.
    func startPreview(pair: SyncPair, direction: SyncDirection) {
        guard !isBusy else { return }
        if let problem = validate(pair) {
            var job = SyncJob(pair: pair, direction: direction, remote: remote)
            job.phase = .finished(success: false, message: problem)
            self.job = job
            return
        }
        var job = SyncJob(pair: pair, direction: direction, remote: remote)
        job.phase = .previewing
        self.job = job
        let jobID = job.id

        let args = RsyncCommand.arguments(pair: pair, remote: job.remote, direction: direction, dryRun: true, delete: true)
        appendLog("$ " + RsyncCommand.displayString(executable: RsyncCommand.rsyncPath, arguments: args) + "\n", jobID: jobID)

        let runner = ProcessRunner()
        self.runner = runner
        Task {
            do {
                let result = try await runner.run(executable: RsyncCommand.rsyncPath, arguments: args)
                guard self.job?.id == jobID else { return }
                appendLog(result.stdout + result.stderr, jobID: jobID)
                if result.wasCancelled {
                    self.job?.phase = .finished(success: false, message: "Cancelled.")
                } else if result.succeeded {
                    self.job?.phase = .previewReady(RsyncParser.parse(result.stdout))
                } else {
                    self.job?.phase = .finished(success: false, message: Self.describeFailure(result, host: self.job?.remote.host ?? "", remotePath: self.job?.pair.remotePath ?? ""))
                }
            } catch {
                guard self.job?.id == jobID else { return }
                self.job?.phase = .finished(success: false, message: error.localizedDescription)
            }
        }
    }

    /// Step 2: the real sync, after the user confirmed the preview.
    func confirmSync() {
        guard let job, case .previewReady(let preview) = job.phase else { return }
        let jobID = job.id
        let expected = preview.expectedLineCount(includeDeletes: job.allowDelete)
        remember(job.pair)
        self.job?.phase = .syncing(done: 0, expected: expected, preview: preview)

        let args = RsyncCommand.arguments(pair: job.pair, remote: job.remote, direction: job.direction, dryRun: false, delete: job.allowDelete)
        appendLog("\n$ " + RsyncCommand.displayString(executable: RsyncCommand.rsyncPath, arguments: args) + "\n", jobID: jobID)

        let runner = ProcessRunner()
        self.runner = runner
        Task {
            do {
                let result = try await runner.run(executable: RsyncCommand.rsyncPath, arguments: args) { line in
                    guard RsyncParser.parseLine(line) != nil else { return }
                    Task { @MainActor in self.bumpProgress(jobID: jobID) }
                }
                guard self.job?.id == jobID else { return }
                appendLog(result.stdout + result.stderr, jobID: jobID)
                if result.wasCancelled {
                    self.job?.phase = .finished(success: false, message: "Cancelled. Some files may already have been copied.")
                } else if result.succeeded {
                    let done = RsyncParser.parse(result.stdout)
                    let msg = "Done: \(done.count(.created)) new, \(done.count(.updated)) changed, \(done.count(.deleted)) deleted."
                    self.job?.phase = .finished(success: true, message: msg)
                } else {
                    self.job?.phase = .finished(success: false, message: Self.describeFailure(result, host: self.job?.remote.host ?? "", remotePath: self.job?.pair.remotePath ?? ""))
                }
            } catch {
                guard self.job?.id == jobID else { return }
                self.job?.phase = .finished(success: false, message: error.localizedDescription)
            }
        }
    }

    func cancel() {
        runner?.cancel()
        if let job, case .previewReady = job.phase { self.job = nil }
    }

    func dismissJob() {
        guard !isBusy else { return }
        job = nil
    }

    private func bumpProgress(jobID: UUID) {
        guard let job, job.id == jobID, case .syncing(let done, let expected, let preview) = job.phase else { return }
        self.job?.phase = .syncing(done: done + 1, expected: expected, preview: preview)
    }

    private func appendLog(_ text: String, jobID: UUID) {
        guard job?.id == jobID else { return }
        job?.log += text
    }

    private func validate(_ pair: SyncPair) -> String? {
        if remote.host.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Set the other Mac's host name in Settings first."
        }
        if !RsyncCommand.keyExists {
            return "MacSync's SSH key (\(abbreviateTilde(RsyncCommand.keyPath))) doesn't exist yet. "
                + "Run `scripts/setup-ssh.sh client` in Terminal (see README › Security setup)."
        }
        if pair.localPath.isEmpty || pair.remotePath.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Choose a folder on this Mac and type the folder on the other Mac first."
        }
        var isDir: ObjCBool = false
        let local = (pair.localPath as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: local, isDirectory: &isDir), !isDir.boolValue {
            return "\(local) is not a folder."
        }
        return nil
    }

    static func describeFailure(_ result: ProcessResult, host: String = "", remotePath: String = "") -> String {
        let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        var msg = "rsync failed (exit code \(result.exitCode))."
        if !err.isEmpty {
            let tail = err.split(separator: "\n").suffix(6).joined(separator: "\n")
            msg += "\n" + tail
        }
        let lower = err.lowercased()
        if lower.contains("macsync-guard: refused") {
            msg += "\n\n\(host.isEmpty ? "The other Mac" : host) hasn't allowed \(remotePath). On that Mac, open MacSync › Settings › "
                + "Allowed folders and add it (or run `scripts/setup-ssh.sh allow <folder>` there)."
        } else if lower.contains("permission denied") {
            msg += "\n\nThe other Mac rejected MacSync's key. If this Mac's key has a passphrase, it may be locked: in Terminal run\n"
                + "  \(KeyDiagnostics.unlockCommand)\n"
                + "Otherwise the other Mac doesn't have this Mac's key yet (README › Security setup). Use “Test connection” in Settings for details."
        } else if lower.contains("connection refused")
            || lower.contains("could not resolve") || lower.contains("timed out") || lower.contains("host key") {
            msg += "\n\nCheck that the other Mac is awake with Remote Login on, and that this Mac's MacSync key is installed there "
                + "(README › Security setup). Use “Test connection” in Settings."
        }
        return msg
    }
}

func abbreviateTilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
