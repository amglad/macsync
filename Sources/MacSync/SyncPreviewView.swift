import SwiftUI
import MacSyncCore

/// Dry-run preview → confirm → progress → result.
struct SyncPreviewView: View {
    @Environment(AppModel.self) private var model
    @State private var showMetadata = false
    @State private var showLog = false
    @State private var selected: RsyncChange.ID?

    var body: some View {
        if let job = model.job {
            VStack(alignment: .leading, spacing: 12) {
                header(job)
                Divider()
                content(job)
                Divider()
                footer(job)
            }
            .padding(16)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.largeTitle).foregroundStyle(.secondary)
                Text("Nothing in progress.")
                    .foregroundStyle(.secondary)
                Button("Close") { model.dismissJob() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Header

    private func header(_ job: SyncJob) -> some View {
        let (from, to) = endpoints(job)
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(job.direction.title): \(job.pair.displayName)").font(.title2.weight(.semibold))
            Text(job.direction.arrowDescription).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                GridRow {
                    Text("From").foregroundStyle(.secondary)
                    Text(from).textSelection(.enabled)
                }
                GridRow {
                    Text("To").foregroundStyle(.secondary)
                    Text(to).textSelection(.enabled).bold()
                }
            }
            .font(.callout)
        }
    }

    private func endpoints(_ job: SyncJob) -> (String, String) {
        let local = abbreviate(job.pair.localPath)
        let remote = "\(job.remote.destination):\(job.pair.remotePath)"
        return job.direction == .push ? (local, remote) : (remote, local)
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ job: SyncJob) -> some View {
        switch job.phase {
        case .idle:
            Spacer()
        case .previewing:
            centered {
                ProgressView()
                Text("Checking what would change (dry run)…").foregroundStyle(.secondary)
            }
        case .previewReady(let preview):
            previewList(preview, job: job)
        case .syncing(let done, let expected, let bytesDone, let bytesTotal, _):
            centered {
                if bytesTotal > 0 {
                    ProgressView(value: Double(min(bytesDone, bytesTotal)), total: Double(bytesTotal))
                        .frame(maxWidth: 360)
                    Text("Syncing… \(ByteText.string(min(bytesDone, bytesTotal))) of \(ByteText.string(bytesTotal))")
                        .foregroundStyle(.secondary)
                    Text("\(done) of \(max(expected, done)) items").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView(value: Double(min(done, max(expected, 1))), total: Double(max(expected, 1)))
                        .frame(maxWidth: 360)
                    Text("Syncing… \(done) of \(max(expected, done)) items").foregroundStyle(.secondary)
                }
            }
        case .waitingForApproval(let path, _):
            centered {
                ProgressView()
                Text("Waiting for approval on \(job.remote.host)…").font(.headline)
                Text("\(job.remote.host) hasn't allowed \(path) yet, so macsync there is asking for permission. "
                     + "On \(job.remote.host), click Allow in the macsync prompt. This continues automatically once it's allowed "
                     + "(checked every few seconds for 2 minutes).")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 440)
                Text("If macsync isn't running on \(job.remote.host), open it there first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .finished(let ok, let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(ok ? "Sync complete" : "Sync did not complete",
                      systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(ok ? .green : .orange)
                ScrollView {
                    Text(message)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                logDisclosure(job)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func previewList(_ full: RsyncPreview, job: SyncJob) -> some View {
        // Counts, sizes and checks ignore skipped files; the list still shows them (unticked).
        let preview = AppModel.effective(full, skipping: job.skipped)
        let deletes = preview.count(.deleted)
        return VStack(alignment: .leading, spacing: 8) {
            if job.git != nil { gitSummary(preview, job: job) }
            HStack(spacing: 14) {
                countBadge("New", preview.count(.created), .green)
                countBadge("Changed", preview.count(.updated), .blue)
                countBadge("Deleted", job.allowDelete ? deletes : 0, .red)
                if preview.count(.metadata) > 0 {
                    countBadge("Attributes only", preview.count(.metadata), .secondary)
                }
            }

            sizeSummary(preview, job: job)

            if job.allowDelete, preview.isLargeDeletion {
                largeDeletionWarning(preview, job: job)
            }

            if deletes > 0 {
                @Bindable var model = model
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(isOn: Binding(
                        get: { model.job?.allowDelete ?? true },
                        set: { model.job?.allowDelete = $0 }
                    )) {
                        Text("Delete \(deletes) item\(deletes == 1 ? "" : "s") on the target that aren't in the source")
                            .foregroundStyle(job.allowDelete ? .red : .primary)
                    }
                    if !job.allowDelete {
                        Text("Deletions are off: extra files on the target will be left alone.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if preview.isEmpty {
                centered {
                    Image(systemName: "checkmark.seal").font(.largeTitle).foregroundStyle(.green)
                    Text("Already in sync — nothing to copy.").foregroundStyle(.secondary)
                }
            } else {
                HSplitView {
                    // ↑/↓ move through files; the diff on the right follows the selection.
                    List(selection: $selected) {
                        if job.allowDelete, full.count(.deleted) > 0 {
                            section(.deleted, full, color: .red, job: job)
                        }
                        section(.created, full, color: .green, job: job)
                        section(.updated, full, color: .blue, job: job)
                        if showMetadata {
                            section(.metadata, full, color: .secondary, job: job)
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                    .font(CodeFont.font(size: 12))
                    .frame(minWidth: 300, idealWidth: 360)

                    DiffPanel(change: full.changes.first { $0.id == selected }, job: job)
                        .environment(model)
                }
                .frame(minHeight: 260)
                .onAppear {
                    // Start on the first changed file so its diff is showing straight away.
                    if selected == nil {
                        selected = full.changes.first { !$0.isDirectory && $0.kind != .metadata && (job.allowDelete || $0.kind != .deleted) }?.id
                    }
                }
                if !job.skipped.isEmpty {
                    Text("\(job.skipped.count) file\(job.skipped.count == 1 ? "" : "s") skipped: left as they are on both Macs.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if preview.count(.metadata) > 0 {
                    Toggle("Show attribute-only changes (timestamps/permissions)", isOn: $showMetadata)
                        .font(.caption)
                }
            }
            logDisclosure(job)
        }
    }

    /// Git mode: what's being compared, and whether both sides are on the same commit.
    private func gitSummary(_ preview: RsyncPreview, job: SyncJob) -> some View {
        let files = preview.changes.filter { $0.kind != .metadata && !$0.isDirectory }.count
        let other = job.remote.host
        return VStack(alignment: .leading, spacing: 4) {
            Label("\(files) changed file\(files == 1 ? "" : "s") (git mode: .git and ignored files skipped)",
                  systemImage: "arrow.triangle.branch")
                .font(.callout.weight(.medium))
            if !job.headsChecked {
                Text("Checking which commit each Mac is on…").font(.caption).foregroundStyle(.secondary)
            } else if let l = job.localHead, let r = job.remoteHead {
                if l == r {
                    Label("Both on \(l.description) ✓", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                } else {
                    Label("\(other) is on \(r.description), this Mac is on \(l.description). Commit, push and pull in git "
                          + "first so only your uncommitted changes move; otherwise committed differences show up here too.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Couldn't read the commit on \(job.remoteHead == nil ? other : "this Mac").")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func sizeSummary(_ preview: RsyncPreview, job: SyncJob) -> some View {
        var parts = ["\(ByteText.string(preview.bytesToCopy)) to copy"]
        if job.allowDelete, preview.count(.deleted) > 0 {
            if let del = preview.bytesToDelete {
                parts.append("\(ByteText.string(del)) to delete")
            } else {
                parts.append("\(preview.deletedFileCount) files to delete")
            }
        }
        return Text(parts.joined(separator: " · "))
            .font(.callout.weight(.medium))
    }

    private func largeDeletionWarning(_ preview: RsyncPreview, job: SyncJob) -> some View {
        let n = preview.count(.deleted)
        let target = job.direction == .push ? "\(job.remote.host)" : "this Mac"
        return VStack(alignment: .leading, spacing: 6) {
            Label("Large deletion: \(n) items will be deleted on \(target)", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            Text("That's a lot. If the source folder is incomplete or the wrong one (e.g. a drive or library that isn't fully there), "
                 + "this would wipe files on the target. Check the Deleted list below, or untick deletion to only copy.")
                .font(.caption)
            Toggle(isOn: Binding(
                get: { model.job?.largeDeletionAcknowledged ?? false },
                set: { model.job?.largeDeletionAcknowledged = $0 }
            )) {
                Text("I understand \(n) items will be deleted").bold()
            }
        }
        .padding(10)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func section(_ kind: RsyncChange.Kind, _ preview: RsyncPreview, color: Color, job: SyncJob) -> some View {
        let items = preview.changes(kind)
        if !items.isEmpty {
            Section("\(kind.title) (\(items.count))") {
                ForEach(items) { change in
                    let skipped = job.skipped.contains(change.path)
                    HStack(spacing: 6) {
                        if !change.isDirectory && kind != .metadata {
                            Toggle("", isOn: Binding(
                                get: { !job.skipped.contains(change.path) },
                                set: { model.setSkipped(change.path, !$0) }))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .help(skipped ? "Skipped: won't be synced" : "Untick to leave this file out of the sync")
                        }
                        Image(systemName: icon(kind)).foregroundStyle(skipped ? Color.secondary : color)
                        Text(change.path).lineLimit(1).truncationMode(.middle)
                            .strikethrough(skipped)
                            .foregroundStyle(skipped ? .secondary : .primary)
                        Spacer()
                        if let size = change.size, !change.isDirectory {
                            Text(DiffSupport.isTextName(change.path) ? ByteText.string(size) : "binary · \(ByteText.string(size))")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(change.id)
                }
            }
        }
    }

    private func icon(_ kind: RsyncChange.Kind) -> String {
        switch kind {
        case .created: "plus.circle.fill"
        case .updated: "pencil.circle.fill"
        case .deleted: "minus.circle.fill"
        case .metadata: "clock"
        }
    }

    private func countBadge(_ title: String, _ count: Int, _ color: Color) -> some View {
        VStack(alignment: .leading) {
            Text("\(count)").font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(count > 0 ? color : .secondary)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func logDisclosure(_ job: SyncJob) -> some View {
        DisclosureGroup("rsync output", isExpanded: $showLog) {
            ScrollView {
                Text(job.log.isEmpty ? "(none)" : job.log)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 140)
        }
        .font(.caption)
    }

    private func centered<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 10) { c() }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Footer

    @ViewBuilder
    private func footer(_ job: SyncJob) -> some View {
        HStack {
            switch job.phase {
            case .previewing, .syncing:
                Spacer()
                Button("Cancel", role: .cancel) { model.cancel() }
            case .previewReady(let full):
                let preview = AppModel.effective(full, skipping: job.skipped)
                Text("The target folder will be made to match the source.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) {
                    model.cancel()
                }
                .keyboardShortcut(.cancelAction)
                Button(job.direction == .push ? "Push Now" : "Pull Now") { model.confirmSync() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.expectedLineCount(includeDeletes: job.allowDelete) == 0
                              || (job.allowDelete && preview.isLargeDeletion && !job.largeDeletionAcknowledged))
            case .waitingForApproval:
                Spacer()
                Button("Cancel", role: .cancel) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Try again") { model.retryAfterApproval() }
                    .keyboardShortcut(.defaultAction)
            case .finished, .idle:
                Spacer()
                Button("Close") {
                    model.dismissJob()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
