import SwiftUI
import AppKit

@main
struct MacSyncApp: App {
    @State private var model = AppModel()

    init() {
        // Menu bar app: no Dock icon until a window is open (see WindowPolicy).
        NSApplication.shared.setActivationPolicy(.accessory)
        DebugSnapshot.runIfRequested(model: model)
    }

    var body: some Scene {
        // A plain menu under the menu bar icon; the real UI is a normal window.
        MenuBarExtra {
            MenuBarMenu()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.menu)

        Window("macsync", id: WindowID.main) {
            MainView()
                .environment(model)
                .windowPolicy()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("macsync Settings", id: WindowID.settings) {
            SettingsView()
                .environment(model)
                .frame(minWidth: 620, minHeight: 480)
                .windowPolicy()
        }
        .windowResizability(.contentMinSize)
    }
}

enum WindowID {
    static let main = "main"
    static let settings = "settings"
}

extension OpenWindowAction {
    /// Opens (or brings forward) a window and activates the app.
    @MainActor
    func activating(_ id: String) {
        WindowPolicy.windowWillShow()
        self(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The menu under the menu bar icon.
struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open macsync") { openWindow.activating(WindowID.main) }
            .keyboardShortcut("o")
        if let job = model.job {
            Text("\(job.direction.title) “\(job.pair.displayName)”: \(model.phaseText(job.phase))")
        }
        Divider()
        Button("Settings…") { openWindow.activating(WindowID.settings) }
            .keyboardShortcut(",")
        Divider()
        Button("Quit macsync") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// The menu bar icon. Also opens the main window once at launch, so starting the app
/// (e.g. after installing) shows it.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var didOpenAtLaunch = false

    var body: some View {
        Image(systemName: model.isBusy ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath")
            .task {
                model.startWatchingRequests()
                LoginItem.enableOnFirstLaunch()
                guard !didOpenAtLaunch, ProcessInfo.processInfo.environment["MACSYNC_SNAPSHOT"] == nil else { return }
                didOpenAtLaunch = true
                openWindow.activating(WindowID.main)
            }
    }
}

/// Shows a Dock icon (and a normal app menu) while any MacSync window is open, and goes back
/// to menu-bar-only when the last one closes.
@MainActor
enum WindowPolicy {
    static func windowWillShow() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func windowDidClose() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let open = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
            if !open { NSApp.setActivationPolicy(.accessory) }
        }
    }
}

extension View {
    func windowPolicy() -> some View {
        onAppear { WindowPolicy.windowWillShow() }
            .onDisappear { WindowPolicy.windowDidClose() }
    }
}

import ServiceManagement

/// "Open at login", so macsync is running to answer the other Mac's permission requests.
@MainActor
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    /// Turned on once, the first time the installed app runs; after that it's the user's choice.
    static func enableOnFirstLaunch() {
        let key = "loginItemDecided"
        guard !UserDefaults.standard.bool(forKey: key),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? set(true)
    }
}
