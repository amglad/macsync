import SwiftUI
import AppKit
import MacSyncCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: SyncPair?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                TextField("Host", text: $model.remoteHost, prompt: Text("mac-mini.local"))
                TextField("User", text: $model.remoteUser, prompt: Text(NSUserName()))
                LabeledContent("MacSync key") {
                    Text(RsyncCommand.keyExists ? abbreviateTilde(RsyncCommand.keyPath) : "Not set up yet")
                        .foregroundStyle(RsyncCommand.keyExists ? Color.secondary : Color.orange)
                }
                HStack(alignment: .top) {
                    Button("Test connection") { model.testConnection() }
                        .disabled(model.connection == .testing)
                    connectionStatus
                }
            } header: {
                Text("Other Mac")
            } footer: {
                Text("MacSync only uses its own key and never passwords. Test connection also checks that the key is locked down to rsync on the other Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if model.pairs.isEmpty {
                    Text("No folder pairs yet.").foregroundStyle(.secondary)
                }
                ForEach(model.pairs) { pair in
                    pairRow(pair)
                }
                .onMove { model.move(from: $0, to: $1) }
                Button("Add folder pair…") {
                    editing = SyncPair(name: "", localPath: "", remotePath: "")
                }
            } header: {
                Text("Folder pairs")
            } footer: {
                Text("Saved in \(abbreviate(model.pairsFilePath))")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }

            Section {
                if model.allowedFolders.isEmpty {
                    Text("None. The other Mac can't push to or pull from any folder on this Mac.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.allowedFolders, id: \.self) { folder in
                    HStack {
                        Image(systemName: "lock.open").foregroundStyle(.orange)
                        Text(abbreviate(folder)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { model.removeAllowedFolder(folder) }
                    }
                }
                if let err = model.allowListError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("Folders on this Mac the other Mac may sync")
            } footer: {
                Text("Enforced by the rsync-only guard on this Mac (\(abbreviate(model.allowList.fileURL.path))). "
                     + "Only matters if you installed the other Mac's key here with `setup-ssh.sh server`.")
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
        .sheet(item: $editing) { pair in
            PairEditor(pair: pair) { saved in
                model.upsert(saved)
            }
        }
    }

    private func pairRow(_ pair: SyncPair) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pair.displayName).bold()
                    Text("\(abbreviate(pair.localPath))  ⇄  \(pair.remotePath)")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Edit") { editing = pair }
                Button(role: .destructive) { model.delete(pair) } label: { Image(systemName: "trash") }
                    .help("Remove this pair (doesn't touch any files)")
            }
            Toggle("Allow the other Mac to sync this folder", isOn: Binding(
                get: { model.isAllowedForOtherMac(pair) },
                set: { model.setAllowedForOtherMac(pair, $0) }
            ))
            .font(.caption)
            .help("Adds \(abbreviate(pair.localPath)) to this Mac's allow list so the other Mac can push to or pull from it.")
            if let check = model.folderChecks[pair.id] {
                folderCheckLabel(check, pair: pair)
            }
        }
    }

    @ViewBuilder
    private func folderCheckLabel(_ check: FolderCheck, pair: SyncPair) -> some View {
        switch check {
        case .allowed:
            Label("The other Mac allows \(pair.remotePath)", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .notAllowed(let reason):
            VStack(alignment: .leading, spacing: 2) {
                Label("\(model.remoteHost) hasn't allowed \(pair.remotePath) yet", systemImage: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text("Open MacSync on \(model.remoteHost) and tick “Allow the other Mac to sync this folder” for it. (\(reason))")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        case .unknown(let msg):
            Label("Couldn't check this folder: \(msg)", systemImage: "questionmark.circle")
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
                Label("No MacSync key on this Mac yet", systemImage: "key.slash").foregroundStyle(.orange)
                Text("In Terminal, run `scripts/setup-ssh.sh client` from the MacSync folder, then install the printed key on the other Mac (README › Security setup).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .result(.lockedDown):
            VStack(alignment: .leading, spacing: 2) {
                Label("Connected. Locked down: rsync only ✓", systemImage: "lock.shield.fill").foregroundStyle(.green)
                Text("The other Mac accepted MacSync's key and refused to run anything except rsync on allowed folders.")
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
                Label("The other Mac didn't accept MacSync's key", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                Text(msg).font(.caption.monospaced()).textSelection(.enabled)
                if let diag = model.keyDiagnostics, diag.probablyLocked {
                    Text("Most likely cause: this Mac's MacSync key has a passphrase and is locked, so MacSync can't use it. "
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

struct PairEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var pair: SyncPair
    @State private var excludesText: String
    let onSave: (SyncPair) -> Void

    init(pair: SyncPair, onSave: @escaping (SyncPair) -> Void) {
        _pair = State(initialValue: pair)
        _excludesText = State(initialValue: pair.extraExcludes.joined(separator: "\n"))
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pair.localPath.isEmpty && pair.remotePath.isEmpty ? "New folder pair" : "Edit folder pair")
                .font(.title3.weight(.semibold))
            Form {
                TextField("Name", text: $pair.name, prompt: Text("e.g. capture"))
                LabeledContent("Folder on this Mac") {
                    HStack {
                        Text(pair.localPath.isEmpty ? "Not chosen" : abbreviate(pair.localPath))
                            .foregroundStyle(pair.localPath.isEmpty ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…", action: chooseFolder)
                    }
                }
                TextField("Folder on other Mac", text: $pair.remotePath, prompt: Text("~/Projects/capture"))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Extra excludes (one pattern per line, optional)")
                    TextEditor(text: $excludesText)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 70)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                }
            }
            .formStyle(.columns)

            Text("~ means your home folder on the other Mac. The other Mac must allow that folder (MacSync on that Mac › Settings › “Allow the other Mac to sync this folder”).")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    pair.extraExcludes = excludesText
                        .split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    pair.remotePath = pair.remotePath.trimmingCharacters(in: .whitespaces)
                    onSave(pair)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(pair.localPath.isEmpty || pair.remotePath.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if !pair.localPath.isEmpty { panel.directoryURL = URL(fileURLWithPath: pair.localPath) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        pair.localPath = url.path
        if pair.name.isEmpty { pair.name = url.lastPathComponent }
        if pair.remotePath.isEmpty {
            // Suggest the same location on the other Mac.
            pair.remotePath = abbreviate(url.path)
        }
    }
}
