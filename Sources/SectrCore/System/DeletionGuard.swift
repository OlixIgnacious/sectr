import Foundation

/// Decides which paths Sectr must never put in the Review List or move to the Trash.
///
/// macOS already refuses to touch SIP-protected locations, but the direct build can reach
/// `/Library`, `/Applications`, `/private` and the user's own `~/Library` structure, and
/// `NSWorkspace.recycle` may even ask for an admin password to do it. Sectr therefore blocks:
/// - the system: `/System`, `/usr` (except inside `/usr/local`), `/bin`, `/sbin`, `/private`,
///   `/etc`, `/var`, `/tmp`, `/cores`, `/dev`, `/opt` itself, and everything in `/Library`
///   except `/Library/Caches`;
/// - structural folders themselves (their contents stay allowed): `/`, `/Users`, the home
///   folder, `/Applications`, `/Volumes`, `~/Library`, standard home folders, `~/.Trash`,
///   and key `~/Library` roots;
/// - irreplaceable user data stores in `~/Library` (Keychains, Mail, Messages, …);
/// - Sectr itself and Sectr's own data folders;
/// - anything that contains one of the above (deleting a parent deletes the child).
public enum DeletionGuard {
    /// Returns a short reason when `path` must not be trashed, or `nil` when it is allowed.
    public static func protectionReason(
        forPath rawPath: String,
        homeDirectory: String = Permissions.realHomeDirectory(),
        ownDataDirectories: [String] = []
    ) -> String? {
        let path = normalize(rawPath)
        let home = normalize(homeDirectory)

        if path.isEmpty || path == "/" {
            return "the startup disk root"
        }

        // 1. System locations: the folder and everything inside it.
        let systemSubtrees = ["/System", "/bin", "/sbin", "/private", "/etc", "/var", "/tmp", "/cores", "/dev"]
        for root in systemSubtrees where isSameOrInside(path, root) {
            return "a macOS system location (\(root))"
        }
        if isSameOrInside(path, "/usr") && !isStrictlyInside(path, "/usr/local") {
            return "a macOS system location (/usr)"
        }
        if isSameOrInside(path, "/Library") && !isStrictlyInside(path, "/Library/Caches") {
            return "the system Library (/Library)"
        }

        // Other people's home folders (Shared is fine).
        if isStrictlyInside(path, "/Users") && !isSameOrInside(path, home) && !isStrictlyInside(path, "/Users/Shared") {
            return "another user's files"
        }

        // 2. Structural folders: protect the folder itself, allow what is inside.
        var structural: [String] = ["/Users", "/Applications", "/Volumes", "/opt", "/usr/local", "/Library/Caches", home]
        let homeChildren = [
            "Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications", ".Trash",
            "Library/Application Support", "Library/Caches", "Library/Containers", "Library/Group Containers",
            "Library/Preferences", "Library/Mobile Documents", "Library/CloudStorage", "Library/Developer",
            "Library/Logs", "Library/Saved Application State"
        ]
        structural += homeChildren.map { home + "/" + $0 }
        if structural.contains(path) {
            return "a system folder Sectr never removes (\(display(path, home: home)))"
        }

        // 3. Irreplaceable user data stores in ~/Library: the folder and everything inside.
        let userDataStores = [
            "Keychains", "Mail", "Messages", "Accounts", "Cookies", "Calendars", "Reminders", "Safari",
            "Application Support/AddressBook", "Application Support/MobileSync", "IdentityServices",
            "Group Containers/group.com.apple.notes", "Containers/com.apple.Notes"
        ].map { home + "/Library/" + $0 }
        for store in userDataStores where isSameOrInside(path, store) {
            return "personal data macOS depends on (\(display(store, home: home)))"
        }

        // 4. Sectr itself. (Apps that ship with macOS live in /System/Applications, covered above.)
        if path.hasSuffix("/Sectr.app") || path.contains("/Sectr.app/") {
            return "Sectr itself"
        }

        // 5. Sectr's own data (snapshot, history database).
        for own in ownDataDirectories.map(normalize) where !own.isEmpty && isSameOrInside(path, own) {
            return "Sectr's own data"
        }

        // 6. Anything that contains a protected location.
        let mustNotContain = [home, "/Applications", "/Users"] + userDataStores
        for protected in mustNotContain where isStrictlyInside(protected, path) {
            return "a folder containing \(display(protected, home: home))"
        }

        return nil
    }

    /// `true` for items synced by iCloud Drive or a cloud-storage provider (Google Drive, Dropbox,
    /// OneDrive…). Trashing these deletes them from the cloud and every other device too.
    public static func isCloudSynced(path rawPath: String, homeDirectory: String = Permissions.realHomeDirectory()) -> Bool {
        let path = normalize(rawPath)
        let home = normalize(homeDirectory)
        return isStrictlyInside(path, home + "/Library/Mobile Documents")
            || isStrictlyInside(path, home + "/Library/CloudStorage")
    }

    /// Strips the `/System/Volumes/Data` firmlink prefix, standardizes `..`/`.`, and drops a trailing slash.
    public static func normalize(_ raw: String) -> String {
        var p = raw
        if p.hasPrefix("/System/Volumes/Data/") {
            p = String(p.dropFirst("/System/Volumes/Data".count))
        } else if p == "/System/Volumes/Data" {
            p = "/"
        }
        p = (p as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    static func isSameOrInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    static func isStrictlyInside(_ path: String, _ root: String) -> Bool {
        path.hasPrefix(root == "/" ? "/" : root + "/") && path != root
    }

    private static func display(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
