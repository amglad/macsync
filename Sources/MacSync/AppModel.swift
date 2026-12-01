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
    case unknown, testing, ok(String), failed(String)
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

    // MARK: Pairs (pairs.json)

    private(set) var pairs: [SyncPair] = []
    var storeError: String?
    private let store = PairStore()

    // MARK: Runtime state

    var job: SyncJob?
    var connection: ConnectionStatus = .unknown
    private var runner: ProcessRunner?

    init() {
        remoteHost = UserDefaults.standard.string(forKey: "remoteHost") ?? "mac-mini.local"
        remoteUser = UserDefaults.standard.string(forKey: "remoteUser") ?? NSUserName()
        do {
            pairs = try store.load()
        } catch {
            storeError = "Couldn't read \(store.fileURL.path): \(error.localizedDescription)"
        }
    }

    var pairsFilePath: String { store.fileURL.path }

    var isBusy: Bool {
        guard let job else { return false }
        switch job.phase {
        case .previewing, .syncing: return true
        default: return false
        }
    }

    // MARK: Pair editing

    func upsert(_ pair: SyncPair) {
        if let i = pairs.firstIndex(where: { $0.id == pair.id }) {
            pairs[i] = pair
        } else {
            pairs.append(pair)
        }
        persist()
    }

    func delete(_ pair: SyncPair) {
        pairs.removeAll { $0.id == pair.id }
        persist()
    }

    func move(from source: IndexSet, to destination: Int) {
        pairs.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    private func persist() {
        do {
            try store.save(pairs)
            storeError = nil
        } catch {
            storeError = "Couldn't save pairs: \(error.localizedDescription)"
        }
    }

    // MARK: Connection test

    func testConnection() {
        let remote = self.remote
        guard !remote.host.trimmingCharacters(in: .whitespaces).isEmpty else {
            connection = .failed("Enter the other Mac's host name first.")
            return
        }
        connection = .testing
        Task {
            let result = try? await ProcessRunner().run(
                executable: RsyncCommand.sshPath,
                arguments: RsyncCommand.testConnectionArguments(remote: remote)
            )
            guard remote == self.remote else { return } // settings changed meanwhile
            if let result, result.succeeded {
                connection = .ok("Connected to \(remote.destination) without a password.")
            } else {
                let detail = result?.stderr.trimmingCharacters(in: .whitespacesAndNewlines) ?? "ssh could not be started."
                connection = .failed(detail.isEmpty ? "ssh exited with code \(result?.exitCode ?? -1)." : detail)
            }
        }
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
                    self.job?.phase = .finished(success: false, message: Self.describeFailure(result))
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
                    self.job?.phase = .finished(success: false, message: Self.describeFailure(result))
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
        if pair.localPath.isEmpty || pair.remotePath.trimmingCharacters(in: .whitespaces).isEmpty {
            return "This pair needs both a local and a remote folder."
        }
        var isDir: ObjCBool = false
        let local = (pair.localPath as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: local, isDirectory: &isDir), !isDir.boolValue {
            return "\(local) is not a folder."
        }
        return nil
    }

    static func describeFailure(_ result: ProcessResult) -> String {
        let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        var msg = "rsync failed (exit code \(result.exitCode))."
        if !err.isEmpty {
            let tail = err.split(separator: "\n").suffix(6).joined(separator: "\n")
            msg += "\n" + tail
        }
        let lower = err.lowercased()
        if lower.contains("permission denied") || lower.contains("connection refused")
            || lower.contains("could not resolve") || lower.contains("timed out") || lower.contains("host key") {
            msg += "\n\nCheck that Remote Login is on for the other Mac and that your SSH key is set up (see README). Use “Test connection” in Settings."
        }
        return msg
    }
}
