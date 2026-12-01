import SwiftUI
import AppKit

/// Development aid: `MACSYNC_SNAPSHOT=/path/out.png MacSync` renders the menu bar panel
/// off-screen to a PNG and quits, so layout can be checked without clicking the menu bar.
@MainActor
enum DebugSnapshot {
    static func runIfRequested(model: AppModel) {
        guard let out = ProcessInfo.processInfo.environment["MACSYNC_SNAPSHOT"] else { return }
        DispatchQueue.main.async {
            let host = NSHostingView(rootView: MenuContentView().environment(model))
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
}
