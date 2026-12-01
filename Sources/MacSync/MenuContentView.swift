import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MacSyncCore

/// The panel shown from the menu bar icon: pick two folders, then Push or Pull once.
/// Sized to its content, with no scrolling.
struct MenuContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            header

            if let job = model.job {
                currentJobBanner(job)
            }

            // This Mac
            VStack(alignment: .leading, spacing: 4) {
                Label("Folder on this Mac", systemImage: "desktopcomputer").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("Choose or drop a folder", text: $model.localPath)
                        .textFieldStyle(.roundedBorder)
                        .dropDestination(for: URL.self) { urls, _ in
                            guard let url = urls.first, url.hasDirectoryPath else { return false }
                            setLocal(url)
                            return true
                        }
                    Button("Choose…", action: chooseLocalFolder)
                }
            }

            // Other Mac
            VStack(alignment: .leading, spacing: 4) {
                Label("Folder on \(otherMacName)", systemImage: "network").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("~/Projects/something", text: $model.remotePath)
                        .textFieldStyle(.roundedBorder)
                    Menu {
                        if model.recentRemotePaths.isEmpty {
                            Text("No recent folders yet")
                        }
                        ForEach(model.recentRemotePaths, id: \.self) { path in
                            Button(path) { model.remotePath = path }
                        }
                        Divider()
                        Button("Same path as this Mac's folder") {
                            model.remotePath = abbreviate(model.localPath)
                        }
                        .disabled(model.localPath.isEmpty)
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Recent folders on the other Mac")
                }
            }

            // Actions
            HStack(spacing: 8) {
                Button { run(.push) } label: {
                    Label("Push  this Mac → other", systemImage: "arrow.up.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                Button { run(.pull) } label: {
                    Label("Pull  other → this Mac", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
            }
            .controlSize(.large)
            .disabled(!canSync)

            Text("You'll see a preview of every change before anything is copied or deleted.")
                .font(.caption2).foregroundStyle(.secondary)

            if !model.recents.isEmpty {
                recentList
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
        .padding(14)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack {
            Text("MacSync").font(.headline)
            Spacer()
            if model.remoteHost.isEmpty {
                Button("Set other Mac…") { openWindow.activating(WindowID.settings) }
                    .buttonStyle(.link).font(.caption)
            } else {
                Text(model.remote.destination)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private var otherMacName: String {
        model.remoteHost.isEmpty ? "the other Mac" : model.remoteHost
    }

    private var canSync: Bool {
        !model.isBusy
            && !model.remoteHost.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.localPath.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.remotePath.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var recentList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Recent").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { model.clearRecents() }
                    .buttonStyle(.link).font(.caption)
            }
            ForEach(model.recents) { pair in
                HStack(spacing: 6) {
                    Button {
                        model.useRecent(pair)
                    } label: {
                        HStack(spacing: 4) {
                            Text(pair.displayName).fontWeight(.medium)
                            Text("\(abbreviate(pair.localPath)) ⇄ \(pair.remotePath)")
                                .foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Fill in these folders")
                    Button { model.removeRecent(pair) } label: {
                        Image(systemName: "xmark").font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help("Forget this one")
                }
                .font(.caption)
            }
        }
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

    private func run(_ direction: SyncDirection) {
        model.start(direction)
        openWindow.activating(WindowID.preview)
    }

    private func setLocal(_ url: URL) {
        model.localPath = url.path
        if model.remotePath.trimmingCharacters(in: .whitespaces).isEmpty {
            model.remotePath = abbreviate(url.path) // suggest the same place on the other Mac
        }
    }

    private func chooseLocalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder on this Mac to push from or pull into"
        let current = (model.localPath as NSString).expandingTildeInPath
        if !current.isEmpty { panel.directoryURL = URL(fileURLWithPath: current) }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setLocal(url)
    }
}

func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
