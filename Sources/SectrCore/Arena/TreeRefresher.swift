import Foundation

/// Turns "this folder changed on disk" into `SnapshotSplicer` edits.
public enum TreeRefresher {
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

    /// Re-reads only the directory at `index`. Existing subfolders keep their subtree (their own
    /// changes arrive as separate events); new subfolders are scanned; changed files are updated;
    /// entries that are gone are removed. A directory that no longer exists is removed.
    public static func oneLevelEdits(
        in snapshot: DiskSnapshot,
        directory index: Int32,
        scanner: LocalAPFSScanner = LocalAPFSScanner(),
        options: ScanOptions = refreshScanOptions()
    ) async -> [SnapshotSplicer.Edit] {
        guard index >= 0, Int(index) < snapshot.nodeCount else { return [] }
        let dirNode = snapshot.node(at: index)
        guard dirNode.isDirectory, !dirNode.isVirtual, !dirNode.isSymlink else { return [] }
        let dirPath = snapshot.fullDiskPath(for: index)

        let entries: [PendingEntry]
        let nameBytes: [UInt8]
        switch LocalAPFSScanner.readSingleDirectory(path: dirPath, enableCloneAccounting: options.enableCloneAccounting) {
        case .failure(.notFound):
            return index == 0 ? [] : [.remove(index: index)]
        case .failure(.permissionDenied), .failure(.datalessDirectory):
            return []
        case .success(let read):
            entries = read.entries
            nameBytes = read.nameBytes
        }

        var existing: [String: Int32] = [:]
        for c in snapshot.childIndices(of: index) where !snapshot.node(at: c).isVirtual {
            existing[snapshot.name(at: c)] = c
        }

        var edits: [SnapshotSplicer.Edit] = []
        var seen = Set<String>()
        for entry in entries {
            let name = String(decoding: nameBytes[entry.nameStartInBatch ..< entry.nameStartInBatch + Int(entry.nameLength)], as: UTF8.self)
            seen.insert(name)
            let childPath = dirPath == "/" ? "/" + name : dirPath + "/" + name
            let isScannableDir = entry.flags.contains(.isDirectory)
                && !entry.flags.contains(.isSymlink)
                && !entry.flags.contains(.isDatalessDir)
                && !entry.isMountPoint

            if let c = existing[name] {
                let old = snapshot.node(at: c)
                let oldIsDir = old.isDirectory && !old.isSymlink
                if isScannableDir && oldIsDir {
                    continue // Subtree kept; its own changes come as separate events.
                }
                if isScannableDir {
                    if let sub = await scanFolder(childPath, scanner: scanner, options: options) {
                        edits.append(.replace(index: c, with: sub))
                    }
                } else if oldIsDir
                            || old.logicalSize != entry.logicalSize
                            || old.modTime != entry.modTime
                            || old.flags.subtracting(.isHardLinkDup) != entry.flags.subtracting(.isHardLinkDup) {
                    // Compare logical size and modification time: allocated sizes in the tree are
                    // already attributed for hard links and clones, so they differ from raw values.
                    edits.append(.replace(index: c, with: .leaf(name: name, entry: entry, metadata: snapshot.metadata)))
                }
            } else if isScannableDir {
                if let sub = await scanFolder(childPath, scanner: scanner, options: options) {
                    edits.append(.insert(parent: index, sub))
                }
            } else {
                edits.append(.insert(parent: index, .leaf(name: name, entry: entry, metadata: snapshot.metadata)))
            }
        }

        for (name, c) in existing where !seen.contains(name) {
            edits.append(.remove(index: c))
        }
        return edits
    }

    /// Rescans the whole folder at `index`; removes it if it no longer exists.
    public static func subtreeEdit(
        in snapshot: DiskSnapshot,
        at index: Int32,
        scanner: LocalAPFSScanner = LocalAPFSScanner(),
        options: ScanOptions = refreshScanOptions()
    ) async -> SnapshotSplicer.Edit? {
        guard index >= 0, Int(index) < snapshot.nodeCount else { return nil }
        let node = snapshot.node(at: index)
        guard !node.isVirtual else { return nil }
        let path = snapshot.fullDiskPath(for: index)

        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            return index == 0 ? nil : .remove(index: index)
        }
        guard isDir.boolValue, node.isDirectory else { return nil }
        guard let sub = await scanFolder(path, scanner: scanner, options: options) else { return nil }
        return .replace(index: index, with: sub)
    }

    public struct FSEventEdits: Sendable {
        public var edits: [SnapshotSplicer.Edit] = []
        /// Folders whose recursive change was too large to rescan automatically.
        public var tooLarge: [String] = []
    }

    /// Edits for one batch of FSEvents paths. Recursive paths get a subtree rescan when the folder
    /// holds at most `descendantLimit` entries; larger ones (and the scan root) are returned in
    /// `tooLarge`. Changed directories get a one-level refresh. A path not in the tree yet (a new
    /// folder) refreshes its closest existing ancestor, which scans it in.
    public static func fsEventEdits(
        in base: DiskSnapshot,
        changed: Set<String>,
        recursive: Set<String>,
        descendantLimit: UInt32,
        scanner: LocalAPFSScanner = LocalAPFSScanner()
    ) async -> FSEventEdits {
        var result = FSEventEdits()
        var recursiveIndices = Set<Int32>()
        for path in recursive.sorted() {
            guard let idx = base.nearestExistingIndex(forDiskPath: path),
                  recursiveIndices.insert(idx).inserted else { continue }
            let node = base.node(at: idx)
            guard !node.isVirtual else { continue }
            if idx == 0 || node.descendantCount > descendantLimit {
                result.tooLarge.append(base.fullDiskPath(for: idx))
                continue
            }
            SectrLog.fsevents.info("Recursive rescan of \(base.fullDiskPath(for: idx), privacy: .public)")
            if let edit = await subtreeEdit(in: base, at: idx, scanner: scanner) {
                result.edits.append(edit)
            }
        }
        var oneLevelIndices = Set<Int32>()
        for path in changed.sorted() {
            guard let idx = base.nearestExistingIndex(forDiskPath: path),
                  !recursiveIndices.contains(idx),
                  oneLevelIndices.insert(idx).inserted else { continue }
            let node = base.node(at: idx)
            guard node.isDirectory, !node.isVirtual else { continue }
            result.edits += await oneLevelEdits(in: base, directory: idx, scanner: scanner)
        }
        return result
    }

    private static func scanFolder(_ path: String, scanner: LocalAPFSScanner, options: ScanOptions) async -> DiskSnapshot? {
        try? await scanner.scan(target: .folder(URL(fileURLWithPath: path, isDirectory: true)), options: options)
    }
}
