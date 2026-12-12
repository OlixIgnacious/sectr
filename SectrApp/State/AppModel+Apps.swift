import AppKit
import CoreServices
import Foundation
import SectrCore

/// Reads an app's identity from the app itself: the bundle identifier and version from its Info.plist, and when it
/// was last opened from Spotlight (nil when Spotlight doesn't know).
enum AppBundleReader {
    static func read(path: String) -> AppBundleInfo {
        let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
        var lastUsed: Date?
        if let item = MDItemCreate(nil, path as CFString),
           let value = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date {
            lastUsed = value
        }
        return AppBundleInfo(
            bundleID: plist?["CFBundleIdentifier"] as? String,
            version: plist?["CFBundleShortVersionString"] as? String,
            lastUsed: lastUsed)
    }
}

extension AppModel {
    /// Finds the apps in the scan and their leftovers. The work runs off the main actor, once per scan.
    public func refreshInstalledApps() {
        guard let tree, !tree.metadata.isSummary else {
            installedApps = []
            installedAppsFor = nil
            return
        }
        guard installedAppsFor != tree.arenaID else { return }
        installedAppsFor = tree.arenaID
        let home = Permissions.realHomeDirectory()
        let demo = Self.isDemo
        Task.detached(priority: .utility) { [weak self] in
            let apps = AppUninstaller.installedApps(tree: tree, homeDirectory: home) { path, ref in
                if demo {
                    // The demo Mac's apps aren't on this disk: invented identifiers, and the folder's age as "last opened".
                    return AppBundleInfo(
                        bundleID: DemoDisk.bundleID(forApp: (path as NSString).lastPathComponent),
                        version: nil,
                        lastUsed: tree.node(at: ref).map { Date(timeIntervalSince1970: TimeInterval($0.modTime)) })
                }
                return AppBundleReader.read(path: path)
            }
            await MainActor.run { [weak self] in
                guard let self, self.installedAppsFor == tree.arenaID else { return }
                self.installedApps = apps
            }
        }
    }

    /// The apps open right now, as bundle identifiers and normalized paths (the demo Mac's apps never are), so an
    /// app whose Info.plist couldn't be read is still recognised by where it lives.
    static func runningAppKeys() -> Set<String> {
        guard !isDemo else { return [] }
        var keys = Set<String>()
        for running in NSWorkspace.shared.runningApplications {
            if let id = running.bundleIdentifier { keys.insert(id) }
            if let path = running.bundleURL?.path { keys.insert(DeletionGuard.normalize(path)) }
        }
        return keys
    }

    static func isRunning(_ app: InstalledApp, in keys: Set<String>) -> Bool {
        keys.contains(DeletionGuard.normalize(app.diskPath)) || (app.info.bundleID.map(keys.contains) ?? false)
    }

    /// Puts the apps (and, when asked, the files they leave behind) on the Review List. Nothing is removed here:
    /// the Trash confirmation does that, and the deletion guard checks every item again.
    /// Settings, caches and logs go with the app when `includeLeftovers`; its saved data (documents, virtual machines,
    /// databases) only when `includeData` too, which is off unless the person asks.
    public func stageApps(_ apps: [InstalledApp], includeLeftovers: Bool, includeData: Bool = false) {
        var stagedApps = 0
        var lastStagedName = "the app"
        var running: [String] = []
        let before = reviewItems.count
        let runningKeys = Self.runningAppKeys()
        for app in apps where app.isRemovable {
            if Self.isRunning(app, in: runningKeys) { running.append(app.name); continue }
            let wasListed = isInReviewList(app.diskPath)
            addToReviewList(diskPath: app.diskPath)
            guard isInReviewList(app.diskPath) else { continue }       // refused: its leftovers stay too
            if !wasListed { stagedApps += 1; lastStagedName = app.name }
            guard includeLeftovers else { continue }
            for leftover in app.leftovers where includeData || !AppLeftover.dataKinds.contains(leftover.kind) {
                addToReviewList(diskPath: leftover.diskPath)
            }
        }
        let added = reviewItems.count - before
        if !running.isEmpty && stagedApps == 0 {
            lastActionMessage = "Quit \(running.joined(separator: ", ")) first, then add it to the Review List."
        } else if added > 0 {
            let leftovers = max(0, added - stagedApps)
            var text = stagedApps == 1 ? "Added \(lastStagedName)" : (stagedApps == 0 ? "Added" : "Added \(stagedApps) apps")
            if leftovers > 0 { text += " and \(leftovers) leftover item\(leftovers == 1 ? "" : "s")" }
            text += " to the Review List."
            if !running.isEmpty { text += " Quit \(running.joined(separator: ", ")) first to include it." }
            lastActionMessage = text
        }
    }
}
