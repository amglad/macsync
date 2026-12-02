import Foundation
import Observation
import MacSyncCore

/// State of the one sync operation that can run at a time.
enum SyncPhase {
    case idle
    case previewing
    case previewReady(RsyncPreview)
    case syncing(done: Int, expected: Int, bytesDone: Int64, bytesTotal: Int64, preview: RsyncPreview)
    case finished(success: Bool, message: String)
    /// The other Mac refused the folder because it isn't on its allow list yet; it has been
    /// asked to approve. We re-check every few seconds and continue once it's allowed.
    case waitingForApproval(path: String, since: Date)
}

@MainActor
struct SyncJob: Identifiable {
    let id = UUID()
    let pair: SyncPair
    let direction: SyncDirection
    let remote: RemoteSettings
    var phase: SyncPhase = .previewing
    var allowDelete = true
    /// Required before confirming a large deletion (see RsyncPreview.isLargeDeletion).
    var largeDeletionAcknowledged = false
    /// Files (relative paths) the user unticked: left out of the real sync (neither copied nor deleted).
    var skipped: Set<String> = []
    var log = ""
    /// Set when syncing a git repo in Git mode (working-tree changes only).
    var git: GitMode?
    /// Branch/commit on each side (Git mode), to warn when they differ.
    var localHead: GitHead?
    var remoteHead: GitHead?
    var headsChecked = false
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
        didSet { UserDefaults.standard.set(remoteHost, forKey: "remoteHost"); connection = .unknown; lastConnectionOK = nil }
    }
    var remoteUser: String {
        didSet { UserDefaults.standard.set(remoteUser, forKey: "remoteUser"); connection = .unknown; lastConnectionOK = nil }
    }
    var remote: RemoteSettings { RemoteSettings(host: remoteHost, user: remoteUser) }

    // MARK: One-off sync form (remembered between launches, nothing else is saved)

    var localPath: String {
        didSet {
            UserDefaults.standard.set(localPath, forKey: "quickLocalPath")
            if localPath != oldValue { useGitMode = true }   // new folder: default back to Git mode
        }
    }
    var remotePath: String {
        didSet { UserDefaults.standard.set(remotePath, forKey: "quickRemotePath"); remoteFolderCheck = nil }
    }

    /// For git repos: sync only working-tree changes (skip .git and ignored files, compare by
    /// content). On by default whenever the folder on this Mac is a repo.
    var useGitMode = true

    var localIsRepo: Bool {
        let p = localPath.trimmingCharacters(in: .whitespaces)
        return !p.isEmpty && GitMode.isRepo(p)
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
    /// Did the last Test connection / preview / sync this session reach the other Mac? nil = not tried yet.
    var lastConnectionOK: Bool?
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
        case .previewing, .syncing, .waitingForApproval: return true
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
            lastConnectionOK = (status == .lockedDown)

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
        if let drive = VolumeCheck.missingVolume(for: local) {
            var job = SyncJob(pair: pair, direction: direction, remote: self.remote)
            job.phase = .finished(success: false, message: VolumeCheck.message(for: drive))
            self.job = job
            return
        }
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
        let gitMode = useGitMode && GitMode.isRepo(pair.localPath)
        self.job = job
        let jobID = job.id

        let runner = ProcessRunner()
        self.runner = runner
        Task {
            do {
                if gitMode {
                    let git = try await GitMode.prepare(repo: pair.localPath, extraExcludes: RsyncCommand.excludes(for: pair))
                    guard self.job?.id == jobID else { return }
                    self.job?.git = git
                }
                guard let job = self.job, job.id == jobID else { return }
                let args = RsyncCommand.arguments(pair: pair, remote: job.remote, direction: direction, dryRun: true, delete: true,
                                                  git: job.git)
                appendLog("$ " + RsyncCommand.displayString(executable: RsyncCommand.rsyncPath, arguments: args) + "\n", jobID: jobID)
                let result = try await runner.run(executable: RsyncCommand.rsyncPath, arguments: args)
                guard self.job?.id == jobID else { return }
                appendLog(result.stdout + result.stderr, jobID: jobID)
                noteConnection(result)
                if result.wasCancelled {
                    self.job?.phase = .finished(success: false, message: "Cancelled.")
                } else if result.succeeded {
                    let parsed = RsyncParser.parse(result.stdout, withSizes: true)
                    let sized = await DeletionSizes.fill(parsed, pair: pair, remote: job.remote, direction: direction, git: job.git)
                    guard self.job?.id == jobID, case .previewing = self.job?.phase else { return }
                    self.job?.phase = .previewReady(sized)
                    // After the folder is known to be allowed (so this never triggers a request for .git).
                    if self.job?.git != nil { checkHeads(jobID: jobID, pair: pair, remote: job.remote) }
                } else if result.stderr.contains("not an allowed folder") {
                    // The other Mac has been asked to approve this folder; wait for it.
                    self.job?.phase = .waitingForApproval(path: pair.remotePath, since: Date())
                    waitForApproval(jobID: jobID, pair: pair, direction: direction)
                } else {
                    // Build the message first: reading self.job inside `self.job?.phase = …` overlaps
                    // the write access and traps (Swift exclusivity violation).
                    let message = Self.describeFailure(result, host: self.job?.remote.host ?? "", remotePath: self.job?.pair.remotePath ?? "")
                    self.job?.phase = .finished(success: false, message: message)
                }
            } catch {
                guard self.job?.id == jobID else { return }
                self.job?.phase = .finished(success: false, message: error.localizedDescription)
            }
        }
    }

    /// The preview without the files the user chose to skip (for counts, sizes and checks).
    static func effective(_ preview: RsyncPreview, skipping skipped: Set<String>) -> RsyncPreview {
        guard !skipped.isEmpty else { return preview }
        var p = preview
        p.changes = preview.changes.filter { !skipped.contains($0.path) }
        return p
    }

    func setSkipped(_ path: String, _ skip: Bool) {
        if skip { job?.skipped.insert(path) } else { job?.skipped.remove(path) }
    }

    /// Diff for one file of the current preview: the target's copy → the source's copy (what the
    /// target will become). The other Mac's copy is fetched read-only into a temp folder.
    func diff(for change: RsyncChange) async -> DiffEngine.Result {
        guard let job else { return .failed("No sync in progress.") }
        if !DiffSupport.isTextName(change.path) { return .notText(before: nil, after: change.size) }
        if let s = change.size, s > DiffSupport.maxFileBytes { return .tooLarge(s) }

        let localFile = RsyncCommand.localSpec(job.pair.localPath) + change.path
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-diff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Does each side have the file? created → only the source has it; deleted → only the target.
        let sourceHas = change.kind != .deleted, targetHas = change.kind != .created
        let localHas = job.direction == .push ? sourceHas : targetHas
        let remoteHas = job.direction == .push ? targetHas : sourceHas

        var remoteFile: String?
        if remoteHas {
            try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            let r = try? await ProcessRunner().run(
                executable: RsyncCommand.rsyncPath,
                arguments: RsyncCommand.singleFileFetchArguments(remotePath: job.pair.remotePath, relativeFile: change.path,
                                                                 remote: job.remote, into: tmp.path))
            guard let r, r.succeeded else {
                return .failed("Couldn't fetch \(job.remote.host)'s copy: \(r?.stderr.trimmingCharacters(in: .whitespacesAndNewlines) ?? "rsync failed")")
            }
            remoteFile = tmp.appendingPathComponent((change.path as NSString).lastPathComponent).path
        }
        let local = localHas ? localFile : nil
        let (before, after) = job.direction == .push ? (remoteFile, local) : (local, remoteFile)
        return await DiffEngine.diff(path: change.path, before: before, after: after)
    }

    /// Reads which branch/commit each side is on (the other Mac's via a tiny read-only rsync of
    /// .git/HEAD and refs, through its guard). Only used to warn; never blocks a sync.
    private func checkHeads(jobID: UUID, pair: SyncPair, remote: RemoteSettings) {
        let localHead = GitHead.read(repo: pair.localPath)
        Task {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("macsync-head-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            let r = try? await ProcessRunner().run(
                executable: RsyncCommand.rsyncPath,
                arguments: RsyncCommand.gitHeadFetchArguments(remotePath: pair.remotePath, remote: remote, into: tmp.path))
            let remoteHead = (r?.succeeded ?? false) ? GitHead.read(gitDir: tmp.path) : nil
            guard self.job?.id == jobID else { return }
            self.job?.localHead = localHead
            self.job?.remoteHead = remoteHead
            self.job?.headsChecked = true
        }
    }

    static let approvalTimeout: TimeInterval = 120
    static let approvalPollInterval: UInt64 = 5_000_000_000

    /// Re-checks every 5 s (for up to 2 minutes) whether the other Mac has allowed the folder,
    /// then starts the preview again automatically.
    private func waitForApproval(jobID: UUID, pair: SyncPair, direction: SyncDirection) {
        let remote = self.remote
        Task {
            let start = Date()
            while Date().timeIntervalSince(start) < Self.approvalTimeout {
                try? await Task.sleep(nanoseconds: Self.approvalPollInterval)
                guard let job = self.job, job.id == jobID, case .waitingForApproval = job.phase else { return }
                let c = try? await ProcessRunner().run(
                    executable: RsyncCommand.sshPath,
                    arguments: RsyncCommand.checkFolderArguments(remotePath: pair.remotePath, remote: remote))
                guard let job = self.job, job.id == jobID, case .waitingForApproval = job.phase else { return }
                if let c, FolderCheck.classify(c) == .allowed {
                    self.job = nil
                    startPreview(pair: pair, direction: direction)
                    return
                }
            }
            guard let job = self.job, job.id == jobID, case .waitingForApproval = job.phase else { return }
            let host = job.remote.host
            self.job?.phase = .finished(success: false, message:
                "\(host) hasn't approved \(pair.remotePath) yet. On \(host), click Allow in macsync's prompt "
                + "(or add it under Settings › Allowed folders), then try again.")
        }
    }

    /// "Try again" while waiting for approval.
    func retryAfterApproval() {
        guard let job, case .waitingForApproval = job.phase else { return }
        let pair = job.pair, direction = job.direction
        self.job = nil
        startPreview(pair: pair, direction: direction)
    }

    /// Step 2: the real sync, after the user confirmed the preview.
    func confirmSync() {
        guard let job, case .previewReady(let fullPreview) = job.phase else { return }
        let preview = Self.effective(fullPreview, skipping: job.skipped)
        guard !(job.allowDelete && preview.isLargeDeletion && !job.largeDeletionAcknowledged) else { return }
        let jobID = job.id
        let expected = preview.expectedLineCount(includeDeletes: job.allowDelete)
        remember(job.pair)
        self.job?.phase = .syncing(done: 0, expected: expected, bytesDone: 0, bytesTotal: preview.bytesToCopy, preview: preview)

        let args = RsyncCommand.arguments(pair: job.pair, remote: job.remote, direction: job.direction, dryRun: false,
                                          delete: job.allowDelete, git: job.git, skip: job.skipped.sorted())
        appendLog("\n$ " + RsyncCommand.displayString(executable: RsyncCommand.rsyncPath, arguments: args) + "\n", jobID: jobID)

        let runner = ProcessRunner()
        self.runner = runner
        Task {
            do {
                let result = try await runner.run(executable: RsyncCommand.rsyncPath, arguments: args) { line in
                    guard let change = RsyncParser.parseLine(line, withSizes: true) else { return }
                    let bytes = (change.kind == .created || change.kind == .updated) && !change.isDirectory ? (change.size ?? 0) : 0
                    Task { @MainActor in self.bumpProgress(jobID: jobID, bytes: bytes) }
                }
                guard self.job?.id == jobID else { return }
                appendLog(result.stdout + result.stderr, jobID: jobID)
                noteConnection(result)
                if result.wasCancelled {
                    self.job?.phase = .finished(success: false, message: "Cancelled. Some files may already have been copied.")
                } else if result.succeeded {
                    let done = RsyncParser.parse(result.stdout, withSizes: true)
                    let msg = "Done: \(done.count(.created)) new, \(done.count(.updated)) changed, \(done.count(.deleted)) deleted "
                        + "(\(ByteText.string(done.bytesToCopy)) copied)."
                    self.job?.phase = .finished(success: true, message: msg)
                } else {
                    // Build the message first: reading self.job inside `self.job?.phase = …` overlaps
                    // the write access and traps (Swift exclusivity violation).
                    let message = Self.describeFailure(result, host: self.job?.remote.host ?? "", remotePath: self.job?.pair.remotePath ?? "")
                    self.job?.phase = .finished(success: false, message: message)
                }
            } catch {
                guard self.job?.id == jobID else { return }
                self.job?.phase = .finished(success: false, message: error.localizedDescription)
            }
        }
    }

    // MARK: Permission requests from the other Mac (this Mac is the receiving side)

    let permissionRequests = PermissionRequests()
    private var answeredRequests = Set<String>()
    private var presentingRequest = false
    private var requestTimer: Timer?

    /// Checks ~/.macsync/requests.tsv every 3 s and asks about new requests.
    func startWatchingRequests() {
        guard requestTimer == nil else { return }
        requestTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkRequests() }
        }
        checkRequests()
    }

    private func checkRequests() {
        guard !presentingRequest else { return }
        let pending = permissionRequests.load().filter { !answeredRequests.contains($0.path) }
        guard let next = pending.last else { return }   // newest first
        presentingRequest = true
        RequestPrompt.notify(next)
        let answer = RequestPrompt.ask(next, parents: permissionRequests.parentChoices(for: next.path, allowList: allowList))
        apply(answer, to: next)
        presentingRequest = false
    }

    private func apply(_ answer: RequestPrompt.Answer, to request: PermissionRequest) {
        switch answer {
        case .later:
            answeredRequests.insert(request.path)        // don't ask again this session
            return
        case .deny:
            break
        case .allow(let folder, let create):
            if create {
                do {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                } catch {
                    allowListError = "Couldn't create \(folder): \(error.localizedDescription)"
                    return
                }
            }
            addAllowedFolder(folder)
        }
        answeredRequests.insert(request.path)
        permissionRequests.remove(request.path)
    }

    func cancel() {
        runner?.cancel()
        guard let job else { return }
        switch job.phase {
        case .previewReady, .waitingForApproval: self.job = nil
        default: break
        }
    }

    func dismissJob() {
        guard !isBusy else { return }
        job = nil
    }

    /// Updates the green/red dot from an rsync run: reaching the other Mac's guard counts as connected.
    private func noteConnection(_ result: ProcessResult) {
        guard !result.wasCancelled else { return }
        lastConnectionOK = result.succeeded || result.stderr.contains("macsync-guard:")
    }

    func phaseText(_ phase: SyncPhase) -> String {
        switch phase {
        case .idle: ""
        case .previewing: "checking…"
        case .previewReady: "review changes"
        case .syncing(let done, let expected, let bytesDone, let bytesTotal, _):
            bytesTotal > 0
                ? "syncing \(ByteText.string(min(bytesDone, bytesTotal))) of \(ByteText.string(bytesTotal))"
                : "syncing \(done)/\(max(expected, done))"
        case .finished(let ok, _): ok ? "done" : "failed"
        case .waitingForApproval: "waiting for approval"
        }
    }

    private func bumpProgress(jobID: UUID, bytes: Int64) {
        guard let job, job.id == jobID,
              case .syncing(let done, let expected, let bytesDone, let bytesTotal, let preview) = job.phase else { return }
        self.job?.phase = .syncing(done: done + 1, expected: expected, bytesDone: bytesDone + bytes,
                                   bytesTotal: bytesTotal, preview: preview)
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
            return "macsync's SSH key (\(abbreviateTilde(RsyncCommand.keyPath))) doesn't exist yet. "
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
        if lower.contains("macsync-guard: refused"), lower.contains("isn't connected") {
            msg += "\n\nThat drive isn't plugged in to \(host.isEmpty ? "the other Mac" : host). Connect it there and try again."
        } else if lower.contains("macsync-guard: refused") {
            msg += "\n\n\(host.isEmpty ? "The other Mac" : host) hasn't allowed \(remotePath). On that Mac, open macsync › Settings › "
                + "Allowed folders and add it (or run `scripts/setup-ssh.sh allow <folder>` there)."
        } else if lower.contains("permission denied") {
            msg += "\n\nThe other Mac rejected macsync's key. If this Mac's key has a passphrase, it may be locked: in Terminal run\n"
                + "  \(KeyDiagnostics.unlockCommand)\n"
                + "Otherwise the other Mac doesn't have this Mac's key yet (README › Security setup). Use “Test connection” in Settings for details."
        } else if lower.contains("connection refused")
            || lower.contains("could not resolve") || lower.contains("timed out") || lower.contains("host key") {
            msg += "\n\nCheck that the other Mac is awake with Remote Login on, and that this Mac's macsync key is installed there "
                + "(README › Security setup). Use “Test connection” in Settings."
        }
        return msg
    }
}

func abbreviateTilde(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
