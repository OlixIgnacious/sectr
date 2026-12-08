import Foundation

/// Turns "this folder changed on disk" into `SnapshotSplicer` edits.
public enum TreeRefresher {
    /// Entries a refresh may scan for a single new or changed folder before giving up and
    /// reporting it as too large (the folder is then marked "Changed since scan" instead).
    public static let defaultEntryBudget = 50_000

    /// Options for scanning a single folder during a refresh: no virtual slices, a few workers.
    public static func refreshScanOptions(skipTCCProtectedWhenNoFDA: Bool = true, qos: ScanQoS = .userInitiated) -> ScanOptions {
        ScanOptions(
            workerCount: 4,
            skipTCCProtectedWhenNoFDA: skipTCCProtectedWhenNoFDA,
            enableCloneAccounting: true,
            includeTelemetryVirtualSlices: false,
            qos: qos
        )
    }

    /// Whether a refresh may read inside `node`. The scan leaves some folders empty on purpose:
    /// mount points (other volumes), folders it couldn't or mustn't read (TCC-protected folders
    /// without Full Disk Access), and iCloud folders whose contents aren't downloaded. A refresh
    /// must not go where the scan didn't.
    public static func canRefreshInside(_ node: FileNode) -> Bool {
        node.isDirectory && !node.isVirtual && !node.isSymlink
            && !node.flags.contains(.isMountPoint) && !node.isInaccessible && !node.isDatalessDir
    }

    public struct RefreshResult: Sendable {
        public var edits: [SnapshotSplicer.Edit] = []
        /// Folders that changed but were too large to rescan automatically. Some may not be in
        /// the tree yet (a large new folder); they're marked on their closest existing ancestor.
        public var tooLarge: [String] = []

        public init(edits: [SnapshotSplicer.Edit] = [], tooLarge: [String] = []) {
            self.edits = edits
            self.tooLarge = tooLarge
        }

        mutating func merge(_ other: RefreshResult) {
            edits += other.edits
            tooLarge += other.tooLarge
        }
    }

    /// Re-reads only the directory at `index`. Existing subfolders keep their subtree (their own
    /// changes arrive as separate events); new subfolders are scanned up to `entryBudget` entries;
    /// changed files are updated; entries that are gone are removed. A directory that no longer
    /// exists is removed. Names are compared byte for byte.
    public static func oneLevelEdits(
        in snapshot: DiskSnapshot,
        directory index: Int32,
        scanner: LocalAPFSScanner = LocalAPFSScanner(),
        options: ScanOptions = refreshScanOptions(),
        entryBudget: Int? = defaultEntryBudget,
        knownTooLarge: Set<String> = []
    ) async -> RefreshResult {
        guard index >= 0, Int(index) < snapshot.nodeCount else { return RefreshResult() }
        let dirNode = snapshot.node(at: index)
        guard canRefreshInside(dirNode) else { return RefreshResult() }
        let dirPath = snapshot.fullDiskPath(for: index)

        let entries: [PendingEntry]
        let nameBytes: [UInt8]
        switch LocalAPFSScanner.readSingleDirectory(path: dirPath, enableCloneAccounting: options.enableCloneAccounting) {
        case .failure(.notFound):
            return RefreshResult(edits: index == 0 ? [] : [.remove(index: index)])
        case .failure(.permissionDenied), .failure(.datalessDirectory):
            return RefreshResult()
        case .success(let read):
            entries = read.entries
            nameBytes = read.nameBytes
        }

        var existing: [[UInt8]: Int32] = [:]
        for c in snapshot.childIndices(of: index) where !snapshot.node(at: c).isVirtual {
            existing[snapshot.nameBytes(at: c)] = c
        }

        var result = RefreshResult()
        var seen = Set<[UInt8]>()
        for entry in entries {
            let rawName = Array(nameBytes[entry.nameStartInBatch ..< entry.nameStartInBatch + Int(entry.nameLength)])
            seen.insert(rawName)
            let name = String(decoding: rawName, as: UTF8.self)
            let childPath = dirPath == "/" ? "/" + name : dirPath + "/" + name
            let newIsDir = entry.flags.contains(.isDirectory) && !entry.flags.contains(.isSymlink)
            let isScannableDir = newIsDir
                && !entry.flags.contains(.isDatalessDir)
                && !entry.flags.contains(.isMountPoint)

            func leaf(old: FileNode?) -> DiskSnapshot {
                .leaf(nameBytes: rawName, entry: attributed(entry, old: old), metadata: snapshot.metadata)
            }
            func scanIn(_ apply: (DiskSnapshot) -> SnapshotSplicer.Edit) async {
                switch await scanFolder(childPath, scanner: scanner, options: options, entryBudget: entryBudget) {
                case .scanned(let sub): result.edits.append(apply(sub))
                case .tooLarge: result.tooLarge.append(childPath)
                case .failed: break
                }
            }

            if let c = existing[rawName] {
                let old = snapshot.node(at: c)
                let oldIsDir = old.isDirectory && !old.isSymlink
                if newIsDir && oldIsDir {
                    if isScannableDir && old.isDatalessDir {
                        // Downloaded from iCloud since the scan: its contents can be read now.
                        await scanIn { .replace(index: c, with: $0) }
                    } else if !isScannableDir && old.childCount > 0 {
                        // Became a mount point or went dataless: keep only the boundary entry.
                        result.edits.append(.replace(index: c, with: leaf(old: old)))
                    }
                    // Otherwise the subtree stays; its own changes arrive as separate events.
                    continue
                }
                if isScannableDir {
                    await scanIn { .replace(index: c, with: $0) } // file -> folder
                } else if oldIsDir
                            || old.logicalSize != entry.logicalSize
                            || old.modTime != entry.modTime
                            || old.flags.subtracting(.isHardLinkDup) != entry.flags.subtracting(.isHardLinkDup) {
                    // Compare logical size and modification time: allocated sizes in the tree are
                    // attributed for hard links and clones, so they differ from raw values.
                    result.edits.append(.replace(index: c, with: leaf(old: old)))
                }
            } else if isScannableDir {
                if knownTooLarge.contains(childPath) {
                    // Already found too large (e.g. an unzip or clone still running): keep it
                    // marked instead of scanning up to the budget again on every event.
                    result.tooLarge.append(childPath)
                } else {
                    await scanIn { .insert(parent: index, $0) }
                }
            } else {
                result.edits.append(.insert(parent: index, leaf(old: nil)))
            }
        }

        for (rawName, c) in existing where !seen.contains(rawName) {
            result.edits.append(.remove(index: c))
        }
        return result
    }

    /// The size and flags a refreshed file should carry so totals keep matching a full scan,
    /// which counts each hard-linked file once and splits APFS clones' shared blocks.
    static func attributed(_ entry: PendingEntry, old: FileNode?) -> PendingEntry {
        var e = entry
        guard !entry.flags.contains(.isDirectory) else { return e }
        if entry.linkCount > 1 && entry.fileID != 0 {
            // A new link, or one that was already a duplicate, shares data counted elsewhere.
            // (Undercounts when every link to a file is new; the next scan corrects it.)
            if old == nil || old!.isHardLinkDup {
                e.allocatedSize = 0
                e.flags.insert(.isHardLinkDup)
                return e
            }
        }
        if let cloneID = entry.cloneID, cloneID != 0, let priv = entry.privateSize, priv < entry.allocatedSize {
            // An APFS clone: only its private blocks are new. A file that already carried the
            // shared blocks (the canonical clone) keeps them.
            e.allocatedSize = old.map { min(entry.allocatedSize, max(priv, $0.allocatedSize)) } ?? priv
        }
        return e
    }

    /// Rescans the whole folder at `index` (up to `entryBudget` entries when given); removes it
    /// if it no longer exists. `userInitiated` (Refresh This Folder) may also enter folders the
    /// scan couldn't read or that were iCloud-only, since access may have changed since; it
    /// still never enters another volume.
    public static func subtreeEdit(
        in snapshot: DiskSnapshot,
        at index: Int32,
        scanner: LocalAPFSScanner = LocalAPFSScanner(),
        options: ScanOptions = refreshScanOptions(),
        entryBudget: Int? = nil,
        userInitiated: Bool = false
    ) async -> RefreshResult {
        guard index >= 0, Int(index) < snapshot.nodeCount else { return RefreshResult() }
        let node = snapshot.node(at: index)
        guard !node.isVirtual else { return RefreshResult() }
        let path = snapshot.fullDiskPath(for: index)

        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            return RefreshResult(edits: index == 0 ? [] : [.remove(index: index)])
        }
        let allowed = userInitiated
            ? node.isDirectory && !node.isSymlink && !node.flags.contains(.isMountPoint)
            : canRefreshInside(node)
        guard isDir.boolValue, allowed else { return RefreshResult() }
        switch await scanFolder(path, scanner: scanner, options: options, entryBudget: entryBudget) {
        case .scanned(let sub): return RefreshResult(edits: [.replace(index: index, with: sub)])
        case .tooLarge: return RefreshResult(tooLarge: [path])
        case .failed: return RefreshResult()
        }
    }

    /// Edits for one batch of FSEvents paths. Recursive paths get a subtree rescan when the folder
    /// holds at most `descendantLimit` entries; larger ones (and the scan root) are returned in
    /// `tooLarge`. Changed directories get a one-level refresh. A path not in the tree yet (a new
    /// folder) refreshes its closest existing ancestor, which scans it in. Paths inside folders a
    /// refresh may not enter (see `canRefreshInside`) are ignored.
    public static func fsEventEdits(
        in base: DiskSnapshot,
        changed: Set<String>,
        recursive: Set<String>,
        descendantLimit: UInt32,
        knownTooLarge: Set<String> = [],
        scanner: LocalAPFSScanner = LocalAPFSScanner()
    ) async -> RefreshResult {
        var result = RefreshResult()
        let budget = Int(descendantLimit)
        var recursiveIndices = Set<Int32>()
        var changed = changed
        for path in recursive.sorted() {
            // A recursive change in a folder that isn't in the tree yet: refreshing its closest
            // existing folder one level scans it in (budgeted), without marking that whole folder.
            guard base.resolveIndex(forDiskPath: path) != nil else {
                changed.insert(path)
                continue
            }
            guard let idx = base.nearestExistingIndex(forDiskPath: path),
                  recursiveIndices.insert(idx).inserted else { continue }
            let node = base.node(at: idx)
            guard canRefreshInside(node) else { continue }
            if idx == 0 || node.descendantCount > descendantLimit {
                result.tooLarge.append(base.fullDiskPath(for: idx))
                continue
            }
            SectrLog.fsevents.info("Recursive rescan of \(base.fullDiskPath(for: idx), privacy: .public)")
            result.merge(await subtreeEdit(in: base, at: idx, scanner: scanner, entryBudget: budget))
        }
        var oneLevelIndices = Set<Int32>()
        for path in changed.sorted() {
            guard let idx = base.nearestExistingIndex(forDiskPath: path),
                  !recursiveIndices.contains(idx),
                  oneLevelIndices.insert(idx).inserted else { continue }
            result.merge(await oneLevelEdits(
                in: base, directory: idx, scanner: scanner, entryBudget: budget, knownTooLarge: knownTooLarge
            ))
        }
        return result
    }

    /// Edits for items moved on disk by Sectr itself (Move to Trash, Put Back): each subtree is
    /// moved inside the tree without rescanning it. When the source isn't in the tree but the
    /// destination's folder is (e.g. putting back from a Trash outside the scan), that folder gets
    /// a one-level refresh instead; each folder is refreshed at most once.
    public static func moveEdits(
        in base: DiskSnapshot,
        moves: [(from: String, to: String)],
        scanner: LocalAPFSScanner = LocalAPFSScanner()
    ) async -> RefreshResult {
        var result = RefreshResult()
        var refreshDirs = Set<Int32>()
        for move in moves {
            let destinationParent = (move.to as NSString).deletingLastPathComponent
            let destinationName = (move.to as NSString).lastPathComponent
            if let source = base.resolveIndex(forDiskPath: move.from), source != 0 {
                result.edits.append(.remove(index: source))
                if let parent = base.resolveIndex(forDiskPath: destinationParent) {
                    if canRefreshInside(base.node(at: parent)) {
                        result.edits.append(.insert(parent: parent, base.subtree(at: source, rootName: destinationName)))
                    }
                } else if let parent = base.nearestExistingIndex(forDiskPath: destinationParent) {
                    // The destination folder was recreated (Put Back): refresh its closest
                    // existing ancestor, which scans the recreated folders in.
                    refreshDirs.insert(parent)
                }
            } else if let parent = base.nearestExistingIndex(forDiskPath: destinationParent) {
                refreshDirs.insert(parent)
            }
        }
        for dir in refreshDirs.sorted() {
            result.merge(await oneLevelEdits(in: base, directory: dir, scanner: scanner))
        }
        return result
    }

    private enum ScanOutcome {
        case scanned(DiskSnapshot)
        case tooLarge
        case failed
    }

    /// Scans one folder, stopping once it has seen more than `entryBudget` entries.
    private static func scanFolder(
        _ path: String,
        scanner: LocalAPFSScanner,
        options: ScanOptions,
        entryBudget: Int?
    ) async -> ScanOutcome {
        let token = ScanCancellationToken()
        let url = URL(fileURLWithPath: path, isDirectory: true)
        do {
            let snapshot = try await scanner.scan(target: .folder(url), options: options, cancellation: token) { progress in
                if let entryBudget, progress.filesScanned + progress.directoriesScanned > entryBudget {
                    token.cancel()
                }
            }
            return .scanned(snapshot)
        } catch {
            if token.isCancelled {
                SectrLog.tree.info("Refresh skipped \(path, privacy: .public): more than \(entryBudget ?? 0, privacy: .public) entries")
                return .tooLarge
            }
            return .failed
        }
    }
}
