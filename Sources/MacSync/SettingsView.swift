import SwiftUI
import AppKit
import MacSyncCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var choosingAllowedFolder = false
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginItemError: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                TextField("Host", text: $model.remoteHost, prompt: Text("other-mac.local"))
                TextField("User", text: $model.remoteUser, prompt: Text(NSUserName()))
                LabeledContent("macsync key") {
                    Text(RsyncCommand.keyExists ? abbreviateTilde(RsyncCommand.keyPath) : "Not set up yet")
                        .foregroundStyle(RsyncCommand.keyExists ? Color.secondary : Color.orange)
                }
                HStack(alignment: .top) {
                    Button("Test connection") { model.testConnection() }
                        .disabled(model.connection == .testing)
                    ConnectionReportView()
                }
            } header: {
                Text("Other Mac")
            } footer: {
                Text("Host is the other Mac's name, e.g. iron.local (System Settings › General › Sharing › Local hostname). macsync only uses its own key and never passwords. Test connection checks that the key is locked down to rsync on the other Mac, and whether the menu's “Folder on the other Mac” is allowed there.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if model.allowedFolders.isEmpty {
                    Text("None yet. The other Mac can't push to or pull from any folder on this Mac.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.allowedFolders, id: \.self) { folder in
                    HStack {
                        Image(systemName: "lock.open").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(abbreviate(folder)).lineLimit(1).truncationMode(.middle)
                            Text("Includes all subfolders").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { model.removeAllowedFolder(folder) }
                    }
                }
                if let err = model.allowListError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
                Button("Add folder…") { choosingAllowedFolder = true }
            } header: {
                Text("Allowed folders on this Mac")
            } footer: {
                Text("The other Mac can push to or pull from these folders (and anything inside them), and nothing else. "
                     + "Enforced by the rsync-only guard on this Mac (\(abbreviate(model.allowList.fileURL.path))).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Open macsync at login", isOn: Binding(
                    get: { openAtLogin },
                    set: { on in
                        do { try LoginItem.set(on); loginItemError = nil } catch { loginItemError = error.localizedDescription }
                        openAtLogin = LoginItem.isEnabled
                    }))
                if let loginItemError { Text(loginItemError).font(.caption).foregroundStyle(.red) }
            } footer: {
                Text("macsync needs to be running on this Mac to ask you when the other Mac requests a folder that isn't allowed yet. It stays in the menu bar.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Always excluded") {
                Text(RsyncCommand.defaultExcludes.joined(separator: "   "))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(".git, .env and other untracked files ARE synced, so uncommitted work comes along.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshAllowList() }
        .fileImporter(isPresented: $choosingAllowedFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.addAllowedFolder(url.path) }
        }
    }
}

/// Result of “Test connection”, shared by Settings and the main window's popover.
struct ConnectionReportView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            connectionStatus
            remoteFolderStatus
        }
    }

    @ViewBuilder
    private var remoteFolderStatus: some View {
        let path = model.remotePath.trimmingCharacters(in: .whitespaces)
        switch model.remoteFolderCheck {
        case .none:
            EmptyView()
        case .allowed?:
            Label("\(model.remoteHost) allows \(path)", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .notAllowed(let reason)?:
            VStack(alignment: .leading, spacing: 2) {
                Label("\(model.remoteHost) hasn't allowed \(path)", systemImage: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text("On that Mac, open macsync › Settings › Allowed folders and add it. (\(reason))")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        case .unknown(let msg)?:
            Label("Couldn't check \(path): \(msg)", systemImage: "questionmark.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        switch model.connection {
        case .unknown:
            EmptyView()
        case .testing:
            ProgressView().controlSize(.small)
        case .noKey:
            VStack(alignment: .leading, spacing: 4) {
                Label("No macsync key on this Mac yet", systemImage: "key.slash").foregroundStyle(.orange)
                Text("In Terminal, run `scripts/setup-ssh.sh client` from the macsync folder, then install the printed key on the other Mac (README › Security setup).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .result(.lockedDown):
            VStack(alignment: .leading, spacing: 2) {
                Label("Connected. Locked down: rsync only ✓", systemImage: "lock.shield.fill").foregroundStyle(.green)
                Text("The other Mac accepted macsync's key and refused to run anything except rsync on allowed folders.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .result(.fullShell(let output)):
            VStack(alignment: .leading, spacing: 4) {
                Label("Warning: this key has FULL shell access on the other Mac", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text("It ran a command (`id` → \(output.prefix(80))). The key isn't restricted to rsync. On the other Mac, run "
                     + "`scripts/setup-ssh.sh server` with this Mac's public key so its authorized_keys entry uses the rsync-only guard, "
                     + "and remove any other line for this key.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .result(.keyNotAccepted(let msg)):
            VStack(alignment: .leading, spacing: 4) {
                Label("The other Mac didn't accept macsync's key", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                Text(msg).font(.caption.monospaced()).textSelection(.enabled)
                if let diag = model.keyDiagnostics, diag.probablyLocked {
                    Text("Most likely cause: this Mac's macsync key has a passphrase and is locked, so macsync can't use it. "
                         + "In Terminal, run this once and type the key's passphrase (it's saved in your keychain):")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(KeyDiagnostics.unlockCommand)
                        .font(.caption.monospaced()).textSelection(.enabled)
                } else {
                    Text("The key is unlocked, so most likely the other Mac doesn't have this Mac's key yet. On the other Mac, run "
                         + "`scripts/setup-ssh.sh server '<this Mac's public key>'` (print it with `cat ~/.ssh/macsync_ed25519.pub`). "
                         + "If the key has a passphrase, also make sure it's unlocked: `\(KeyDiagnostics.unlockCommand)`.")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    if let fp = model.keyDiagnostics?.fingerprint {
                        Text("This Mac's key: \(fp)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        case .result(.unreachable(let msg)):
            VStack(alignment: .leading, spacing: 4) {
                Label("Couldn't reach the other Mac", systemImage: "wifi.exclamationmark").foregroundStyle(.red)
                Text(msg).font(.caption.monospaced()).textSelection(.enabled)
                Text("Check the host name, that the other Mac is awake, and that System Settings › General › Sharing › Remote Login is on there.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
