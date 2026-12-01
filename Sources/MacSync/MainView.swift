import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MacSyncCore

/// The main window: pick two folders, then Push or Pull once. The preview, confirmation,
/// progress and result appear as a sheet on this window.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var choosingFolder = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            header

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
                    Button("Choose…") { choosingFolder = true }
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
                Text("MacSync lives in the menu bar; closing this window doesn't quit it.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        // Folder picker attached to this window, so nothing else closes.
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { setLocal(url) }
        }
        .sheet(isPresented: Binding(
            get: { model.job != nil },
            set: { if !$0 { model.dismissJob() } }
        )) {
            SyncPreviewView()
                .environment(model)
                .frame(minWidth: 640, idealWidth: 700, minHeight: 560, idealHeight: 640)
                .interactiveDismissDisabled(model.isBusy)
        }
    }

    private var header: some View {
        HStack {
            Text("MacSync").font(.title2.weight(.semibold))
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

    private func run(_ direction: SyncDirection) {
        model.start(direction)
    }

    private func setLocal(_ url: URL) {
        model.localPath = url.path
        if model.remotePath.trimmingCharacters(in: .whitespaces).isEmpty {
            model.remotePath = abbreviate(url.path) // suggest the same place on the other Mac
        }
    }
}

func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
