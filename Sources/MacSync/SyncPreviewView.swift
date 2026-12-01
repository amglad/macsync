import SwiftUI
import MacSyncCore

/// Dry-run preview → confirm → progress → result.
struct SyncPreviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var showMetadata = false
    @State private var showLog = false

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
                Text("Nothing in progress. Choose Push or Pull from the menu bar.")
                    .foregroundStyle(.secondary)
                Button("Close") { dismissWindow(id: WindowID.preview) }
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
        case .syncing(let done, let expected, _):
            centered {
                ProgressView(value: Double(min(done, max(expected, 1))), total: Double(max(expected, 1)))
                    .frame(maxWidth: 360)
                Text("Syncing… \(done) of \(max(expected, done)) items").foregroundStyle(.secondary)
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

    private func previewList(_ preview: RsyncPreview, job: SyncJob) -> some View {
        let deletes = preview.count(.deleted)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                countBadge("New", preview.count(.created), .green)
                countBadge("Changed", preview.count(.updated), .blue)
                countBadge("Deleted", job.allowDelete ? deletes : 0, .red)
                if preview.count(.metadata) > 0 {
                    countBadge("Attributes only", preview.count(.metadata), .secondary)
                }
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
                List {
                    if job.allowDelete, deletes > 0 {
                        section(.deleted, preview, color: .red)
                    }
                    section(.created, preview, color: .green)
                    section(.updated, preview, color: .blue)
                    if showMetadata {
                        section(.metadata, preview, color: .secondary)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .font(.system(.callout, design: .monospaced))
                if preview.count(.metadata) > 0 {
                    Toggle("Show attribute-only changes (timestamps/permissions)", isOn: $showMetadata)
                        .font(.caption)
                }
            }
            logDisclosure(job)
        }
    }

    @ViewBuilder
    private func section(_ kind: RsyncChange.Kind, _ preview: RsyncPreview, color: Color) -> some View {
        let items = preview.changes(kind)
        if !items.isEmpty {
            Section("\(kind.title) (\(items.count))") {
                ForEach(items) { change in
                    HStack(spacing: 6) {
                        Image(systemName: icon(kind)).foregroundStyle(color)
                        Text(change.path).lineLimit(1).truncationMode(.middle)
                    }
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
            case .previewReady(let preview):
                Text("The target folder will be made to match the source.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) {
                    model.cancel()
                    dismissWindow(id: WindowID.preview)
                }
                .keyboardShortcut(.cancelAction)
                Button(job.direction == .push ? "Push Now" : "Pull Now") { model.confirmSync() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.expectedLineCount(includeDeletes: job.allowDelete) == 0)
            case .finished, .idle:
                Spacer()
                Button("Close") {
                    model.dismissJob()
                    dismissWindow(id: WindowID.preview)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
