import SwiftUI
import MacSyncCore

/// The popover shown from the menu bar icon.
struct MenuContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("MacSync").font(.headline)
                Spacer()
                Text(model.remote.destination)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let job = model.job {
                currentJobBanner(job)
            }

            if model.pairs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No folders yet.").foregroundStyle(.secondary)
                    Button("Add a folder pair…") { openWindow.activating(WindowID.settings) }
                }
                .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.pairs) { pair in
                            PairRow(pair: pair)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }

            if let err = model.storeError {
                Text(err).font(.caption).foregroundStyle(.red)
            }

            Divider()
            HStack {
                Button("Settings…") { openWindow.activating(WindowID.settings) }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 380)
    }

    @ViewBuilder
    private func currentJobBanner(_ job: SyncJob) -> some View {
        Button {
            openWindow.activating(WindowID.preview)
        } label: {
            HStack {
                switch job.phase {
                case .previewing, .syncing:
                    ProgressView().controlSize(.small)
                case .previewReady:
                    Image(systemName: "eye")
                case .finished(let ok, _):
                    Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(ok ? .green : .orange)
                case .idle:
                    EmptyView()
                }
                Text("\(job.direction.title) “\(job.pair.displayName)”: \(phaseText(job.phase))")
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func phaseText(_ phase: SyncPhase) -> String {
        switch phase {
        case .idle: ""
        case .previewing: "checking…"
        case .previewReady: "review changes"
        case .syncing(let done, let expected, _): "syncing \(done)/\(max(expected, done))"
        case .finished(let ok, _): ok ? "done" : "failed"
        }
    }
}

struct PairRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let pair: SyncPair

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(pair.displayName).font(.body.weight(.semibold))
            VStack(alignment: .leading, spacing: 1) {
                Label(abbreviate(pair.localPath), systemImage: "desktopcomputer")
                Label(pair.remotePath, systemImage: "network")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)

            HStack {
                Button {
                    start(.push)
                } label: {
                    Label("Push (this Mac → other)", systemImage: "arrow.up.circle")
                }
                Button {
                    start(.pull)
                } label: {
                    Label("Pull (other → this Mac)", systemImage: "arrow.down.circle")
                }
            }
            .controlSize(.small)
            .disabled(model.isBusy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
    }

    private func start(_ direction: SyncDirection) {
        model.startPreview(pair: pair, direction: direction)
        openWindow.activating(WindowID.preview)
    }
}

func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
