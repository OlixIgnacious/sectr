import AppKit
import Foundation
import Observation
import SectrCore

public enum FeatureFlags {
    /// Cloud Sources (Google Drive / S3) & Cross-Location Audit are deferred past this release.
    public static let cloudAuditEnabled: Bool = false
}

public enum WorkspaceTab: String, CaseIterable, Sendable {
    case overview = "Overview"
    case explorer = "Storage"
    case snapshots = "Growth Diff"
    case devBloat = "Dev & AI Bloat"
    case apps = "Apps"
    case cloud = "Cloud & Audit"

    public static var visibleTabs: [WorkspaceTab] {
        FeatureFlags.cloudAuditEnabled
            ? [.overview, .explorer, .devBloat, .apps, .cloud, .snapshots]
            : [.overview, .explorer, .devBloat, .apps, .snapshots]
    }

    /// The key after ⌘ that jumps here: its place in the sidebar, counting Overview as 0.
    public var shortcutKey: Character {
        let index = Self.visibleTabs.firstIndex(of: self) ?? 0
        return Character("\(index)")
    }
}

/// Whether Sectr follows macOS or stays light or dark. The sky behind the charts follows this too.
public enum AppearanceMode: String, CaseIterable, Sendable {
    case auto = "Auto"
    case light = "Light"
    case dark = "Dark"

    var explanation: String {
        switch self {
        case .auto: "Follows your Mac's appearance setting."
        case .light: "Always light, with a daytime sky."
        case .dark: "Always dark, with a night sky."
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

public enum ChartColorMode: String, CaseIterable, Sendable {
    /// Each top-level folder its own colour; everything inside it shares that colour.
    case folders = "By Folder"
    /// Fresh items bright, old ones faded.
    case age = "By Age"
    /// Cloud-only, compressed, protected and other states.
    case status = "By Status"

    var explanation: String {
        switch self {
        case .folders: "Each top-level folder gets its own color, shared by everything inside it."
        case .age: "Amber for what changed this week, cooling through green and blue to indigo for things untouched for years."
        case .status: "Marks cloud-only, protected, compressed and duplicate items; everything else stays a calm blue-grey."
        }
    }
}

public enum ChartViewMode: String, CaseIterable, Sendable {
    case orbs = "Orbs"
    case sunburst = "Sunburst"
    case treemap = "Treemap"
}

public struct ReviewItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var ref: NodeRef
    public let name: String
    public let diskPath: String
    public let displayPath: String
    /// Updated after each tree swap, so the Trash confirmation shows current sizes.
    public var allocatedSize: UInt64
    public let isDataless: Bool

    public init(
        id: UUID = UUID(),
        ref: NodeRef,
        name: String,
        diskPath: String,
        displayPath: String,
        allocatedSize: UInt64,
        isDataless: Bool
    ) {
        self.id = id
        self.ref = ref
        self.name = name
        self.diskPath = diskPath
        self.displayPath = displayPath
        self.allocatedSize = allocatedSize
        self.isDataless = isDataless
    }
}

@Observable
@MainActor
public final class AppModel {
    /// The tree on screen. Immutable: live updates build a new snapshot and swap it in.
    public private(set) var tree: FileTree?
    public var zoomRoot: NodeRef?
    public var breadcrumbs: [NodeRef] = []
    public var selectedRef: NodeRef?

    public var activeTab: WorkspaceTab = .explorer
    // Chart settings (Settings ▸ Appearance and Sizes), remembered between launches.
    public var colorMode: ChartColorMode = Settings.colorMode {
        didSet { UserDefaults.standard.set(colorMode.rawValue, forKey: Settings.Key.colorMode) }
    }
    /// The Help sheet on screen (introduction, shortcuts, colors), if any.
    public var helpSheet: HelpSheet?
    /// Shows the introduction once on a fresh install.
    public func presentIntroIfDue() {
        // Settings.isFreshInstall is read in init, so a key written later can't change the answer.
        guard Settings.introIsDue(isDemo: Self.isDemo) else { return }
        UserDefaults.standard.set(true, forKey: Settings.Key.introSeen)
        helpSheet = .intro
    }
    public var appearanceMode: AppearanceMode = Settings.appearanceMode {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: Settings.Key.appearanceMode)
            applyAppearance()
        }
    }
    /// Sets the app-wide appearance; nil follows macOS. Called when the window appears and on change.
    public func applyAppearance() {
        // The screenshot runner picks its own appearance; Auto must not undo it.
        guard !CommandLine.arguments.contains("--capture-views") else { return }
        NSApp.appearance = appearanceMode.nsAppearance
    }
    public var chartMode: ChartViewMode = Settings.chartMode {
        didSet { UserDefaults.standard.set(chartMode.rawValue, forKey: Settings.Key.chartMode) }
    }
    /// File sizes (logical) instead of space used on disk (allocated).
    public var showLogicalSizes: Bool = UserDefaults.standard.bool(forKey: Settings.Key.logicalSizes) {
        didSet { UserDefaults.standard.set(showLogicalSizes, forKey: Settings.Key.logicalSizes) }
    }

    /// UserDefaults keys and stored values for the settings window.
    public enum Settings {
        public enum Key {
            public static let colorMode = "sectr.chart.colorMode"
            public static let chartMode = "sectr.chart.style"
            public static let logicalSizes = "sectr.sizes.logical"
            public static let rescanAtLaunch = "sectr.rescanAtLaunch"
            public static let sky = "sectr.appearance.sky"
            public static let snow = "sectr.appearance.snow"
            public static let appearanceMode = "sectr.appearance.mode"
            public static let introSeen = "sectr.intro.seen"
            public static let appleIntelligence = "sectr.intelligence.enabled"
        }

        static var colorMode: ChartColorMode {
            UserDefaults.standard.string(forKey: Key.colorMode).flatMap(ChartColorMode.init(rawValue:)) ?? .folders
        }
        /// The first-run introduction is for fresh installs only. Anyone who already has Sectr preferences
        /// (or a saved window) is an existing user and never sees it, except from Help ▸ Replay Introduction.
        /// The demo Mac skips it so published captures stay clean; `-sectr.intro.seen NO` forces it for testing.
        static func introIsDue(isDemo: Bool) -> Bool {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: Key.introSeen) != nil { return !defaults.bool(forKey: Key.introSeen) }
            return !isDemo && isFreshInstall
        }

        /// Decided once, when `AppModel` is created and before any window exists, from Sectr's own keys
        /// only. (A saved window frame can be written before the first window appears, so it can't tell
        /// a new install from an old one.) Reading this never writes anything.
        static let isFreshInstall: Bool = {
            let domain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
            return !domain.keys.contains { $0.hasPrefix("sectr.") }
        }()
        static var appearanceMode: AppearanceMode {
            UserDefaults.standard.string(forKey: Key.appearanceMode).flatMap(AppearanceMode.init(rawValue:)) ?? .auto
        }
        static var chartMode: ChartViewMode {
            UserDefaults.standard.string(forKey: Key.chartMode).flatMap(ChartViewMode.init(rawValue:)) ?? .orbs
        }
        /// On unless turned off in Settings.
        static func isOn(_ key: String) -> Bool {
            UserDefaults.standard.object(forKey: key) as? Bool ?? true
        }
    }

    public var storedScans: [StoredScanRecord] = []
    public var diffReport: SnapshotDiffReport?
    public var devBloatFindings: [DevBloatFinding] = []
    /// The apps found in the scan, with their leftovers (see `refreshInstalledApps`).
    public var installedApps: [InstalledApp] = []
    var installedAppsFor: UUID?
    public var ollamaModels: [OllamaModelEntry] = []
    public var latestGrowthHeadline: String?
    public var cliCleanupResult: CLICleanupResult?

    public var s3Configs: [S3Credentials] = []
    public var googleDriveTokens: GoogleDriveTokens?
    public var lastLocalSnapshot: DiskSnapshot?
    public var lastCloudSnapshot: DiskSnapshot?
    public var lastCloudSourceName: String?
    public var lastCloudChecksums: [NodeRef: CloudChecksum] = [:]
    public var lastS3HiddenBilling: S3HiddenBillingReport?
    public var crossAuditReport: CrossAuditReport?
    public var isAuditingCloud: Bool = false
    public var driveForDesktopDetected: Bool = false

    public var searchQuery: String = "" {
        didSet { scheduleSearch() }
    }
    public var searchResults: [SearchMatch] = []
    public var isSearching: Bool = false

    public var reviewItems: [ReviewItem] = []
    public var isReviewListExpanded: Bool = false

    /// "What is this?" for one item; the main window answers it in a glass panel.
    public struct ExplainRequest: Equatable, Sendable {
        public let id = UUID()
        public let ref: NodeRef
    }
    public var explainRequest: ExplainRequest?

    public func explain(_ ref: NodeRef) {
        explainRequest = ExplainRequest(ref: ref)
    }

    public var isScanning: Bool = false
    public var isBackgroundThrottledScan: Bool = false
    public var scanProgress: ScanProgress?
    public var statusBanner: String?
    public var lastActionMessage: String?

    public var fdaGranted: Bool = true
    public var approximatePurgeableBytes: UInt64?
    public var requiresFullRescanAlert: Bool = false
    /// Shown under "Scanning filesystem…" while macOS asks for access to a protected folder.
    public var scanPreflightMessage: String?
    /// The folder or volume behind the tree on screen. Rescan and the daily background scan use it.
    public private(set) var lastScanTarget: ScanTarget?
    /// Drives the Move to Trash confirmation sheet. Nothing is trashed without it.
    public var isConfirmingTrash: Bool = false
    /// The most recent Trash action, kept so it can be put back.
    public private(set) var lastTrashedItems: [TrashedItem] = []
    /// The banner text that belongs to the last Trash action; only that message offers Undo.
    public private(set) var undoableMessage: String?
    public let bookmarks = SecurityScopedBookmarkManager()

    public var isAppStoreEdition: Bool {
        #if APP_STORE
        return true
        #else
        return DistributionProfile.isAppStore
        #endif
    }

    private let snapshotStore: SnapshotStore?
    private var activeCancellation: ScanCancellationToken?
    private var fsWatcher: FSEventsWatcher?
    private var searchTask: Task<Void, Never>?
    private var searchCancellation: ScanCancellationToken?
    private var devBloatRefreshTask: Task<Void, Never>?
    private var devBloatGeneration: UInt64 = 0
    private var lastDevBloatWalk: ContinuousClock.Instant?
    private static let devBloatMinimumInterval: Duration = .seconds(60)
    /// Serializes every change to `tree` (FSEvents refreshes, Trash, Put Back, eviction).
    private var treeUpdateTail: Task<Void, Never>?
    /// FSEvents paths waiting for the next tree update; batches arriving meanwhile are merged.
    private var pendingChangedDirs = Set<String>()
    private var pendingRecursiveDirs = Set<String>()
    private var isFSEventUpdateQueued = false
    /// Folders (disk paths) that changed since the scan and weren't refreshed automatically.
    /// The sidebar shows them as "Changed since scan".
    public private(set) var stalePaths: Set<String> = [] {
        didSet { staleAncestors = Self.ancestorPaths(of: stalePaths) }
    }
    /// Every parent folder of a marked path, so a sidebar row's check is a set lookup.
    @ObservationIgnored private var staleAncestors: Set<String> = []
    /// The watcher runs only while the main window is open.
    private var isMainWindowVisible = false
    /// Newest FSEvents ID already reflected in (or marked on) the tree; the watcher resumes here.
    private var processedEventID: UInt64 = 0

    /// A recursive change in a folder with more entries than this is marked, not rescanned.
    nonisolated static let autoRefreshDescendantLimit: UInt32 = 50_000
    /// A batch touching more folders than this (e.g. history replayed after a long time) is marked.
    nonisolated static let autoRefreshBatchLimit = 2_000
    /// Past this many marked folders, marks collapse to the top-level folders that contain them.
    nonisolated static let maxStalePaths = 500
    /// Only the newest scan-list load and diff may publish (they finish off the main actor).
    private var storedScansGeneration: UInt64 = 0
    private var diffGeneration: UInt64 = 0

    /// Where 1.0 kept the binary snapshot. Deleted on launch: SQLite is the only persistence now.
    nonisolated static var legacySnapshotDirectory: URL {
        SnapshotStore.defaultDatabaseURL.deletingLastPathComponent().appendingPathComponent("LastSnapshot", isDirectory: true)
    }

    /// Folders Sectr itself writes to. FSEvents from these are ignored (otherwise every database
    /// write would trigger a refresh of the tree) and they can't be trashed.
    nonisolated public static var ownDataExclusionPaths: [String] {
        var urls: [URL] = [
            SnapshotStore.defaultDatabaseURL.deletingLastPathComponent(),
            FileManager.default.temporaryDirectory
        ]
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let bundleID = Bundle.main.bundleIdentifier {
            urls.append(caches.appendingPathComponent(bundleID, isDirectory: true))
        }
        if DistributionProfile.isAppStore {
            // The whole sandbox container: ~/Library/Containers/com.olixstudios.Sectr/Data
            urls.append(URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
        }
        let paths = urls.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        return Array(Set(paths)).sorted()
    }

    public init() {
        _ = Settings.isFreshInstall   // decide first-run now, before anything can write a Sectr key
        if Self.isDemo { Permissions.homeDirectoryOverride = DemoDisk.home }
        #if APP_STORE
        DistributionProfile.configure(.appStore)
        self.fdaGranted = true
        bookmarks.restoreSavedBookmarks()
        #else
        DistributionProfile.configure(.direct)
        self.fdaGranted = Permissions.hasFullDiskAccess()
        #endif
        self.snapshotStore = Self.isDemo ? Self.makeDemoStore() : try? SnapshotStore()
        if FeatureFlags.cloudAuditEnabled {
            self.s3Configs = KeychainStore.load([S3Credentials].self, account: "s3-configs-list") ?? []
            self.googleDriveTokens = KeychainStore.load(GoogleDriveTokens.self, account: GoogleDriveProvider.keychainAccount)
            self.driveForDesktopDetected = !GoogleDriveProvider.detectDriveForDesktopDirectories().isEmpty
        }
        if Self.isDemo {
            installDemo()
        } else {
            loadSummaryAtLaunch()
        }
        refreshStoredScansAndDiff()

        #if !APP_STORE
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshFDAStatus()
            }
        }
        #endif
    }

    public func refreshFDAStatus() {
        guard !Self.isDemo else { return }
        #if !APP_STORE
        fdaGranted = Permissions.hasFullDiskAccess()
        #endif
    }

    public var reviewTotalBytes: UInt64 {
        reviewItems.reduce(0) { $0 &+ $1.allocatedSize }
    }

    public func effectiveSize(of ref: NodeRef) -> UInt64 {
        guard let tree else { return 0 }
        return showLogicalSizes ? tree.logicalSize(of: ref) : tree.allocatedSize(of: ref)
    }

    // MARK: - Persistence & Scanning

    /// `true` while the tree on screen is the folder summary of the last scan (read-only).
    public var isShowingSummary: Bool { tree?.metadata.isSummary ?? false }

    /// Shows the newest stored scan as a read-only folder summary until the next scan, and
    /// deletes the binary snapshot 1.0 kept on disk.
    private func loadSummaryAtLaunch() {
        let store = snapshotStore
        Task {
            let summary = await Task.detached(priority: .userInitiated) { () -> DiskSnapshot? in
                try? FileManager.default.removeItem(at: Self.legacySnapshotDirectory)
                guard let store,
                      let record = try? store.listScans(limit: 1).first,
                      let rows = try? store.dirSummaries(scanID: record.id) else { return nil }
                return SummaryTree.snapshot(for: record, rows: rows)
            }.value
            // A scan started meanwhile wins.
            guard let summary, tree == nil, !isScanning else { return }
            SectrLog.scan.info("Showing the stored summary of \(summary.metadata.rootDisplayPath, privacy: .public) from \(summary.metadata.timestamp, privacy: .public): \(summary.nodeCount, privacy: .public) folders")
            installSnapshot(summary)
            rescanAtLaunch()
        }
    }

    public func startScan(target: ScanTarget, workers: Int = 8, qos: ScanQoS = .userInitiated) {
        guard !Self.isDemo else {
            lastActionMessage = "This is the demo Mac: scanning is off."
            return
        }
        #if APP_STORE
        let resolvedTarget: ScanTarget
        switch target {
        case .macintoshHD:
            if let granted = bookmarks.grantedLocations.first?.url {
                bookmarks.ensureAccess(for: granted)
                resolvedTarget = .folder(granted)
            } else {
                statusBanner = "Choose a folder or volume to scan."
                return
            }
        case .folder(let url):
            _ = bookmarks.saveAndActivate(url: url)
            resolvedTarget = .folder(url)
        }
        let skipTCC = false
        #else
        let resolvedTarget = target
        let skipTCC = true
        #endif

        cancelActiveScan()

        // Keep the previous tree (and its watcher) until the new scan succeeds, so Cancel or a
        // failed scan leaves the user with their last result instead of an empty window.
        searchResults = []
        requiresFullRescanAlert = false
        statusBanner = nil

        let token = ScanCancellationToken()
        activeCancellation = token
        isScanning = true
        isBackgroundThrottledScan = (qos == .backgroundThrottled)
        scanProgress = nil

        let preflightRoot: String? = {
            if case .folder(let url) = resolvedTarget { return url.standardizedFileURL.path }
            return nil
        }()
        let runPreflight = !skipTCC && qos != .backgroundThrottled
        SectrLog.scan.info("Scan requested: target=\(preflightRoot ?? "Macintosh HD", privacy: .public) workers=\(workers, privacy: .public) qos=\(String(describing: qos), privacy: .public) skipTCC=\(skipTCC, privacy: .public)")

        Task {
            // Touch protected folders one at a time before workers start, so macOS consent prompts
            // appear up front instead of silently blocking a worker thread mid-scan.
            if runPreflight, let root = preflightRoot {
                for target in Permissions.tccPreflightTargets(scanRoot: root) {
                    guard !token.isCancelled else { break }
                    scanPreflightMessage = "Waiting for macOS permission to read \(target.label)…"
                    let waitStart = ContinuousClock.now
                    let path = target.path
                    let readable = await Task.detached(priority: .userInitiated) {
                        Permissions.preflightAccess(path: path)
                    }.value
                    SectrLog.scan.info("Preflight \(target.label, privacy: .public) (\(path, privacy: .public)): \(readable ? "readable" : "denied", privacy: .public) after \(SectrLog.elapsedMs(since: waitStart), privacy: .public) ms")
                }
                scanPreflightMessage = nil
            }
            guard !token.isCancelled else { return }

            let scanStart = ContinuousClock.now
            let scanner = LocalAPFSScanner()
            let options = ScanOptions(
                workerCount: workers,
                skipTCCProtectedWhenNoFDA: skipTCC,
                enableCloneAccounting: true,
                includeTelemetryVirtualSlices: true,
                qos: qos
            )
            do {
                let snapshot = try await scanner.scan(
                    target: resolvedTarget,
                    options: options,
                    cancellation: token
                ) { [weak self] prog in
                    Task { @MainActor in
                        self?.scanProgress = prog
                    }
                }
                // A newer scan may have started while this one was finishing.
                guard !token.isCancelled, activeCancellation === token else { return }
                SectrLog.scan.info("Scan finished: \(snapshot.nodeCount, privacy: .public) entries, \(snapshot.metadata.inaccessibleCount, privacy: .public) inaccessible, \(SectrLog.elapsedMs(since: scanStart), privacy: .public) ms")

                approximatePurgeableBytes = nil
                installSnapshot(snapshot)
                lastScanTarget = resolvedTarget
                isScanning = false
                isBackgroundThrottledScan = false
                activeCancellation = nil

                // Record the folder summary in SQLite (the only persistence) off the main actor.
                if let store = self.snapshotStore {
                    Task {
                        let saved = await Task.detached(priority: .utility) {
                            (try? store.record(snapshot: snapshot, scanKind: .full)) != nil
                        }.value
                        if saved { refreshStoredScansAndDiff() }
                    }
                }

                // Query approximate purgeable space off-thread after scan (never on menu bar fast path).
                if snapshot.metadata.isFullDataVolume {
                    Task.detached(priority: .utility) { [weak self] in
                        let purgeable = VolumeTelemetry.approximatePurgeableBytes()
                        await MainActor.run { [weak self] in
                            self?.approximatePurgeableBytes = purgeable
                        }
                    }
                }
            } catch {
                let isProviderCancel: Bool = {
                    if let providerError = error as? StorageProviderError, case .cancelled = providerError { return true }
                    return false
                }()
                let wasCancelled = (error is CancellationError) || token.isCancelled || isProviderCancel
                let reasonText = wasCancelled ? "cancelled" : error.localizedDescription
                SectrLog.scan.info("Scan ended early: \(reasonText, privacy: .public)")
                // Only touch shared state if this scan is still the current one; otherwise a newer
                // scan owns isScanning / activeCancellation and must keep them.
                guard activeCancellation === token || activeCancellation == nil else { return }
                isScanning = false
                isBackgroundThrottledScan = false
                activeCancellation = nil
                lastActionMessage = wasCancelled
                    ? (tree == nil ? "Scan cancelled." : "Scan cancelled. Showing your previous results.")
                    : "Scan failed: \(error.localizedDescription)"
            }
        }
    }

    /// Rescans whatever produced the tree on screen (falls back to Macintosh HD / the first saved location).
    public func rescan() {
        activeTab = .explorer
        if let target = lastScanTarget {
            #if APP_STORE
            if case .folder(let url) = target,
               let saved = bookmarks.grantedLocations.first(where: { $0.url.standardizedFileURL.path == url.standardizedFileURL.path }) {
                startScan(target: .folder(saved.url))
                return
            }
            #endif
            startScan(target: target)
        } else {
            startScan(target: .macintoshHD)
        }
    }

    /// Human-readable name of the rescan target, e.g. "Rescan olixstudios".
    public var rescanTitle: String {
        guard let target = lastScanTarget else {
            return isAppStoreEdition ? "Rescan" : "Rescan Macintosh HD"
        }
        switch target {
        case .macintoshHD:
            return "Rescan Macintosh HD"
        case .folder(let url):
            return "Rescan \(url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent)"
        }
    }

    public func cancelActiveScan() {
        activeCancellation?.cancel()
        activeCancellation = nil
        scanPreflightMessage = nil
        isScanning = false
        isBackgroundThrottledScan = false
    }

    // MARK: - Demo Mac (`--demo`), for screenshots

    /// `--demo`: Sectr shows an invented Mac (`DemoDisk`) instead of this one. Its scan history is a
    /// temporary database seeded with four earlier demo weeks, and nothing on this Mac is scanned, moved or
    /// queried (no rescan, no Trash, no Ollama). Used to take README and App Store screenshots.
    nonisolated public static let isDemo = CommandLine.arguments.contains("--demo")

    /// The demo Mac's disk instead of this one's, for the sidebar orb and the menu bar.
    public var demoCapacity: VolumeCapacity? { Self.isDemo ? DemoDisk.capacity : nil }

    private static func makeDemoStore() -> SnapshotStore? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SectrDemo", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let store = try? SnapshotStore(databaseURL: directory.appendingPathComponent("snapshots.sqlite")) else { return nil }
        for week in 0..<4 { _ = try? store.record(snapshot: DemoDisk.snapshot(week: week), scanKind: .full) }
        return store
    }

    private func installDemo() {
        let snapshot = DemoDisk.snapshot(week: 4)
        _ = try? snapshotStore?.record(snapshot: snapshot, scanKind: .full)
        installSnapshot(snapshot)
        fdaGranted = true
        // `-SectrDemoExplain /Users/alex/…` opens What Is This? for that item, for its screenshot.
        if let path = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["SectrDemoExplain"] as? String {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                if let ref = tree?.resolveRef(forDiskPath: "/System/Volumes/Data" + path) { explain(ref) }
            }
        }
    }

    /// The one automatic scan: when Sectr starts, it rescans the location it scanned last, so what's on
    /// screen is current. Nothing else rescans or refreshes on its own (see `watchesFileChanges`).
    /// In the App Store edition only a location the user still grants is rescanned, so it never prompts.
    private func rescanAtLaunch() {
        guard !isScanning, let target = lastScanTarget else { return }
        guard Settings.isOn(Settings.Key.rescanAtLaunch) else {
            SectrLog.scan.info("No rescan at launch: turned off in Settings")
            return
        }
        // For development: launch on the stored summary without scanning (`open … --args --no-launch-scan`).
        if CommandLine.arguments.contains("--no-launch-scan") { return }
        #if APP_STORE
        guard case .folder(let url) = target,
              bookmarks.grantedLocations.contains(where: { $0.url.standardizedFileURL.path == url.standardizedFileURL.path })
        else {
            SectrLog.scan.info("No rescan at launch: the last location is no longer granted")
            return
        }
        #endif
        SectrLog.scan.info("Rescanning the last location at launch")
        rescan()
    }

    private func installSnapshot(_ snapshot: DiskSnapshot) {
        if snapshot.metadata.scanRootPath.hasPrefix("/") && !snapshot.metadata.isSummary {
            self.lastLocalSnapshot = snapshot
            // The audit report holds node indices into the previous local snapshot.
            self.crossAuditReport = nil
        }
        fsWatcher?.stop()
        fsWatcher = nil
        pendingChangedDirs.removeAll()
        pendingRecursiveDirs.removeAll()

        self.tree = FileTree(snapshot: snapshot)
        let root = snapshot.rootRef
        self.zoomRoot = root
        self.breadcrumbs = [root]
        self.selectedRef = root
        #if !APP_STORE
        self.fdaGranted = snapshot.metadata.fdaGranted
        #endif
        if lastScanTarget == nil, snapshot.metadata.scanRootPath.hasPrefix("/") {
            lastScanTarget = snapshot.metadata.isFullDataVolume
                ? .macintoshHD
                : .folder(URL(fileURLWithPath: snapshot.metadata.scanRootPath, isDirectory: true))
        }
        devBloatFindings = []
        refreshDevBloat()

        stalePaths = []
        processedEventID = snapshot.metadata.lastFSEventID
        updateWatcher()
    }

    // MARK: - Navigation

    public func drillDown(to ref: NodeRef) {
        guard let tree, let node = tree.node(at: ref) else { return }
        guard node.isDirectory else {
            selectedRef = ref
            return
        }
        zoomRoot = ref
        selectedRef = ref
        rebuildBreadcrumbs(to: ref)
    }

    /// Open Storage on the folder that holds `ref` and select it, so it can be seen among its neighbours.
    public func showInStorage(_ ref: NodeRef) {
        guard let tree else { return }
        activeTab = .explorer
        let parent = tree.parentRef(of: ref) ?? ref
        zoomRoot = parent
        rebuildBreadcrumbs(to: parent)
        selectedRef = ref
    }

    /// Arrow keys: move the selection through the items a chart is showing, in its order (biggest first).
    /// With nothing selected the first press picks the first (Down/Right) or last (Up/Left) item.
    public func moveSelection(by step: Int, among refs: [NodeRef]) {
        guard !refs.isEmpty else { return }
        // A click can select something nested inside one of the items; step from the item that holds it.
        var anchor = selectedRef
        while let candidate = anchor, !refs.contains(candidate) { anchor = tree?.parentRef(of: candidate) }
        if let anchor, let index = refs.firstIndex(of: anchor) {
            selectedRef = refs[max(0, min(refs.count - 1, index + step))]
        } else {
            selectedRef = step > 0 ? refs.first : refs.last
        }
    }

    /// Return: open the selected folder, like a double click.
    public func openSelection() {
        guard let tree, let selected = selectedRef, selected != zoomRoot,
              tree.node(at: selected)?.isDirectory == true else { return }
        drillDown(to: selected)
    }

    /// Esc: first let go of the selection, then step up a folder. Cmd-Up always steps up.
    public func escape() {
        if let selected = selectedRef, let zoom = zoomRoot, selected != zoom {
            selectedRef = zoom
        } else {
            stepUp()
        }
    }

    public func stepUp() {
        guard breadcrumbs.count > 1 else { return }
        let target = breadcrumbs[breadcrumbs.count - 2]
        drillDown(to: target)
    }

    private func rebuildBreadcrumbs(to target: NodeRef) {
        guard let tree else { return }
        var chain: [NodeRef] = []
        var cursor: NodeRef? = target
        while let cur = cursor {
            chain.append(cur)
            cursor = tree.parentRef(of: cur)
        }
        breadcrumbs = chain.reversed()
    }

    // MARK: - Search

    private func scheduleSearch() {
        searchTask?.cancel()
        searchCancellation?.cancel()
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let tree else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        let token = ScanCancellationToken()
        searchCancellation = token
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            // The walk runs detached; the token lets the next keystroke stop it early.
            let results = await Task.detached(priority: .userInitiated) {
                ArenaSearch.search(query: q, in: tree, limit: 150, cancellation: token)
            }.value
            guard !Task.isCancelled, !token.isCancelled else { return }
            self.searchResults = results
            self.isSearching = false
        }
    }

    // MARK: - Review List & Trash Actions

    public func addToReviewList(_ ref: NodeRef) {
        guard let tree else { return }
        let canon = ref
        guard let node = tree.node(at: canon), !node.isVirtual else { return }
        let diskPath = tree.fullDiskPath(for: canon)
        if reviewItems.contains(where: { $0.diskPath == diskPath }) { return }
        if tree.metadata.isSummary {
            lastActionMessage = "This is the summary of your last scan. Rescan to add items to the Review List."
            return
        }
        if let reason = DeletionGuard.protectionReason(forPath: diskPath, ownDataDirectories: Self.ownDataExclusionPaths) {
            SectrLog.trash.notice("Blocked from Review List: \(diskPath, privacy: .public) (\(reason, privacy: .public))")
            lastActionMessage = "\(tree.name(of: canon)) can't be removed: it's \(reason)."
            return
        }
        // Already covered by a staged parent folder: staging it again would double-count its size
        // and the second move would fail once the parent is in the Trash.
        if let parent = reviewItems.first(where: { Self.isPath(diskPath, inside: $0.diskPath) }) {
            lastActionMessage = "\(tree.name(of: canon)) is already in the Review List via \(parent.name)."
            return
        }
        // Staging a parent replaces any of its children that were staged earlier.
        let replacedChildren = reviewItems.filter { Self.isPath($0.diskPath, inside: diskPath) }
        reviewItems.removeAll { Self.isPath($0.diskPath, inside: diskPath) }

        reviewItems.append(
            ReviewItem(
                ref: canon,
                name: tree.name(of: canon),
                diskPath: diskPath,
                displayPath: tree.displayPath(for: canon),
                allocatedSize: tree.allocatedSize(of: canon),
                isDataless: node.isDataless || node.isDatalessDir
            )
        )
        // The panel stays closed so it never covers what you are working on; the Review List capsule
        // shows the new count and the status line says what was added.
        lastActionMessage = replacedChildren.isEmpty
            ? "Added \(tree.name(of: canon)) to the Review List."
            : "Added \(tree.name(of: canon)) to the Review List, replacing \(replacedChildren.count) item(s) already inside it."
    }

    /// Stages by disk path, so a list that was refreshed (or a tree swap that changed refs)
    /// can never stage a different row than the one the user clicked.
    public func addToReviewList(diskPath: String) {
        guard let tree else { return }
        guard let ref = tree.resolveRef(forDiskPath: diskPath) else {
            lastActionMessage = "That item changed on disk. Rescan to stage it."
            SectrLog.trash.notice("Stage by path failed, not in tree: \(diskPath, privacy: .public)")
            return
        }
        addToReviewList(ref)
    }

    nonisolated static func isPath(_ path: String, inside parent: String) -> Bool {
        let p = DeletionGuard.normalize(path)
        let q = DeletionGuard.normalize(parent)
        return p != q && p.hasPrefix(q == "/" ? "/" : q + "/")
    }

    /// Items in the Review List that live in iCloud Drive or a cloud-storage provider folder.
    public var cloudReviewItems: [ReviewItem] {
        reviewItems.filter { DeletionGuard.isCloudSynced(path: $0.diskPath) }
    }

    /// Opens the confirmation sheet. The only way to reach `recycleReviewItems()` from the UI.
    public func requestMoveToTrash() {
        guard !reviewItems.isEmpty else { return }
        isConfirmingTrash = true
    }

    public func removeReviewItem(_ id: UUID) {
        reviewItems.removeAll { $0.id == id }
    }

    public func clearReviewList() {
        reviewItems.removeAll()
    }

    public func recycleReviewItems() {
        guard !reviewItems.isEmpty else { return }
        guard !Self.isDemo else {
            isConfirmingTrash = false
            lastActionMessage = "This is the demo Mac: nothing was moved."
            return
        }
        // Re-check at the last moment, in case an item reached the list some other way.
        let ownData = Self.ownDataExclusionPaths
        let blocked = reviewItems.filter { DeletionGuard.protectionReason(forPath: $0.diskPath, ownDataDirectories: ownData) != nil }
        for item in blocked {
            SectrLog.trash.notice("Refused to trash protected item: \(item.diskPath, privacy: .public)")
        }
        let itemsToTrash = reviewItems.filter { item in !blocked.contains { $0.id == item.id } }
        guard !itemsToTrash.isEmpty else {
            lastActionMessage = "Nothing was moved: every item in the Review List is protected."
            return
        }
        let paths = itemsToTrash.map(\.diskPath)
        SectrLog.trash.info("Moving \(paths.count, privacy: .public) item(s) to Trash: \(paths.joined(separator: " | "), privacy: .public)")

        isConfirmingTrash = false
        Task {
            let result = await FileActions.moveToTrash(paths: paths)
            let failedSet = Set(result.failedPaths.map(\.path))
            let trashedSet = Set(itemsToTrash.map(\.diskPath).filter { !failedSet.contains($0) })
            lastTrashedItems = result.trashedItems
            for failure in result.failedPaths {
                SectrLog.trash.error("Trash failed for \(failure.path, privacy: .public): \(failure.error, privacy: .public)")
            }

            reviewItems.removeAll { trashedSet.contains($0.diskPath) }
            devBloatFindings.removeAll { trashedSet.contains($0.diskPath) }
            lastActionMessage = result.advisoryMessage
            undoableMessage = result.advisoryMessage

            // Move the trashed subtrees into ~/.Trash inside the tree (no rescan), or just drop
            // them when the Trash isn't part of the scan.
            let moves = result.trashedItems.map { (from: $0.originalPath, to: $0.trashedURL.path) }
            enqueueTreeUpdate("Move to Trash", refreshDevBloatNow: true) { base in
                TreeUpdatePlan(await TreeRefresher.moveEdits(in: base, moves: moves))
            }
        }
    }

    /// Moves the items from the most recent Trash action back to where they were.
    public func undoLastTrash() {
        let items = lastTrashedItems
        guard !items.isEmpty else { return }
        lastTrashedItems = []
        Task {
            let result = await FileActions.putBack(items)
            SectrLog.trash.info("Put back \(result.restored.count, privacy: .public) item(s); \(result.failed.count, privacy: .public) failed")
            // Refresh the folders the items went back to, and ~/.Trash, so sizes and
            // Dev & AI Bloat include the restored items again.
            let moves = result.restoredItems.map { (from: $0.trashedURL.path, to: $0.originalPath) }
            enqueueTreeUpdate("Put Back", refreshDevBloatNow: true) { base in
                TreeUpdatePlan(await TreeRefresher.moveEdits(in: base, moves: moves))
            }
            if result.failed.isEmpty {
                lastActionMessage = "Put back \(result.restored.count) item(s)."
            } else {
                lastTrashedItems = result.failed
                undoableMessage = "Put back \(result.restored.count) item(s). \(result.failed.count) couldn't be moved back: open the Trash in Finder and use Put Back."
                lastActionMessage = "Put back \(result.restored.count) item(s). \(result.failed.count) couldn't be moved back: open the Trash in Finder and use Put Back."
            }
        }
    }

    public func evictLocalCopy(_ ref: NodeRef) {
        guard let tree else { return }
        let path = tree.fullDiskPath(for: ref)
        do {
            try FileActions.evictLocalCopy(path: path)
            lastActionMessage = "Requested iCloud eviction for \(tree.name(of: ref))."
            let parentPath = (path as NSString).deletingLastPathComponent
            enqueueTreeUpdate("Evict local copy", refreshDevBloatNow: false) { base in
                guard let idx = base.resolveIndex(forDiskPath: parentPath) else { return TreeUpdatePlan() }
                return TreeUpdatePlan(await TreeRefresher.oneLevelEdits(in: base, directory: idx))
            }
        } catch {
            lastActionMessage = "Could not evict item: \(error.localizedDescription)"
        }
    }

    // MARK: - Tree updates (immutable snapshot swapping)

    /// What a queued tree update changes. Everything besides `edits` is applied only when the
    /// tree it was computed against is still on screen, so a newer full scan never inherits
    /// marks or messages from an older tree.
    struct TreeUpdatePlan {
        var edits: [SnapshotSplicer.Edit] = []
        var markStale: [String] = []
        var clearStaleInside: String?
        /// Replaces `lastActionMessage` when `updatesMessage` is true.
        var message: String?
        var updatesMessage = false

        init(edits: [SnapshotSplicer.Edit] = []) {
            self.edits = edits
        }

        init(_ refresh: TreeRefresher.RefreshResult) {
            self.edits = refresh.edits
            self.markStale = refresh.tooLarge
        }
    }

    /// Queues a change to the tree on screen. Updates run one at a time: `makePlan` computes
    /// splice edits against the current snapshot (scanning off the main actor), the splice runs
    /// detached, and the result is swapped in, unless a full scan replaced the tree meanwhile.
    private func enqueueTreeUpdate(
        _ label: String,
        refreshDevBloatNow: Bool,
        makePlan: @escaping @MainActor (DiskSnapshot) async -> TreeUpdatePlan
    ) {
        let previous = treeUpdateTail
        treeUpdateTail = Task { [weak self] in
            await previous?.value
            await self?.runTreeUpdate(label, refreshDevBloatNow: refreshDevBloatNow, makePlan: makePlan)
        }
    }

    private func runTreeUpdate(
        _ label: String,
        refreshDevBloatNow: Bool,
        makePlan: @MainActor (DiskSnapshot) async -> TreeUpdatePlan
    ) async {
        guard let base = tree?.snapshot else { return }
        let start = ContinuousClock.now
        let plan = await makePlan(base)
        guard tree?.arenaID == base.arenaID else {
            SectrLog.tree.info("\(label, privacy: .public): dropped, the tree was replaced meanwhile")
            if plan.updatesMessage { lastActionMessage = nil }
            return
        }
        if !plan.edits.isEmpty {
            let edits = plan.edits
            let spliced = await Task.detached(priority: .userInitiated) {
                SnapshotSplicer.apply(edits, to: base)
            }.value
            guard tree?.arenaID == base.arenaID else {
                SectrLog.tree.info("\(label, privacy: .public): dropped, the tree was replaced meanwhile")
                if plan.updatesMessage { lastActionMessage = nil }
                return
            }
            if spliced.arenaID != base.arenaID {
                swapTree(spliced, refreshDevBloatNow: refreshDevBloatNow)
                SectrLog.tree.info("\(label, privacy: .public): \(edits.count, privacy: .public) edit(s), \(spliced.nodeCount, privacy: .public) entries, \(SectrLog.elapsedMs(since: start), privacy: .public) ms")
            }
        }
        if let path = plan.clearStaleInside {
            clearStale(inside: path)
        }
        markStale(plan.markStale)
        if plan.updatesMessage {
            lastActionMessage = plan.message
        }
    }

    /// Installs an updated snapshot of the same scan and carries navigation, selection, the
    /// Review List and search over by path.
    private func swapTree(_ snapshot: DiskSnapshot, refreshDevBloatNow: Bool) {
        let oldTree = tree
        let zoomPath = oldTree.flatMap { t in zoomRoot.map { t.fullDiskPath(for: $0) } }
        let selectedPath = oldTree.flatMap { t in selectedRef.map { t.fullDiskPath(for: $0) } }

        let newTree = FileTree(snapshot: snapshot)
        tree = newTree
        // While a cross-location audit report exists it holds node indices into the scanned
        // snapshot, so that one stays; otherwise follow the tree so the old arrays are freed.
        if crossAuditReport == nil && !snapshot.metadata.isSummary {
            lastLocalSnapshot = snapshot
        }

        let zoom = zoomPath
            .flatMap { snapshot.nearestExistingIndex(forDiskPath: $0) }
            .map { newTree.ref($0) } ?? newTree.rootRef
        zoomRoot = zoom
        rebuildBreadcrumbs(to: zoom)
        selectedRef = selectedPath.flatMap { newTree.resolveRef(forDiskPath: $0) } ?? zoom

        for i in reviewItems.indices {
            if let ref = newTree.resolveRef(forDiskPath: reviewItems[i].diskPath) {
                reviewItems[i].ref = ref
                reviewItems[i].allocatedSize = newTree.allocatedSize(of: ref)
            }
        }
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            scheduleSearch()
        }
        if refreshDevBloatNow {
            devBloatRefreshTask?.cancel()
            refreshDevBloat()
        } else {
            scheduleDevBloatRefresh()
        }
    }

    // MARK: - FSEvents: refresh small changes, mark the rest "Changed since scan"

    /// Called by the main window. Watching only while it's open saves energy; on reopen the
    /// watcher replays what happened meanwhile from `processedEventID`.
    public func setMainWindowVisible(_ visible: Bool) {
        guard visible != isMainWindowVisible else { return }
        isMainWindowVisible = visible
        updateWatcher()
    }

    /// Off: the tree on screen changes only when you scan, rescan, refresh a folder or act on it in
    /// Sectr (Move to Trash, Put Back, evict), never because files changed behind it. Sectr rescans
    /// the last location when it starts instead. The watcher code stays for if this comes back.
    static let watchesFileChanges = false

    private func updateWatcher() {
        let root = tree?.metadata.scanRootPath ?? ""
        let shouldWatch = Self.watchesFileChanges && isMainWindowVisible && root.hasPrefix("/") && processedEventID > 0
        guard shouldWatch else {
            if let watcher = fsWatcher {
                watcher.stop()
                fsWatcher = nil
                SectrLog.fsevents.info("Watcher paused at event \(self.processedEventID, privacy: .public)")
            }
            return
        }
        guard fsWatcher == nil else { return }
        let watcher = FSEventsWatcher(rootPath: root, excludedPaths: Self.ownDataExclusionPaths) { [weak self] batch in
            Task { @MainActor in
                self?.handleFSEventBatch(batch)
            }
        }
        watcher.start(sinceEventID: processedEventID)
        fsWatcher = watcher
    }

    private func handleFSEventBatch(_ batch: FSEventBatch) {
        let sample = (Array(batch.recursiveScanPaths) + Array(batch.changedDirectoryPaths)).prefix(5).joined(separator: " | ")
        SectrLog.fsevents.info("Batch: \(batch.changedDirectoryPaths.count, privacy: .public) changed, \(batch.recursiveScanPaths.count, privacy: .public) recursive, fullRescan=\(batch.requiresFullRescan, privacy: .public), event \(batch.latestEventID, privacy: .public): \(sample, privacy: .public)")
        processedEventID = max(processedEventID, batch.latestEventID)

        if batch.requiresFullRescan {
            requiresFullRescanAlert = true
            return
        }
        guard let tree else { return }
        let paths = batch.changedDirectoryPaths.union(batch.recursiveScanPaths)

        // A summary has no files to refresh, and a huge batch would mean minutes of rescanning:
        // mark the top-level folders that changed instead.
        if tree.metadata.isSummary || paths.count > Self.autoRefreshBatchLimit {
            markStale(paths.compactMap { tree.snapshot.topLevelPath(forDiskPath: $0) })
            return
        }

        pendingChangedDirs.formUnion(batch.changedDirectoryPaths)
        pendingRecursiveDirs.formUnion(batch.recursiveScanPaths)
        // Batches that arrive while an update is queued or running are merged into the next one.
        guard !isFSEventUpdateQueued else { return }
        isFSEventUpdateQueued = true
        enqueueTreeUpdate("FSEvents refresh", refreshDevBloatNow: false) { [weak self] base in
            guard let self else { return TreeUpdatePlan() }
            self.isFSEventUpdateQueued = false
            let changed = self.pendingChangedDirs
            let recursive = self.pendingRecursiveDirs
            self.pendingChangedDirs.removeAll()
            self.pendingRecursiveDirs.removeAll()
            return TreeUpdatePlan(await TreeRefresher.fsEventEdits(
                in: base, changed: changed, recursive: recursive,
                descendantLimit: Self.autoRefreshDescendantLimit,
                knownTooLarge: self.stalePaths
            ))
        }
    }

    private func markStale<S: Sequence>(_ paths: S) where S.Element == String {
        var updated = stalePaths
        updated.formUnion(paths)
        if updated.count > Self.maxStalePaths, let snapshot = tree?.snapshot {
            updated = Set(updated.compactMap { snapshot.topLevelPath(forDiskPath: $0) })
        }
        if updated != stalePaths {
            stalePaths = updated
            SectrLog.fsevents.info("\(updated.count, privacy: .public) folder(s) marked as changed since the scan")
        }
    }

    private func clearStale(inside path: String) {
        stalePaths = stalePaths.filter { !($0 == path || Self.isPath($0, inside: path)) }
    }

    /// `true` when `ref`, or a folder inside it, changed since the scan and wasn't refreshed.
    /// Constant time per row: marked paths and all their parent folders are precomputed.
    public func isStale(_ ref: NodeRef) -> Bool {
        guard !stalePaths.isEmpty, let tree else { return false }
        let path = tree.fullDiskPath(for: ref)
        return stalePaths.contains(path) || staleAncestors.contains(path)
    }

    /// `true` when something at or around `ref` changed: inside it, or one of its ancestors
    /// (changes there may include it).
    public func hasStaleChanges(around ref: NodeRef) -> Bool {
        guard !stalePaths.isEmpty, let tree else { return false }
        let path = tree.fullDiskPath(for: ref)
        if stalePaths.contains(path) || staleAncestors.contains(path) { return true }
        return Self.ancestorPaths(of: [path]).contains { stalePaths.contains($0) }
    }

    /// `true` when the scan root itself is marked: the change could be anywhere, so only a
    /// rescan clears it.
    public var isScanRootStale: Bool {
        guard let root = tree?.metadata.scanRootPath else { return false }
        return stalePaths.contains(root)
    }

    nonisolated static func ancestorPaths(of paths: Set<String>) -> Set<String> {
        var out = Set<String>()
        for path in paths {
            var cursor = (path as NSString).deletingLastPathComponent
            while !cursor.isEmpty, out.insert(cursor).inserted, cursor != "/" {
                cursor = (cursor as NSString).deletingLastPathComponent
            }
        }
        return out
    }

    /// Rescans one folder and swaps it into the tree. Refreshing the scan root is a full rescan.
    public func refreshFolder(_ ref: NodeRef) {
        guard let tree, !tree.metadata.isSummary, let node = tree.node(at: ref), node.isDirectory, !node.isVirtual else {
            rescan()
            return
        }
        if ref == tree.rootRef {
            rescan()
            return
        }
        if node.flags.contains(.isMountPoint) {
            lastActionMessage = "\(tree.name(of: ref)) is another volume. Choose it in the Open panel to scan it."
            return
        }
        let path = tree.fullDiskPath(for: ref)
        lastActionMessage = "Refreshing \(tree.name(of: ref))…"
        let name = tree.name(of: ref)
        enqueueTreeUpdate("Refresh \(path)", refreshDevBloatNow: true) { base in
            // An explicit refresh has no size limit.
            var plan = TreeUpdatePlan()
            plan.updatesMessage = true
            if let idx = base.resolveIndex(forDiskPath: path) {
                plan.edits = await TreeRefresher.subtreeEdit(in: base, at: idx, userInitiated: true).edits
            }
            if plan.edits.isEmpty {
                plan.message = "Couldn't refresh \(name). Rescan to update it."
            } else {
                plan.clearStaleInside = path
            }
            return plan
        }
    }

    /// Coalesces Dev & AI Bloat refreshes after live changes: at most one walk a minute. A walk of a large
    /// tree takes seconds of CPU, and live changes can arrive every few seconds on a busy disk.
    private func scheduleDevBloatRefresh(after delay: Duration = .seconds(3)) {
        devBloatRefreshTask?.cancel()
        var wait = delay
        if let last = lastDevBloatWalk {
            let since = ContinuousClock.now - last
            if since < Self.devBloatMinimumInterval { wait = max(delay, Self.devBloatMinimumInterval - since) }
        }
        devBloatRefreshTask = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            refreshDevBloat()
        }
    }

    // MARK: - Snapshot Diffing & Dev/AI Bloat

    public var totalReclaimableBloatBytes: UInt64 {
        devBloatFindings
            .filter { !$0.excludedByDefault }
            .reduce(0) { $0 &+ $1.allocatedSize }
    }

    /// Reloads the scan list and the latest Growth Diff. SQLite work runs off the main actor.
    public func refreshStoredScansAndDiff() {
        guard let store = snapshotStore else { return }
        storedScansGeneration &+= 1
        let generation = storedScansGeneration
        Task {
            let scans = await Task.detached(priority: .utility) {
                (try? store.listScans(limit: 50)) ?? []
            }.value
            guard generation == storedScansGeneration else { return }
            storedScans = scans
            if let newest = scans.first,
               let prior = scans.dropFirst().first(where: { $0.rootPath == newest.rootPath }) {
                computeDiff(baselineID: prior.id, currentID: newest.id)
            } else {
                latestGrowthHeadline = nil
            }
        }
    }

    public func computeDiff(baselineID: Int64, currentID: Int64) {
        guard let store = snapshotStore,
              let baseline = storedScans.first(where: { $0.id == baselineID }),
              let current = storedScans.first(where: { $0.id == currentID }) else {
            return
        }
        diffGeneration &+= 1
        let generation = diffGeneration
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                try? store.diff(baseline: baseline, current: current)
            }.value
            guard let report, generation == diffGeneration else { return }
            applyDiffReport(report)
        }
    }

    private func applyDiffReport(_ report: SnapshotDiffReport) {
        diffReport = report
        if let topGrower = report.entries.first(where: { $0.isGrowth }) {
            latestGrowthHeadline = "\(topGrower.relativePath): \(topGrower.formattedDelta)"
        } else {
            latestGrowthHeadline = "Net \(SizeFormatter.signedString(fromDelta: report.totalDeltaBytes))"
        }
    }

    public func refreshDevBloat() {
        guard let tree, !tree.metadata.isSummary else {
            devBloatFindings = []
            ollamaModels = []
            return
        }
        // Generation tag: only the newest refresh may publish, so a slow older walk can't
        // overwrite newer results.
        devBloatGeneration &+= 1
        let generation = devBloatGeneration
        lastDevBloatWalk = .now
        Task.detached(priority: .utility) { [weak self] in
            let bloatStart = ContinuousClock.now
            let findings = DevBloatScanner.scan(tree: tree)
            SectrLog.devBloat.info("Dev & AI Bloat refresh #\(generation, privacy: .public): \(findings.count, privacy: .public) findings in \(SectrLog.elapsedMs(since: bloatStart), privacy: .public) ms")
            let hasOllama = findings.contains { $0.ruleName == "Ollama Local Models" }
            // The demo Mac lists invented models; asking Ollama would show this Mac's real ones.
            let models = !hasOllama ? [] : Self.isDemo ? DemoDisk.ollamaModels : await DevBloatScanner.fetchOllamaModels()
            await MainActor.run { [weak self] in
                guard let self, self.devBloatGeneration == generation else { return }
                self.devBloatFindings = Self.stableMerge(old: self.devBloatFindings, new: findings)
                self.ollamaModels = models
            }
        }
    }

    /// Keeps rows that were already on screen in the same order (so nothing moves under the
    /// pointer) and appends new findings, largest first. Sizes still update in place.
    nonisolated static func stableMerge(old: [DevBloatFinding], new: [DevBloatFinding]) -> [DevBloatFinding] {
        guard !old.isEmpty else { return new }
        let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [DevBloatFinding] = []
        result.reserveCapacity(new.count)
        var seen = Set<String>()
        for item in old {
            if let updated = newByID[item.id] {
                result.append(updated)
                seen.insert(item.id)
            }
        }
        let added = new.filter { !seen.contains($0.id) }.sorted { $0.allocatedSize > $1.allocatedSize }
        result.append(contentsOf: added)
        return result
    }

    public func isInReviewList(_ diskPath: String) -> Bool {
        reviewItems.contains { $0.diskPath == diskPath }
    }

    public func stageAllSafeCaches() {
        let safeItems = devBloatFindings.filter {
            !$0.excludedByDefault && $0.safetyTier == .safeCache && $0.action == .trash
        }
        let before = reviewItems.count
        for item in safeItems {
            addToReviewList(diskPath: item.diskPath)
        }
        let added = reviewItems.count - before
        if added > 0 { lastActionMessage = "Added \(added) safe cache\(added == 1 ? "" : "s") to the Review List." }
    }

    public func removeOllamaModel(_ modelName: String) {
        guard !Self.isDemo else { lastActionMessage = "This is the demo Mac: nothing was removed."; return }
        guard let exe = DevBloatScanner.resolveToolPath(candidates: [
            "/usr/local/bin/ollama",
            "/opt/homebrew/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama"
        ]) else { return }
        Task {
            let res = await DevBloatScanner.runCLICleanup(executablePath: exe, arguments: ["rm", modelName])
            self.cliCleanupResult = res
            self.ollamaModels = await DevBloatScanner.fetchOllamaModels()
        }
    }

    public func runDevCLICleanup(executablePath: String, arguments: [String]) {
        guard !Self.isDemo else { lastActionMessage = "This is the demo Mac: nothing was run."; return }
        Task {
            let res = await DevBloatScanner.runCLICleanup(executablePath: executablePath, arguments: arguments)
            self.cliCleanupResult = res
        }
    }

    // MARK: - Cloud Providers & Cross-Location Audit

    // While cloud features are off, nothing below may read or write the macOS Keychain.

    public func addS3Config(_ config: S3Credentials) {
        guard FeatureFlags.cloudAuditEnabled else { return }
        s3Configs.removeAll { $0.id == config.id }
        s3Configs.append(config)
        try? KeychainStore.save(s3Configs, account: "s3-configs-list")
    }

    public func removeS3Config(_ config: S3Credentials) {
        guard FeatureFlags.cloudAuditEnabled else { return }
        s3Configs.removeAll { $0.id == config.id }
        try? KeychainStore.save(s3Configs, account: "s3-configs-list")
    }

    public func scanS3(_ config: S3Credentials) {
        cancelActiveScan()
        fsWatcher?.stop()
        fsWatcher = nil

        let token = ScanCancellationToken()
        activeCancellation = token
        isScanning = true
        scanProgress = nil
        statusBanner = nil

        Task {
            let provider = S3Provider(credentials: config)
            do {
                let res = try await provider.scanWithHashes(cancellation: token) { [weak self] prog in
                    Task { @MainActor in
                        self?.scanProgress = prog
                    }
                }
                guard !token.isCancelled else { return }
                let checksums = res.singlePartETags.mapValues {
                    CloudChecksum(md5Hex: $0, sha256Hex: nil, remoteID: "")
                }
                self.lastCloudSnapshot = res.snapshot
                self.lastCloudSourceName = provider.displayName
                self.lastCloudChecksums = checksums
                self.lastS3HiddenBilling = res.hiddenBilling
                installSnapshot(res.snapshot)
                self.isScanning = false
                self.activeCancellation = nil
                await runCrossAuditIfReady()
            } catch {
                self.isScanning = false
                self.activeCancellation = nil
                self.lastActionMessage = error.localizedDescription
            }
        }
    }

    public func signInGoogleDrive(clientID: String, redirectScheme: String = "com.olixstudios.Sectr") {
        guard FeatureFlags.cloudAuditEnabled else { return }
        Task {
            do {
                let tokens = try await GoogleDriveProvider.authorizeInteractive(
                    clientID: clientID,
                    redirectScheme: redirectScheme
                )
                self.googleDriveTokens = tokens
                self.lastActionMessage = "Signed in to Google Drive."
            } catch {
                self.lastActionMessage = error.localizedDescription
            }
        }
    }

    public func disconnectGoogleDrive() {
        guard FeatureFlags.cloudAuditEnabled else { return }
        KeychainStore.delete(account: GoogleDriveProvider.keychainAccount)
        googleDriveTokens = nil
    }

    public func scanGoogleDrive() {
        guard FeatureFlags.cloudAuditEnabled else { return }
        guard let tokens = googleDriveTokens else { return }
        cancelActiveScan()
        fsWatcher?.stop()
        fsWatcher = nil

        let token = ScanCancellationToken()
        activeCancellation = token
        isScanning = true
        scanProgress = nil

        Task {
            let provider = GoogleDriveProvider(tokens: tokens)
            do {
                let res = try await provider.scanWithHashes(cancellation: token) { [weak self] prog in
                    Task { @MainActor in
                        self?.scanProgress = prog
                    }
                }
                guard !token.isCancelled else { return }
                self.lastCloudSnapshot = res.snapshot
                self.lastCloudSourceName = "Google Drive"
                self.lastCloudChecksums = res.checksums
                self.lastS3HiddenBilling = nil
                self.driveForDesktopDetected = res.driveForDesktopDetected
                installSnapshot(res.snapshot)
                self.isScanning = false
                self.activeCancellation = nil
                await runCrossAuditIfReady()
            } catch {
                self.isScanning = false
                self.activeCancellation = nil
                self.lastActionMessage = error.localizedDescription
            }
        }
    }

    public func runCrossAuditIfReady() async {
        guard let local = lastLocalSnapshot,
              let cloud = lastCloudSnapshot,
              let sourceName = lastCloudSourceName else {
            return
        }
        isAuditingCloud = true
        let report = await CrossAuditEngine.audit(
            localSnapshot: local,
            cloudSourceName: sourceName,
            cloudSnapshot: cloud,
            cloudChecksums: lastCloudChecksums
        )
        self.isAuditingCloud = false
        // The report holds node indices into `local`: drop it if another scan replaced it.
        guard lastLocalSnapshot?.arenaID == local.arenaID else { return }
        self.crossAuditReport = report
    }
}
