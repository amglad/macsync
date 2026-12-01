import SwiftUI
import AppKit
import MacSyncCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: SyncPair?
    @State private var selection: SyncPair.ID?

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Other Mac") {
                TextField("Host", text: $model.remoteHost, prompt: Text("mac-mini.local"))
                TextField("User", text: $model.remoteUser, prompt: Text(NSUserName()))
                HStack(alignment: .top) {
                    Button("Test connection") { model.testConnection() }
                        .disabled(model.connection == .testing)
                    connectionStatus
                }
            }

            Section {
                if model.pairs.isEmpty {
                    Text("No folder pairs yet.").foregroundStyle(.secondary)
                }
                ForEach(model.pairs) { pair in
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

            Section("Always excluded") {
                Text(RsyncCommand.defaultExcludes.joined(separator: "   "))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(".git, .env and other untracked files ARE synced, so uncommitted work comes along.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { pair in
            PairEditor(pair: pair) { saved in
                model.upsert(saved)
            }
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        switch model.connection {
        case .unknown:
            EmptyView()
        case .testing:
            ProgressView().controlSize(.small)
        case .ok(let msg):
            Label(msg, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 4) {
                Label("Couldn't connect", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                Text(msg).font(.caption.monospaced()).textSelection(.enabled)
                Text("On the other Mac, turn on System Settings › General › Sharing › Remote Login. "
                     + "Then make sure this Mac's SSH key is in the other Mac's ~/.ssh/authorized_keys "
                     + "(e.g. run `ssh-copy-id \(model.remote.destination)` in Terminal). See README.")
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
                TextField("Name", text: $pair.name, prompt: Text("e.g. My Plugin"))
                LabeledContent("Folder on this Mac") {
                    HStack {
                        Text(pair.localPath.isEmpty ? "Not chosen" : abbreviate(pair.localPath))
                            .foregroundStyle(pair.localPath.isEmpty ? .secondary : .primary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose…", action: chooseFolder)
                    }
                }
                TextField("Folder on other Mac", text: $pair.remotePath, prompt: Text("~/Projects/MyPlugin"))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Extra excludes (one pattern per line, optional)")
                    TextEditor(text: $excludesText)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 70)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))
                }
            }
            .formStyle(.columns)

            Text("Tip: use the same path on both Macs (e.g. ~/Projects/MyPlugin). ~ means your home folder on the other Mac.")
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
