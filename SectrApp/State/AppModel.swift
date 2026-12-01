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
    case spectrum = "Spectrum"
    case tonal = "Tonal"
    case age = "Age"
    case status = "Status"
}

public enum ChartViewMode: String, CaseIterable, Sendable {
    case sunburst = "Sunburst"
    case treemap = "Treemap"
}

public struct CollectorItem: Identifiable, Hashable, Sendable {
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
    public var colorMode: ChartColorMode = .spectrum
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

    public var collectorItems: [CollectorItem] = []
    public var isCollectorExpanded: Bool = false

    public var isScanning: Bool = false
    public var isBackgroundThrottledScan: Bool = false
    public var scanProgress: ScanProgress?
    public var statusBanner: String?
    public var lastActionMessage: String?

    public var fdaGranted: Bool = true
    public var approximatePurgeableBytes: UInt64?
    public var requiresFullRescanAlert: Bool = false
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
    private var idleCompactionTask: Task<Void, Never>?
    private var pendingFSEventBatches: [FSEventBatch] = []
    private var isProcessingFSEvents: Bool = false

    nonisolated public static var snapshotStorageDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Sectr/LastSnapshot", isDirectory: true)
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

    public var collectorTotalBytes: UInt64 {
        collectorItems.reduce(0) { $0 &+ $1.allocatedSize }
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
        fsWatcher?.stop()
        fsWatcher = nil

        // Release/unmap previous snapshot before scanning so old + builder + compacted never coexist (~1 GB guard).
        overlay = nil
        zoomRoot = nil
        breadcrumbs = []
        selectedRef = nil
        searchResults = []
        approximatePurgeableBytes = nil
        requiresFullRescanAlert = false
        statusBanner = nil

        let token = ScanCancellationToken()
        activeCancellation = token
        isScanning = true
        isBackgroundThrottledScan = (qos == .backgroundThrottled)
        scanProgress = nil

        Task {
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
                guard !token.isCancelled else { return }

                installSnapshot(snapshot, startWatcher: true)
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
            } catch is CancellationError {
                isScanning = false
                activeCancellation = nil
            } catch StorageProviderError.cancelled {
                isScanning = false
                isBackgroundThrottledScan = false
                activeCancellation = nil
                statusBanner = "Scan cancelled."
            } catch {
                isScanning = false
                isBackgroundThrottledScan = false
                activeCancellation = nil
                statusBanner = error.localizedDescription
            }
        }
    }

    public func cancelActiveScan() {
        activeCancellation?.cancel()
        activeCancellation = nil
        isScanning = false
        isBackgroundThrottledScan = false
    }

    public func runBackgroundIncrementalOrFullScan() async {
        guard !isScanning else { return }
        if let overlay {
            let replay = await FSEventsWatcher.replayHistoricalEvents(
                rootPath: overlay.baseSnapshot.metadata.scanRootPath,
                sinceEventID: overlay.latestFSEventID
            )
            if !replay.requiresFullRescan {
                await applyFSEventBatch(replay)
                let (compacted, remap) = overlay.compact()
                applyRemap(remap, newOverlay: overlay)
                try? SnapshotPersistence.save(compacted, to: Self.snapshotStorageDirectory)
                if let store = snapshotStore {
                    _ = try? store.record(snapshot: compacted, scanKind: .incrementalFSEvents)
                    refreshStoredScansAndDiff()
                }
                refreshDevBloat()
                return
            }
        }
        #if APP_STORE
        if let firstGranted = bookmarks.grantedLocations.first?.url {
            startScan(target: .folder(firstGranted), workers: 4, qos: .backgroundThrottled)
        }
        #else
        startScan(target: .macintoshHD, workers: 4, qos: .backgroundThrottled)
        #endif
    }

    private func installSnapshot(_ snapshot: DiskSnapshot, startWatcher: Bool) {
        if snapshot.metadata.scanRootPath.hasPrefix("/") {
            self.lastLocalSnapshot = snapshot
        }
        let ov = ArenaOverlay(baseSnapshot: snapshot)
        self.overlay = ov
        let root = snapshot.rootRef
        self.zoomRoot = root
        self.breadcrumbs = [root]
        self.selectedRef = root
        self.fdaGranted = snapshot.metadata.fdaGranted
        refreshDevBloat()

        if startWatcher {
            let watcher = FSEventsWatcher(rootPath: snapshot.metadata.scanRootPath) { [weak self] batch in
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
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let overlay else {
            searchResults = []
            isSearching = false
            return
        }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let results = await Task.detached(priority: .userInitiated) {
                ArenaSearch.search(query: q, in: overlay, limit: 150)
            }.value
            guard !Task.isCancelled else { return }
            self.searchResults = results
            self.isSearching = false
        }
    }

    // MARK: - Collector & Trash Actions

    public func stageInCollector(_ ref: NodeRef) {
        guard let overlay else { return }
        let canon = overlay.canonicalRef(for: ref)
        guard let node = overlay.node(at: canon), !node.isVirtual else { return }
        let diskPath = overlay.fullDiskPath(for: canon)
        if collectorItems.contains(where: { $0.diskPath == diskPath }) { return }

        collectorItems.append(
            CollectorItem(
                ref: canon,
                name: overlay.name(of: canon),
                diskPath: diskPath,
                displayPath: overlay.displayPath(for: canon),
                allocatedSize: overlay.effectiveAllocatedSize(of: canon),
                isDataless: node.isDataless || node.isDatalessDir
            )
        )
        isCollectorExpanded = true
    }

    public func removeCollectorItem(_ id: UUID) {
        collectorItems.removeAll { $0.id == id }
    }

    public func clearCollector() {
        collectorItems.removeAll()
    }

    public func recycleCollectorItems() {
        guard !collectorItems.isEmpty else { return }
        let itemsToTrash = collectorItems
        let paths = itemsToTrash.map(\.diskPath)

        Task {
            let result = await FileActions.moveToTrash(paths: paths)
            let failedSet = Set(result.failedPaths.map(\.path))
            let trashedSet = Set(itemsToTrash.map(\.diskPath).filter { !failedSet.contains($0) })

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

            collectorItems.removeAll { trashedSet.contains($0.diskPath) }
            refreshDevBloat()
            lastActionMessage = result.advisoryMessage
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
        scheduleIdleCompaction()
    }

    private func applyFSEventBatch(_ batch: FSEventBatch) async {
        guard let overlay else { return }
        overlay.updateLatestFSEventID(batch.latestEventID)

        if batch.requiresFullRescan {
            requiresFullRescanAlert = true
            return
        }

        let scanner = LocalAPFSScanner()
        for dirPath in batch.recursiveScanPaths {
            if let ref = overlay.resolveRef(forDiskPath: dirPath),
               let node = overlay.node(at: ref), !node.isVirtual {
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

    private func scheduleIdleCompaction() {
        idleCompactionTask?.cancel()
        idleCompactionTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let overlay, overlay.hasPendingPatches else { return }
            let (compacted, remap) = overlay.compact()
            applyRemap(remap, newOverlay: overlay)
            refreshDevBloat()
            Task.detached(priority: .utility) {
                try? SnapshotPersistence.save(compacted, to: Self.snapshotStorageDirectory)
            }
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
        Task.detached(priority: .utility) { [weak self] in
            let findings = DevBloatScanner.scan(overlay: overlay)
            let hasOllama = findings.contains { $0.ruleName == "Ollama Local Models" }
            let models = hasOllama ? await DevBloatScanner.fetchOllamaModels() : []
            await MainActor.run { [weak self] in
                self?.devBloatFindings = findings
                self?.ollamaModels = models
            }
        }
    }

    public func isStagedInCollector(_ diskPath: String) -> Bool {
        collectorItems.contains { $0.diskPath == diskPath }
    }

    public func stageAllSafeCaches() {
        let safeItems = devBloatFindings.filter {
            !$0.excludedByDefault && $0.safetyTier == .safeCache && $0.action == .trash
        }
        for item in safeItems {
            stageInCollector(item.ref)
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
        for i in 0 ..< collectorItems.count {
            if let updated = remap[collectorItems[i].ref] {
                collectorItems[i].ref = updated
            } else if let byPath = newOverlay.resolveRef(forDiskPath: collectorItems[i].diskPath) {
                collectorItems[i].ref = byPath
            }
        }
    }
}
