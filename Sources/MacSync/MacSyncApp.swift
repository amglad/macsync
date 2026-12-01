import SwiftUI
import AppKit

@main
struct MacSyncApp: App {
    @State private var model = AppModel()

    init() {
        // When run straight from `swift run` (no Info.plist), still behave as a menu bar-only app.
        NSApplication.shared.setActivationPolicy(.accessory)
        DebugSnapshot.runIfRequested(model: model)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environment(model)
        } label: {
            Image(systemName: model.isBusy ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath")
        }
        .menuBarExtraStyle(.window)

        // Preview / progress / result for the current sync. A real window (not a sheet on the
        // menu bar popover) so it stays open while the user looks at the file list.
        Window("Sync Preview", id: WindowID.preview) {
            SyncPreviewView()
                .environment(model)
                .frame(minWidth: 560, minHeight: 440)
        }
        .windowResizability(.contentMinSize)

        Window("MacSync Settings", id: WindowID.settings) {
            SettingsView()
                .environment(model)
                .frame(minWidth: 620, minHeight: 480)
        }
        .windowResizability(.contentMinSize)
    }
}

enum WindowID {
    static let preview = "preview"
    static let settings = "settings"
}

extension OpenWindowAction {
    /// Opens a window and brings this (menu bar-only) app to the front.
    @MainActor
    func activating(_ id: String) {
        self(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}
