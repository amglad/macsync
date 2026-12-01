import AppKit
import UserNotifications
import MacSyncCore

/// Asks the person at THIS Mac whether the other Mac may sync a folder it requested.
@MainActor
enum RequestPrompt {
    enum Answer: Equatable {
        case allow(folder: String, create: Bool)
        case deny
        case later
    }

    /// A banner, so the request is noticed even if the alert opens on another Space.
    static func notify(_ request: PermissionRequest) {
        guard Bundle.main.bundleIdentifier != nil else { return }   // not when run without a bundle
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "\(request.fromName) wants to \(request.verb) a folder"
            content.body = "\(abbreviate(request.path)) isn't allowed yet. Open macsync to allow or deny it."
            center.add(UNNotificationRequest(identifier: "macsync-request-\(request.path.hashValue)", content: content, trigger: nil))
        }
    }

    static func ask(_ request: PermissionRequest, parents: [String]) -> Answer {
        WindowPolicy.windowWillShow()
        defer { WindowPolicy.windowDidClose() }

        let exists = FileManager.default.fileExists(atPath: request.path)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "\(request.fromName) wants to \(request.verb) “\(abbreviate(request.path))” on this Mac."
        alert.informativeText = """
        This folder isn't on this Mac's Allowed folders list yet. Allowing it lets \(request.fromName)'s macsync \
        push to and pull from this folder and everything inside it, using rsync only. Nothing else on this Mac \
        becomes reachable.\(exists ? "" : "\n\nThe folder doesn't exist yet; allowing it will create it.")
        """
        alert.addButton(withTitle: exists ? "Allow this folder" : "Create folder and allow")
        alert.addButton(withTitle: "Deny")
        if !parents.isEmpty { alert.addButton(withTitle: "Allow a parent folder…") }
        alert.addButton(withTitle: "Decide later")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .allow(folder: request.path, create: !exists)
        case .alertSecondButtonReturn:
            return .deny
        case .alertThirdButtonReturn where !parents.isEmpty:
            return askParent(request, parents: parents)
        default:
            return .later
        }
    }

    private static func askParent(_ request: PermissionRequest, parents: [String]) -> Answer {
        let alert = NSAlert()
        alert.messageText = "Allow a parent folder instead?"
        alert.informativeText = "\(request.fromName) will be able to sync the folder you choose and everything inside it."
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
        popup.addItems(withTitles: parents.map { abbreviate($0) })
        alert.accessoryView = popup
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .later }
        let folder = parents[max(0, popup.indexOfSelectedItem)]
        // The requested folder itself may not exist yet; create it inside the allowed parent.
        let create = !FileManager.default.fileExists(atPath: request.path)
        if create { try? FileManager.default.createDirectory(atPath: request.path, withIntermediateDirectories: true) }
        return .allow(folder: folder, create: false)
    }
}
