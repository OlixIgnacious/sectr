import Foundation

/// Full Disk Access detection and non-FDA TCC-safe path exclusion rules.
public enum Permissions {
    /// The demo Mac (`--demo`) pretends its home is `DemoDisk.home`, so the deletion guard and Sectr's
    /// location rules treat `/Users/alex` as home. Set once at launch, before anything reads it.
    nonisolated(unsafe) public static var homeDirectoryOverride: String?

    /// Resolves the actual user home directory even inside an App Sandbox container.
    public static func realHomeDirectory() -> String {
        if let homeDirectoryOverride { return homeDirectoryOverride }
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }

    /// Checks whether the current process has Full Disk Access using non-destructive TCC probes.
    /// Never guesses SIP vs TCC from `errno`; returns `true` immediately in App Store sandbox builds
    /// where access is governed strictly by Powerbox (`NSOpenPanel`) and security-scoped bookmarks.
    public static func hasFullDiskAccess() -> Bool {
        if DistributionProfile.isAppStore {
            return true
        }
        let home = realHomeDirectory()
        let probePaths = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Safari/Bookmarks.plist",
            home + "/Library/Messages/chat.db"
        ]

        var sawAtLeastOneExistingProbe = false
        for path in probePaths {
            if FileManager.default.fileExists(atPath: path) {
                sawAtLeastOneExistingProbe = true
                if let handle = FileHandle(forReadingAtPath: path) {
                    try? handle.close()
                    return true
                }
            }
        }

        // Also probe Safari / Mail directories via opendir if individual files don't exist yet.
        let probeDirs = [
            home + "/Library/Safari",
            home + "/Library/Mail",
            home + "/Library/Messages"
        ]
        for dir in probeDirs {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue {
                sawAtLeastOneExistingProbe = true
                if let dp = opendir(dir) {
                    closedir(dp)
                    return true
                }
            }
        }

        // If none of the TCC-protected probe targets exist on a brand-new user account,
        // avoid showing a false-positive FDA warning.
        return !sawAtLeastOneExistingProbe
    }

    /// Returns the set of absolute on-disk paths (resolved against `~` and `/System/Volumes/Data`)
    /// that must be skipped when running without Full Disk Access to avoid flooding TCC prompts
    /// and stalling scanner worker threads on OS modal dialogs.
    public static func nonFDATCCSkipPaths(homeDirectory: String = NSHomeDirectory()) -> Set<String> {
        let relativeProtected = [
            "Desktop",
            "Documents",
            "Downloads",
            "Library/Containers",
            "Library/Group Containers",
            "Library/Messages",
            "Library/Safari",
            "Library/Mail",
            "Library/Mobile Documents",
            "Library/Calendars",
            "Library/Application Support/AddressBook",
            "Library/Reminders",
            "Pictures/Photos Library.photoslibrary"
        ]

        var paths = Set<String>()
        for rel in relativeProtected {
            let direct = homeDirectory + "/" + rel
            paths.insert(direct)
            if !direct.hasPrefix("/System/Volumes/Data/") {
                paths.insert("/System/Volumes/Data" + direct)
            }
        }
        return paths
    }

    /// True if a path should be skipped when Full Disk Access is not granted.
    public static func shouldSkipWithoutFDA(
        fullDiskPath: String,
        skipPaths: Set<String>
    ) -> Bool {
        if skipPaths.contains(fullDiskPath) {
            return true
        }
        if fullDiskPath == "/Volumes" || fullDiskPath == "/System/Volumes/Data/Volumes" {
            return true
        }
        if fullDiskPath.hasPrefix("/Volumes/") || fullDiskPath.hasPrefix("/System/Volumes/Data/Volumes/") {
            return true
        }
        return false
    }
}
