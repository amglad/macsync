import SwiftUI
import AppKit
import MacSyncCore

/// Development aid: `MACSYNC_SNAPSHOT=/path/out.png MacSync` renders the main window off-screen
/// to a PNG and quits. Add `MACSYNC_SNAPSHOT_PREVIEW=1` to render the sync preview sheet with
/// sample data (a large deletion) instead. Pass `-remoteHost name` to show a host without saving it,
/// and `MACSYNC_SNAPSHOT_CONNECTED=1|0` for the green/red dot. Used to check layout without clicking around.
@MainActor
enum DebugSnapshot {
    static func runIfRequested(model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["MACSYNC_SNAPSHOT"] else { return }
        DispatchQueue.main.async {
            let view: AnyView
            if env["MACSYNC_SNAPSHOT_DIFF"] != nil {
                var job = SyncJob(pair: SyncPair(name: "FruitClip", localPath: NSHomeDirectory() + "/Projects/FruitClip",
                                                 remotePath: "~/Projects/FruitClip"),
                                  direction: .pull, remote: RemoteSettings(host: "hood.local", user: "mitchglad"))
                job.skipped = ["Source/PluginProcessor.cpp"]
                model.job = job
                let change = RsyncChange(kind: .updated, path: "Source/PluginProcessor.cpp", isDirectory: false, code: ">fc......", size: 18_204)
                let sample = [
                    "@@ -40,8 +40,10 @@ void PluginProcessor::prepareToPlay (double sampleRate, int samplesPerBlock)",
                    "     juce::dsp::ProcessSpec spec;",
                    "     spec.sampleRate = sampleRate;",
                    "-    spec.maximumBlockSize = 512;",
                    "+    spec.maximumBlockSize = (juce::uint32) samplesPerBlock;",
                    "     spec.numChannels = (juce::uint32) getTotalNumOutputChannels();",
                    " ",
                    "     clipper.prepare (spec);",
                    "+    clipper.setCeiling (ceilingParam->load());",
                    "+    oversampler.initProcessing ((size_t) samplesPerBlock);",
                    "     smoother.reset (sampleRate, 0.05);",
                    " }",
                ].joined(separator: "\n")
                view = AnyView(DiffPanel(change: change, job: job, preset: .diff(UnifiedDiff.parse(sample))).environment(model)
                    .frame(width: 760, height: 380))
            } else if env["MACSYNC_SNAPSHOT_REPORT"] != nil {
                model.connection = .result(.lockedDown)
                model.remoteFolderCheck = .notAllowed("not an allowed folder on this Mac: /Users/mitchglad/testproject")
                view = AnyView(ConnectionReportView().environment(model).padding(14)
                    .frame(width: 380, alignment: .leading).fixedSize(horizontal: false, vertical: true))
            } else if env["MACSYNC_SNAPSHOT_PREVIEW"] != nil {
                var job = sampleJob(model: model)
                if env["MACSYNC_SNAPSHOT_GIT"] != nil {
                    job.git = GitMode(excludeFile: nil)
                    job.headsChecked = true
                    job.localHead = GitHead(branch: "main", commit: "a1b2c3d4e5")
                    job.remoteHead = GitHead(branch: "main", commit: env["MACSYNC_SNAPSHOT_GIT"] == "same" ? "a1b2c3d4e5" : "9f8e7d6c5b")
                    job.phase = .previewReady(RsyncPreview(changes: [
                        RsyncChange(kind: .updated, path: "Source/PluginProcessor.cpp", isDirectory: false, code: ">fc......", size: 18_204),
                        RsyncChange(kind: .updated, path: "Source/PluginEditor.cpp", isDirectory: false, code: ">fc......", size: 9_310),
                        RsyncChange(kind: .created, path: "Source/NewThing.h", isDirectory: false, code: ">f+++++++", size: 1_024),
                    ], sourceFileCount: 1200))
                }
                if env["MACSYNC_SNAPSHOT_WAITING"] != nil { job.phase = .waitingForApproval(path: job.pair.remotePath, since: Date()) }
                model.job = job
                view = AnyView(SyncPreviewView().environment(model).frame(width: 1000, height: 680))
            } else {
                if let ok = env["MACSYNC_SNAPSHOT_CONNECTED"] { model.lastConnectionOK = (ok == "1") }
                view = AnyView(MainView().environment(model))
            }
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: env["MACSYNC_SNAPSHOT_DARK"] != nil ? .darkAqua : .aqua)
            let size = host.fittingSize
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                print("snapshot \(Int(size.width))x\(Int(size.height)) → \(out)")
                exit(0)
            }
        }
    }

    private static func sampleJob(model: AppModel) -> SyncJob {
        var changes: [RsyncChange] = [
            RsyncChange(kind: .created, path: "Kicks/kick 808.wav", isDirectory: false, code: "<f+++++++", size: 3_400_000_000),
            RsyncChange(kind: .updated, path: "Pads/warm pad.wav", isDirectory: false, code: "<f.st....", size: 900_000_000),
        ]
        changes += (0..<140).map {
            RsyncChange(kind: .deleted, path: "Old Library/sample \($0).wav", isDirectory: false, code: "*deleting", size: 8_000_000)
        }
        var job = SyncJob(pair: SyncPair(name: "Sound Library", localPath: NSHomeDirectory() + "/Sound Library",
                                         remotePath: "~/Sound Library"),
                          direction: .push, remote: RemoteSettings(host: "iron.local", user: "mitchglad"))
        job.phase = .previewReady(RsyncPreview(changes: changes, sourceFileCount: 30_000))
        return job
    }
}
