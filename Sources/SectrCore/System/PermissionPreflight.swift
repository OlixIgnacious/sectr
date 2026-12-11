import Darwin
import Foundation

/// A privacy-protected folder that sits inside a scan root and may make macOS show a consent prompt.
public struct TCCPreflightTarget: Sendable, Equatable {
    /// Human-readable name for the status line, e.g. "Documents" or "other apps' data".
    public let label: String
    public let path: String

    public init(label: String, path: String) {
        self.label = label
        self.path = path
    }
}

extension Permissions {
    /// Protected folders under `scanRoot` that should be touched once, one at a time, *before*
    /// scanner workers start. Without this, the first worker to enter e.g. `~/Documents` blocks
    /// inside `getattrlistbulk` until the user answers the macOS prompt, and the whole scan looks frozen.
    ///
    /// Folders the user picked directly (the scan root itself) are not included: choosing a
    /// folder in the Open panel already counts as consent for it.
    public static func tccPreflightTargets(
        scanRoot rawRoot: String,
        homeDirectory: String = Permissions.realHomeDirectory(),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        listDirectory: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] },
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> [TCCPreflightTarget] {
        let root = DeletionGuard.normalize(rawRoot)
        let home = DeletionGuard.normalize(homeDirectory)

        func isUnderRoot(_ p: String) -> Bool {
            root == "/" ? p != "/" : DeletionGuard.isStrictlyInside(p, root)
        }

        var targets: [TCCPreflightTarget] = []
        for name in ["Desktop", "Documents", "Downloads"] {
            let p = home + "/" + name
            if isUnderRoot(p) && fileExists(p) {
                targets.append(TCCPreflightTarget(label: name, path: p))
            }
        }

        // iCloud Drive and File Provider folders (Google Drive, Dropbox, OneDrive…) can also prompt.
        for (rel, label) in [("Library/Mobile Documents", "iCloud Drive"), ("Library/CloudStorage", "cloud storage folders")] {
            let p = home + "/" + rel
            if isUnderRoot(p) && fileExists(p) {
                targets.append(TCCPreflightTarget(label: label, path: p))
            }
        }

        // macOS asks once for "data from other apps" the first time another app's container is read.
        let containers = home + "/Library/Containers"
        if isUnderRoot(containers) {
            let other = listDirectory(containers)
                .filter { !$0.hasPrefix(".") && $0 != ownBundleIdentifier }
                .sorted()
                .first
            if let other {
                targets.append(TCCPreflightTarget(label: "other apps' data", path: containers + "/" + other + "/Data"))
            }
        }
        return targets
    }

    /// Opens `path` and reads one entry. Blocks while macOS shows a consent prompt for it;
    /// call off the main thread. Returns `true` when the folder can be read afterwards.
    public static func preflightAccess(path: String) -> Bool {
        guard let dir = opendir(path) else { return false }
        _ = readdir(dir)
        closedir(dir)
        return true
    }
}
