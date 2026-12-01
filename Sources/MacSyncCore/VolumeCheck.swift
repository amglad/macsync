import Foundation

/// External drives live at /Volumes/<name>. When a drive isn't plugged in, that path is just a
/// (missing or plain) folder on the internal disk, and rsync would happily create the target
/// folder there. These checks catch that before anything runs.
public enum VolumeCheck {
    /// The drive name if `path` is inside /Volumes/<name>/… and that drive isn't mounted.
    /// Returns nil for paths that aren't on an external volume, or when the drive is connected.
    public static func missingVolume(for path: String, volumesRoot: String = "/Volumes") -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        let prefix = volumesRoot + "/"
        guard expanded.hasPrefix(prefix) else { return nil }
        let rest = expanded.dropFirst(prefix.count)
        guard let name = rest.split(separator: "/").first.map(String.init), !name.isEmpty else { return nil }
        let mountPoint = prefix + name
        // The startup disk appears as a symlink to / (e.g. "/Volumes/Macintosh HD"): connected.
        if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: mountPoint), dest == "/" {
            return nil
        }
        return isMountPoint(mountPoint, parent: volumesRoot) ? nil : name
    }

    /// A mount point is on a different device than its parent folder.
    static func isMountPoint(_ path: String, parent: String) -> Bool {
        var st = stat(), parentSt = stat()
        guard stat(path, &st) == 0, stat(parent, &parentSt) == 0 else { return false }
        return st.st_dev != parentSt.st_dev
    }

    public static func message(for name: String) -> String {
        "The “\(name)” drive isn't connected to this Mac. Plug it in and try again."
    }
}
