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
    @State private var showingTestResult = false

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

            if model.localIsRepo {
                @Bindable var model = model
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Sync", selection: $model.useGitMode) {
                        Text("Git changes only").tag(true)
                        Text("Whole folder").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(model.useGitMode
                         ? "Git repo: syncs your working files only, compared by content. Skips .git and anything in .gitignore."
                         : "Everything in the folder, including .git and build output.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            // Actions
            HStack(spacing: 8) {
                Button { run(.push) } label: {
                    actionLabel("Push", detail: "This Mac → \(otherMacShortName)", icon: "arrow.up.circle.fill")
                }
                Button { run(.pull) } label: {
                    actionLabel("Pull", detail: "\(otherMacShortName) → This Mac", icon: "arrow.down.circle.fill")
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
                Spacer()
                Button("Settings…") { openWindow.activating(WindowID.settings) }
                Button("Quit") { NSApp.terminate(nil) }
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
                .frame(minWidth: 900, idealWidth: 1100, minHeight: 620, idealHeight: 760)
                .interactiveDismissDisabled(model.isBusy)
        }
    }

    private var header: some View {
        HStack {
            Text("macsync").font(.title2.weight(.semibold))
            Spacer()
            if model.remoteHost.isEmpty {
                Button("Set other Mac…") { openWindow.activating(WindowID.settings) }
                    .buttonStyle(.link).font(.caption)
            } else {
                // The Mac that Push/Pull talk to. There's no standing connection; each sync connects fresh.
                HStack(spacing: 5) {
                    if let ok = model.lastConnectionOK {
                        Circle().fill(ok ? Color.green : Color.red).frame(width: 7, height: 7)
                    }
                    Text("Syncing with: \(model.remoteHost)").foregroundStyle(.secondary)
                }
                .font(.caption)
                .lineLimit(1).truncationMode(.middle)
                .help("Pushes and pulls go to \(model.remote.destination). "
                      + (model.lastConnectionOK == nil ? "Not tested yet this session."
                         : model.lastConnectionOK! ? "Last connection worked." : "Last connection attempt failed.")
                      + " Change it in Settings.")
                Button {
                    model.testConnection()
                    showingTestResult = true
                } label: {
                    if model.connection == .testing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("Test connection")
                    }
                }
                .controlSize(.small)
                .help("Test the connection to \(model.remote.destination)")
                .popover(isPresented: $showingTestResult, arrowEdge: .bottom) {
                    ConnectionReportView()
                        .environment(model)
                        .padding(14)
                        .frame(width: 380, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// "hood" for "hood.local", for compact button labels.
    private var otherMacShortName: String {
        let h = model.remoteHost.trimmingCharacters(in: .whitespaces)
        if h.isEmpty { return "other Mac" }
        return h.hasSuffix(".local") ? String(h.dropLast(".local".count)) : h
    }

    private func actionLabel(_ title: String, detail: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title2)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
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
