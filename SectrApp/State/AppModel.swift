import AppKit
import Foundation
import Observation
import SectrCore

public enum FeatureFlags {
    /// Cloud Sources (Google Drive / S3) & Cross-Location Audit are deferred past this release.
    public static let cloudAuditEnabled: Bool = false
}

public enum WorkspaceTab: String, CaseIterable, Sendable {
    case explorer = "Storage"
    case snapshots = "Growth Diff"
    case devBloat = "Dev & AI Bloat"
    case cloud = "Cloud & Audit"

    public static var visibleTabs: [WorkspaceTab] {
        FeatureFlags.cloudAuditEnabled
            ? [.explorer, .snapshots, .devBloat, .cloud]
            : [.explorer, .snapshots, .devBloat]
    }
}

public enum ChartColorMode: String, CaseIterable, Sendable {
    case tonal = "Tonal"
    case spectrum = "Spectrum"
    case age = "Age"
    case status = "Status"
}

public enum ChartViewMode: String, CaseIterable, Sendable {
    case sunburst = "Sunburst"
    case treemap = "Treemap"
}

public struct ReviewItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var ref: NodeRef
    public let name: String
    public let diskPath: String
    public let displayPath: String
    public let allocatedSize: UInt64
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
    public var overlay: ArenaOverlay?
    public var zoomRoot: NodeRef?
    public var breadcrumbs: [NodeRef] = []
    public var selectedRef: NodeRef?

    public var activeTab: WorkspaceTab = .explorer
    public var colorMode: ChartColorMode = .tonal
    public var chartMode: ChartViewMode = .sunburst
    public var showLogicalSizes: Bool = false

    public var storedScans: [StoredScanRecord] = []
    public var diffReport: SnapshotDiffReport?
    public var devBloatFindings: [DevBloatFinding] = []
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
    private var pendingFSEventBatches: [FSEventBatch] = []
    private var isProcessingFSEvents: Bool = false
    private var isBackgroundSummaryScanRunning: Bool = false

    nonisolated public static var snapshotStorageDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Sectr/LastSnapshot", isDirectory: true)
    }

    /// Folders Sectr itself writes to. FSEvents from these are ignored (otherwise every snapshot
    /// save triggers a refresh, an idle compaction and another save) and they can't be trashed.
    nonisolated public static var ownDataExclusionPaths: [String] {
        var urls: [URL] = [
            snapshotStorageDirectory.deletingLastPathComponent(),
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
        #if APP_STORE
        DistributionProfile.configure(.appStore)
        self.fdaGranted = true
        bookmarks.restoreSavedBookmarks()
        #else
        DistributionProfile.configure(.direct)
        self.fdaGranted = Permissions.hasFullDiskAccess()
        #endif
        self.snapshotStore = try? SnapshotStore()
        if FeatureFlags.cloudAuditEnabled {
            self.s3Configs = KeychainStore.load([S3Credentials].self, account: "s3-configs-list") ?? []
            self.googleDriveTokens = KeychainStore.load(GoogleDriveTokens.self, account: GoogleDriveProvider.keychainAccount)
            self.driveForDesktopDetected = !GoogleDriveProvider.detectDriveForDesktopDirectories().isEmpty
        }
        loadPersistedSnapshotIfPresent()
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
        #if !APP_STORE
        fdaGranted = Permissions.hasFullDiskAccess()
        #endif
    }

    public var reviewTotalBytes: UInt64 {
        reviewItems.reduce(0) { $0 &+ $1.allocatedSize }
    }

    public func effectiveSize(of ref: NodeRef) -> UInt64 {
        guard let overlay else { return 0 }
        return showLogicalSizes
            ? overlay.effectiveLogicalSize(of: ref)
            : overlay.effectiveAllocatedSize(of: ref)
    }

    // MARK: - Persistence & Scanning

    private func loadPersistedSnapshotIfPresent() {
        let dir = Self.snapshotStorageDirectory
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path) else {
            return
        }
        if let mapped = try? SnapshotPersistence.loadMapped(from: dir) {
            installSnapshot(mapped, startWatcher: true)
        }
    }

    public func startScan(target: ScanTarget, workers: Int = 8, qos: ScanQoS = .userInitiated) {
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
                installSnapshot(snapshot, startWatcher: true)
                lastScanTarget = resolvedTarget
                isScanning = false
                isBackgroundThrottledScan = false
                activeCancellation = nil

                // Persist binary arena + SQLite summary asynchronously (only clean full scans).
                let store = self.snapshotStore
                Task.detached(priority: .utility) { [weak self] in
                    try? SnapshotPersistence.save(snapshot, to: Self.snapshotStorageDirectory)
                    if let store {
                        _ = try? store.record(snapshot: snapshot, scanKind: .full)
                        await MainActor.run { [weak self] in
                            self?.refreshStoredScansAndDiff()
                        }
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
                    ? (overlay == nil ? "Scan cancelled." : "Scan cancelled. Showing your previous results.")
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

    /// Daily background scan: a low-priority, summary-only scan of the last scanned root.
    /// It records a Growth Diff entry in SQLite and never replaces the tree on screen.
    /// Returns when the scan has finished (so the scheduler's completion is reported honestly).
    public func runBackgroundIncrementalOrFullScan() async {
        guard !isScanning, !isBackgroundSummaryScanRunning else {
            SectrLog.scan.info("Background scan skipped: a scan is already running")
            return
        }
        guard let target = lastScanTarget else {
            SectrLog.scan.info("Background scan skipped: nothing scanned yet")
            return
        }
        #if APP_STORE
        // Only rescan a location the user granted; never prompt from the background.
        if case .folder(let url) = target {
            guard let saved = bookmarks.grantedLocations.first(where: {
                $0.url.standardizedFileURL.path == url.standardizedFileURL.path
            }) else {
                SectrLog.scan.info("Background scan skipped: \(url.path, privacy: .public) is no longer granted")
                return
            }
            bookmarks.ensureAccess(for: saved.url)
        }
        #endif

        isBackgroundSummaryScanRunning = true
        defer { isBackgroundSummaryScanRunning = false }
        let start = ContinuousClock.now
        SectrLog.scan.info("Background summary scan started")
        let options = ScanOptions(
            workerCount: 4,
            skipTCCProtectedWhenNoFDA: !isAppStoreEdition,
            enableCloneAccounting: true,
            includeTelemetryVirtualSlices: false,
            qos: .backgroundThrottled
        )
        do {
            let snapshot = try await LocalAPFSScanner().scan(target: target, options: options)
            if let store = snapshotStore {
                _ = try await Task.detached(priority: .background) {
                    try store.record(snapshot: snapshot, scanKind: .full)
                }.value
                refreshStoredScansAndDiff()
            }
            SectrLog.scan.info("Background summary scan finished: \(snapshot.nodeCount, privacy: .public) entries in \(SectrLog.elapsedMs(since: start), privacy: .public) ms")
        } catch {
            SectrLog.scan.error("Background summary scan failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func installSnapshot(_ snapshot: DiskSnapshot, startWatcher: Bool) {
        if snapshot.metadata.scanRootPath.hasPrefix("/") {
            self.lastLocalSnapshot = snapshot
        }
        fsWatcher?.stop()
        fsWatcher = nil
        pendingFSEventBatches.removeAll()

        let ov = ArenaOverlay(baseSnapshot: snapshot)
        self.overlay = ov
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

        if startWatcher {
            let watcher = FSEventsWatcher(
                rootPath: snapshot.metadata.scanRootPath,
                excludedPaths: Self.ownDataExclusionPaths
            ) { [weak self] batch in
                Task { @MainActor in
                    await self?.enqueueFSEventBatch(batch)
                }
            }
            watcher.start(sinceEventID: snapshot.metadata.lastFSEventID)
            self.fsWatcher = watcher
        }
    }

    // MARK: - Navigation

    public func drillDown(to ref: NodeRef) {
        guard let overlay else { return }
        let canon = overlay.canonicalRef(for: ref)
        guard let node = overlay.node(at: canon), node.isDirectory else {
            selectedRef = canon
            return
        }
        zoomRoot = canon
        selectedRef = canon
        rebuildBreadcrumbs(to: canon)
    }

    public func stepUp() {
        guard breadcrumbs.count > 1 else { return }
        let target = breadcrumbs[breadcrumbs.count - 2]
        drillDown(to: target)
    }

    private func rebuildBreadcrumbs(to target: NodeRef) {
        guard let overlay else { return }
        var chain: [NodeRef] = []
        var cursor: NodeRef? = target
        var guardCount = 0
        while let cur = cursor, guardCount < 64 {
            guardCount += 1
            chain.append(cur)
            cursor = overlay.parentRef(of: cur)
        }
        breadcrumbs = chain.reversed()
    }

    // MARK: - Search

    private func scheduleSearch() {
        searchTask?.cancel()
        searchCancellation?.cancel()
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let overlay else {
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
                ArenaSearch.search(query: q, in: overlay, limit: 150, cancellation: token)
            }.value
            guard !Task.isCancelled, !token.isCancelled else { return }
            self.searchResults = results
            self.isSearching = false
        }
    }

    // MARK: - Review List & Trash Actions

    public func addToReviewList(_ ref: NodeRef) {
        guard let overlay else { return }
        let canon = overlay.canonicalRef(for: ref)
        guard let node = overlay.node(at: canon), !node.isVirtual else { return }
        let diskPath = overlay.fullDiskPath(for: canon)
        if reviewItems.contains(where: { $0.diskPath == diskPath }) { return }
        if let reason = DeletionGuard.protectionReason(forPath: diskPath, ownDataDirectories: Self.ownDataExclusionPaths) {
            SectrLog.trash.notice("Blocked from Review List: \(diskPath, privacy: .public) (\(reason, privacy: .public))")
            lastActionMessage = "\(overlay.name(of: canon)) can't be removed: it's \(reason)."
            return
        }
        // Already covered by a staged parent folder: staging it again would double-count its size
        // and the second move would fail once the parent is in the Trash.
        if let parent = reviewItems.first(where: { Self.isPath(diskPath, inside: $0.diskPath) }) {
            lastActionMessage = "\(overlay.name(of: canon)) is already in the Review List via \(parent.name)."
            return
        }
        // Staging a parent replaces any of its children that were staged earlier.
        let replacedChildren = reviewItems.filter { Self.isPath($0.diskPath, inside: diskPath) }
        if !replacedChildren.isEmpty {
            reviewItems.removeAll { Self.isPath($0.diskPath, inside: diskPath) }
            lastActionMessage = "Replaced \(replacedChildren.count) item(s) already inside \(overlay.name(of: canon))."
        }

        reviewItems.append(
            ReviewItem(
                ref: canon,
                name: overlay.name(of: canon),
                diskPath: diskPath,
                displayPath: overlay.displayPath(for: canon),
                allocatedSize: overlay.effectiveAllocatedSize(of: canon),
                isDataless: node.isDataless || node.isDatalessDir
            )
        )
        isReviewListExpanded = true
    }

    /// Stages by disk path, so a list that was refreshed (or a compaction that changed refs)
    /// can never stage a different row than the one the user clicked.
    public func addToReviewList(diskPath: String) {
        guard let overlay else { return }
        guard let ref = overlay.resolveRef(forDiskPath: diskPath) else {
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

            if let overlay {
                let trashDiskPath = Permissions.realHomeDirectory() + "/.Trash"
                let dataTrashPath = "/System/Volumes/Data" + trashDiskPath
                let trashRef = overlay.resolveRef(forDiskPath: trashDiskPath)
                    ?? overlay.resolveRef(forDiskPath: dataTrashPath)

                for item in itemsToTrash where trashedSet.contains(item.diskPath) {
                    if let resolved = overlay.resolveRef(forDiskPath: item.diskPath) {
                        overlay.applyTrashRename(sourceRef: resolved, trashDirRef: trashRef)
                    }
                }
            }

            reviewItems.removeAll { trashedSet.contains($0.diskPath) }
            refreshDevBloat()
            lastActionMessage = result.advisoryMessage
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
            // Refresh the affected folders so sizes and Dev & AI Bloat reflect the restored items.
            if let overlay {
                var parents = Set(result.restored.map { ($0 as NSString).deletingLastPathComponent })
                parents.insert(Permissions.realHomeDirectory() + "/.Trash")
                for parent in parents {
                    if let ref = overlay.resolveRef(forDiskPath: parent)
                        ?? overlay.resolveRef(forDiskPath: "/System/Volumes/Data" + parent) {
                        try? await overlay.refreshDirectoryOneLevel(at: ref)
                    }
                }
            }
            scheduleDevBloatRefresh()
            if result.failed.isEmpty {
                lastActionMessage = "Put back \(result.restored.count) item(s)."
            } else {
                lastTrashedItems = result.failed
                lastActionMessage = "Put back \(result.restored.count) item(s). \(result.failed.count) couldn't be moved back: open the Trash in Finder and use Put Back."
            }
        }
    }

    public func evictLocalCopy(_ ref: NodeRef) {
        guard let overlay else { return }
        let path = overlay.fullDiskPath(for: ref)
        do {
            try FileActions.evictLocalCopy(path: path)
            lastActionMessage = "Requested iCloud eviction for \(overlay.name(of: ref))."
            Task {
                if let parent = overlay.parentRef(of: ref) {
                    try? await overlay.refreshDirectoryOneLevel(at: parent)
                }
            }
        } catch {
            lastActionMessage = "Could not evict item: \(error.localizedDescription)"
        }
    }

    // MARK: - FSEvents Live Overlay + Idle Compaction

    private func enqueueFSEventBatch(_ batch: FSEventBatch) async {
        pendingFSEventBatches.append(batch)
        guard !isProcessingFSEvents else { return }
        isProcessingFSEvents = true
        defer { isProcessingFSEvents = false }

        while !pendingFSEventBatches.isEmpty {
            let next = pendingFSEventBatches.removeFirst()
            await applyFSEventBatch(next)
        }
        // No idle compaction any more: rebuilding ~24M entries on the main actor (and saving
        // 160 MB) every few seconds caused the hitches. Patches stay in the overlay until the
        // next full scan (Phase 2 replaces the overlay with immutable snapshot swapping).
        scheduleDevBloatRefresh()
    }

    private func applyFSEventBatch(_ batch: FSEventBatch) async {
        guard let overlay else { return }
        overlay.updateLatestFSEventID(batch.latestEventID)

        let sample = (Array(batch.recursiveScanPaths) + Array(batch.changedDirectoryPaths)).prefix(5).joined(separator: " | ")
        SectrLog.fsevents.info("Batch: \(batch.changedDirectoryPaths.count, privacy: .public) changed, \(batch.recursiveScanPaths.count, privacy: .public) recursive, fullRescan=\(batch.requiresFullRescan, privacy: .public), event \(batch.latestEventID, privacy: .public): \(sample, privacy: .public)")

        if batch.requiresFullRescan {
            requiresFullRescanAlert = true
            return
        }
        let batchStart = ContinuousClock.now
        defer {
            SectrLog.fsevents.info("Batch applied in \(SectrLog.elapsedMs(since: batchStart), privacy: .public) ms")
        }

        let scanner = LocalAPFSScanner()
        for dirPath in batch.recursiveScanPaths {
            if let ref = overlay.resolveRef(forDiskPath: dirPath),
               let node = overlay.node(at: ref), !node.isVirtual {
                SectrLog.fsevents.info("Recursive rescan of \(dirPath, privacy: .public)")
                if let subSnap = try? await scanner.scan(
                    target: .folder(URL(fileURLWithPath: dirPath)),
                    options: ScanOptions(workerCount: 4, includeTelemetryVirtualSlices: false)
                ) {
                    overlay.attachReplacedSubtree(at: ref, subSnapshot: subSnap)
                }
            }
        }

        for dirPath in batch.changedDirectoryPaths {
            if let ref = overlay.resolveRef(forDiskPath: dirPath),
               let node = overlay.node(at: ref), node.isDirectory, !node.isVirtual {
                try? await overlay.refreshDirectoryOneLevel(at: ref, scanner: scanner)
            }
        }
    }

    /// Coalesces Dev & AI Bloat refreshes after live changes: at most one walk every few seconds.
    private func scheduleDevBloatRefresh(after delay: Duration = .seconds(3)) {
        devBloatRefreshTask?.cancel()
        devBloatRefreshTask = Task {
            try? await Task.sleep(for: delay)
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

    public func refreshStoredScansAndDiff() {
        guard let store = snapshotStore else { return }
        storedScans = (try? store.listScans(limit: 50)) ?? []
        if storedScans.count >= 2 {
            let newest = storedScans[0]
            if let prior = storedScans.dropFirst().first(where: { $0.rootPath == newest.rootPath }) {
                computeDiff(baselineID: prior.id, currentID: newest.id)
                return
            }
        }
        latestGrowthHeadline = nil
    }

    public func computeDiff(baselineID: Int64, currentID: Int64) {
        guard let store = snapshotStore,
              let baseline = storedScans.first(where: { $0.id == baselineID }),
              let current = storedScans.first(where: { $0.id == currentID }),
              let report = try? store.diff(baseline: baseline, current: current) else {
            return
        }
        diffReport = report
        if let topGrower = report.entries.first(where: { $0.isGrowth }) {
            latestGrowthHeadline = "\(topGrower.relativePath): \(topGrower.formattedDelta)"
        } else {
            latestGrowthHeadline = "Net \(SizeFormatter.signedString(fromDelta: report.totalDeltaBytes))"
        }
    }

    public func refreshDevBloat() {
        guard let overlay else {
            devBloatFindings = []
            ollamaModels = []
            return
        }
        // Generation tag: only the newest refresh may publish, so a slow older walk can't
        // overwrite newer results.
        devBloatGeneration &+= 1
        let generation = devBloatGeneration
        Task.detached(priority: .utility) { [weak self] in
            let bloatStart = ContinuousClock.now
            let findings = DevBloatScanner.scan(overlay: overlay)
            SectrLog.devBloat.info("Dev & AI Bloat refresh #\(generation, privacy: .public): \(findings.count, privacy: .public) findings in \(SectrLog.elapsedMs(since: bloatStart), privacy: .public) ms")
            let hasOllama = findings.contains { $0.ruleName == "Ollama Local Models" }
            let models = hasOllama ? await DevBloatScanner.fetchOllamaModels() : []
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
        for item in safeItems {
            addToReviewList(diskPath: item.diskPath)
        }
    }

    public func removeOllamaModel(_ modelName: String) {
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
                installSnapshot(res.snapshot, startWatcher: false)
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
                installSnapshot(res.snapshot, startWatcher: false)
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
        self.crossAuditReport = report
        self.isAuditingCloud = false
    }

    private func applyRemap(_ remap: [NodeRef: NodeRef], newOverlay: ArenaOverlay) {
        if let z = zoomRoot {
            zoomRoot = remap[newOverlay.canonicalRef(for: z)] ?? newOverlay.baseSnapshot.rootRef
        }
        if let sel = selectedRef {
            selectedRef = remap[newOverlay.canonicalRef(for: sel)] ?? zoomRoot
        }
        breadcrumbs = breadcrumbs.compactMap { remap[newOverlay.canonicalRef(for: $0)] }
        if breadcrumbs.isEmpty, let z = zoomRoot {
            breadcrumbs = [z]
        }
        for i in 0 ..< reviewItems.count {
            if let updated = remap[reviewItems[i].ref] {
                reviewItems[i].ref = updated
            } else if let byPath = newOverlay.resolveRef(forDiskPath: reviewItems[i].diskPath) {
                reviewItems[i].ref = byPath
            }
        }
    }
}
