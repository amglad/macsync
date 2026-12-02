import SwiftUI
import AppKit
import MacSyncCore

/// Commit Mono if it's installed, otherwise the system monospaced font.
enum CodeFont {
    static func font(size: CGFloat) -> Font {
        for name in ["CommitMono-400Regular", "CommitMono-Regular", "CommitMono"] where NSFont(name: name, size: size) != nil {
            return .custom(name, size: size)
        }
        return .system(size: size, design: .monospaced)
    }
}

/// Line diff for one file of the preview: the target's current copy → what it will become.
struct DiffPanel: View {
    @Environment(AppModel.self) private var model
    let change: RsyncChange?
    let job: SyncJob
    /// For layout checks (DebugSnapshot): show this instead of loading.
    var preset: DiffEngine.Result? = nil

    @State private var result: DiffEngine.Result?
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let change {
                header(change)
                Divider()
                content(change)
            } else {
                placeholder("Select a file to see its changes.", icon: "doc.text.magnifyingglass")
            }
        }
        .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        .task(id: change?.id) {
            result = preset
            guard preset == nil, let change, !change.isDirectory else { return }
            loading = true
            let r = await model.diff(for: change)
            if self.change?.id == change.id { result = r }
            loading = false
        }
    }

    private func header(_ change: RsyncChange) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(change.path).font(CodeFont.font(size: 13)).lineLimit(1).truncationMode(.middle)
                Text(subtitle(change)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if case .diff(let d)? = result {
                Text("+\(d.added)").font(CodeFont.font(size: 12)).foregroundStyle(.green)
                Text("−\(d.removed)").font(CodeFont.font(size: 12)).foregroundStyle(.red)
            }
            if !change.isDirectory {
                Toggle("Skip this file", isOn: Binding(
                    get: { job.skipped.contains(change.path) },
                    set: { model.setSkipped(change.path, $0) }))
                    .toggleStyle(.checkbox)
                    .help("Leave this file out of the sync (it's neither copied nor deleted)")
            }
        }
        .padding(10)
    }

    private func subtitle(_ change: RsyncChange) -> String {
        let target = job.direction == .push ? job.remote.host : "this Mac"
        switch change.kind {
        case .created: return "New: will be created on \(target)"
        case .deleted: return "Will be deleted on \(target)"
        case .updated: return "Changed: how \(target)'s copy will change"
        case .metadata: return "Only dates/permissions differ"
        }
    }

    @ViewBuilder
    private func content(_ change: RsyncChange) -> some View {
        if change.isDirectory {
            placeholder("Folder", icon: "folder")
        } else if loading || result == nil {
            VStack { ProgressView(); Text("Loading diff…").font(.caption).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch result! {
            case .notText(let before, let after):
                placeholder(binaryText(before: before, after: after ?? change.size), icon: "doc.zipper")
            case .tooLarge(let size):
                placeholder("Too large to show a diff (\(ByteText.string(size))).", icon: "doc.text")
            case .failed(let msg):
                placeholder(msg, icon: "exclamationmark.triangle")
            case .identical:
                placeholder("No line changes: the two copies are identical. Only the file's date or permissions differ.",
                            icon: "equal.circle")
            case .diff(let d):
                if d.isEmpty {
                    placeholder("No line changes (only whitespace at the end of the file, or dates/permissions).", icon: "equal.circle")
                } else {
                    lines(d)
                }
            }
        }
    }

    private func binaryText(before: Int64?, after: Int64?) -> String {
        switch (before, after) {
        case let (b?, a?): return "Binary file · \(ByteText.string(b)) → \(ByteText.string(a))"
        case let (nil, a?): return "Binary file · \(ByteText.string(a))"
        case let (b?, nil): return "Binary file · \(ByteText.string(b))"
        default: return "Binary or non-code file: no line diff."
        }
    }

    private func lines(_ d: FileDiff) -> some View {
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(d.lines.enumerated()), id: \.offset) { _, line in
                    row(line)
                }
                if d.truncated {
                    Text("… diff cut off after \(DiffSupport.maxDiffLines) lines")
                        .font(.caption).foregroundStyle(.secondary).padding(8)
                }
            }
            .padding(.vertical, 4)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func row(_ line: DiffLine) -> some View {
        let font = CodeFont.font(size: 12)
        let bg: Color
        let fg: Color
        switch line.kind {
        case .added: bg = .green.opacity(0.16); fg = .primary
        case .removed: bg = .red.opacity(0.16); fg = .primary
        case .hunk: bg = .blue.opacity(0.10); fg = .secondary
        case .note: bg = .clear; fg = .secondary
        case .context: bg = .clear; fg = .primary
        }
        let sign = line.kind == .added ? "+" : line.kind == .removed ? "−" : " "
        return HStack(spacing: 0) {
            Text(line.oldNumber.map(String.init) ?? "").frame(width: 44, alignment: .trailing).foregroundStyle(.tertiary)
            Text(line.newNumber.map(String.init) ?? "").frame(width: 44, alignment: .trailing).foregroundStyle(.tertiary)
            Text(line.kind == .hunk || line.kind == .note ? "" : sign).frame(width: 18).foregroundStyle(fg)
            Text(line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                .foregroundStyle(fg)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(font)
        .padding(.vertical, 1)
        .padding(.trailing, 12)
        .background(bg)
    }

    private func placeholder(_ text: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
