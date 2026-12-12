import Foundation

/// What Sectr knows about an app's own bundle, read from the app (the bundle identifier, the version, when it was
/// last opened). Reading it touches the disk, so the caller supplies it and the logic here stays testable.
public struct AppBundleInfo: Sendable, Equatable {
    public var bundleID: String?
    public var version: String?
    public var lastUsed: Date?

    public init(bundleID: String? = nil, version: String? = nil, lastUsed: Date? = nil) {
        self.bundleID = bundleID
        self.version = version
        self.lastUsed = lastUsed
    }
}

/// A file or folder an app leaves in the Library after it is removed: settings, caches, saved state.
public struct AppLeftover: Identifiable, Sendable, Equatable {
    public var id: String { diskPath }
    /// Kinds that can hold the person's own data, as opposed to settings and caches an app rebuilds.
    public static let dataKinds: Set<String> = ["Saved data", "Sandboxed data", "Shared data"]
    /// What it is, in plain words ("Settings", "Caches", "Saved data").
    public let kind: String
    public let diskPath: String
    public let size: UInt64

    public init(kind: String, diskPath: String, size: UInt64) {
        self.kind = kind
        self.diskPath = diskPath
        self.size = size
    }
}

public struct InstalledApp: Identifiable, Sendable, Equatable {
    public var id: String { diskPath }
    public let ref: NodeRef
    /// "Affinity" for Affinity.app.
    public let name: String
    public let diskPath: String
    public let size: UInt64
    public let info: AppBundleInfo
    public let leftovers: [AppLeftover]
    /// Why it can't be removed from here, or `nil` when it can.
    public let blockedReason: String?

    public var leftoverBytes: UInt64 { leftovers.reduce(0 as UInt64) { $0 &+ $1.size } }
    public var totalBytes: UInt64 { size &+ leftoverBytes }
    /// The part of the leftovers that is the person's own data (documents, virtual machines, local databases),
    /// not just settings and caches: removing it can't be undone by reinstalling the app.
    public var dataBytes: UInt64 {
        leftovers.filter { AppLeftover.dataKinds.contains($0.kind) }.reduce(0 as UInt64) { $0 &+ $1.size }
    }
    public var isRemovable: Bool { blockedReason == nil }
}

/// Finds the apps in a scan and the files each one leaves behind.
///
/// Leftovers are matched by exact names built from the app's bundle identifier (and its name for a few places that
/// use it), never by guessing: an item is only offered when it is the app's own. Everything that is removed still
/// goes through the Review List and the deletion guard, one item at a time.
public enum AppUninstaller {
    /// Apple apps people install themselves and can remove. Everything else with a `com.apple.` identifier is part of
    /// macOS and stays.
    static let removableAppleApps: Set<String> = [
        "com.apple.dt.Xcode", "com.apple.iMovieApp", "com.apple.garageband10", "com.apple.iWork.Keynote",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.FinalCut", "com.apple.logic10",
        "com.apple.motionapp", "com.apple.CompressorApp", "com.apple.mainstage3", "com.apple.TestFlight",
        "com.apple.TransporterApp", "com.apple.configurator.ui", "com.apple.Playgrounds",
    ]

    /// Every `.app` in /Applications and ~/Applications (and one folder level inside them, for suites that keep
    /// their apps in a folder), biggest first, each with its leftovers.
    public static func installedApps(
        tree: FileTree,
        homeDirectory: String,
        bundleInfo: (_ appPath: String, _ ref: NodeRef) -> AppBundleInfo
    ) -> [InstalledApp] {
        let home = DeletionGuard.normalize(homeDirectory)
        var apps: [InstalledApp] = []
        for root in ["/Applications", home + "/Applications"] {
            guard let rootRef = tree.resolveRef(forDiskPath: root) else { continue }
            for child in tree.children(of: rootRef) {
                if isApp(tree.name(of: child)) {
                    if let app = makeApp(child, tree: tree, home: home, bundleInfo: bundleInfo) { apps.append(app) }
                } else if tree.node(at: child)?.isDirectory == true {
                    for inner in tree.children(of: child) where isApp(tree.name(of: inner)) {
                        if let app = makeApp(inner, tree: tree, home: home, bundleInfo: bundleInfo) { apps.append(app) }
                    }
                }
            }
        }
        return apps.sorted { $0.size > $1.size }
    }

    private static func isApp(_ name: String) -> Bool { name.hasSuffix(".app") }

    private static func makeApp(
        _ ref: NodeRef, tree: FileTree, home: String,
        bundleInfo: (String, NodeRef) -> AppBundleInfo
    ) -> InstalledApp? {
        guard let node = tree.node(at: ref), node.isDirectory, !node.isVirtual else { return nil }
        let diskPath = tree.fullDiskPath(for: ref)
        let file = tree.name(of: ref)
        let name = String(file.dropLast(".app".count))
        let info = bundleInfo(diskPath, ref)
        let leftovers = leftovers(forAppNamed: name, bundleID: info.bundleID, tree: tree, home: home)
        return InstalledApp(
            ref: ref, name: name, diskPath: diskPath, size: tree.allocatedSize(of: ref), info: info,
            leftovers: leftovers, blockedReason: blockedReason(bundleID: info.bundleID, diskPath: diskPath, home: home))
    }

    /// Why an app can't be removed from here, or `nil`.
    public static func blockedReason(bundleID: String?, diskPath: String, home: String) -> String? {
        if let id = bundleID, id.hasPrefix("com.apple."), !removableAppleApps.contains(id) {
            return "it's part of macOS"
        }
        if bundleID == "com.olixstudios.Sectr" { return "it's Sectr itself" }
        return DeletionGuard.protectionReason(forPath: diskPath, homeDirectory: home)
    }

    // MARK: - Leftovers

    static func isPlainBundleID(_ id: String) -> Bool {
        !id.isEmpty && !id.contains("..") && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }

    /// The app's own files in `~/Library` that exist in the scan.
    public static func leftovers(forAppNamed name: String, bundleID: String?, tree: FileTree, home: String) -> [AppLeftover] {
        var found: [AppLeftover] = []
        var seen = Set<String>()
        func add(_ kind: String, _ path: String) {
            guard seen.insert(path).inserted, let ref = tree.resolveRef(forDiskPath: path),
                  // What the Review List would refuse is not offered (cookies, for one), so the sizes shown add up.
                  DeletionGuard.protectionReason(forPath: path, homeDirectory: home) == nil else { return }
            let size = tree.allocatedSize(of: ref)
            guard size > 0 else { return }            // an empty folder (Application Scripts often is) is only noise
            found.append(AppLeftover(kind: kind, diskPath: tree.fullDiskPath(for: ref), size: size))
        }
        func addChildren(_ kind: String, of dir: String, where matches: (String) -> Bool) {
            guard let dirRef = tree.resolveRef(forDiskPath: dir) else { return }
            for child in tree.children(of: dirRef) where matches(tree.name(of: child)) {
                add(kind, dir + "/" + tree.name(of: child))
            }
        }
        let lib = home + "/Library"
        // A short or empty name would match other apps' folders: use it only when it is distinctive.
        let usableName = name.count >= 3 ? name : nil

        // A bundle identifier is a dotted name. Anything with a slash, spaces or ".." could point somewhere else.
        if let id = bundleID, isPlainBundleID(id) {
            add("Saved data", "\(lib)/Application Support/\(id)")
            add("Sandboxed data", "\(lib)/Containers/\(id)")
            add("Caches", "\(lib)/Caches/\(id)")
            add("Saved window state", "\(lib)/Saved Application State/\(id).savedState")
            add("Logs", "\(lib)/Logs/\(id)")
            add("Web data", "\(lib)/WebKit/\(id)")
            add("Scripts", "\(lib)/Application Scripts/\(id)")
            // Exact names only: "com.google.Chrome" must never take "com.google.Chrome.canary.plist".
            add("Settings", "\(lib)/Preferences/\(id).plist")
            add("Web data", "\(lib)/HTTPStorages/\(id)")
            add("Web data", "\(lib)/HTTPStorages/\(id).binarycookies")
            add("Background helpers", "\(lib)/LaunchAgents/\(id).plist")
            add("Shared data", "\(lib)/Group Containers/group.\(id)")
            add("Shared data", "\(lib)/Group Containers/\(id)")
            // Team-prefixed group containers: ten letters or digits, a dot, then the identifier.
            addChildren("Shared data", of: "\(lib)/Group Containers") { name in
                guard name.count == id.count + 11, name.hasSuffix("." + id) else { return false }
                return name.prefix(10).allSatisfy { $0.isASCII && ($0.isNumber || $0.isUppercase) }
            }
        }
        if let usableName {
            add("Saved data", "\(lib)/Application Support/\(usableName)")
            add("Caches", "\(lib)/Caches/\(usableName)")
            add("Logs", "\(lib)/Logs/\(usableName)")
        }
        return found.sorted { $0.size > $1.size }
    }
}
