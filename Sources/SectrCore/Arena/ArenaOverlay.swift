import Foundation

/// Non-mutating live patch layer over an immutable `DiskSnapshot` (zero CoW duplication).
/// Supports tombstones, ancestor-propagated `sizeDeltas` for O(1) size reads,
/// 1-level FSEvents directory refreshes that link existing subfolders back to the base tree,
/// and idle compaction with a `[NodeRef: NodeRef]` remap table.
public final class ArenaOverlay: @unchecked Sendable {
    public private(set) var baseSnapshot: DiskSnapshot
    public private(set) var overlayVersion: UInt64 = 0
    public private(set) var latestFSEventID: UInt64

    private var arenas: [UUID: DiskSnapshot]
    private var tombstones: Set<NodeRef> = []
    private var sizeDeltas: [NodeRef: Int64] = [:]
    private var replacedBySubArena: [NodeRef: UUID] = [:]
    private var subArenaParentSlot: [UUID: NodeRef] = [:]
    private var preservedLinks: [NodeRef: NodeRef] = [:]

    public init(baseSnapshot: DiskSnapshot) {
        self.baseSnapshot = baseSnapshot
        self.latestFSEventID = baseSnapshot.metadata.lastFSEventID
        self.arenas = [baseSnapshot.arenaID: baseSnapshot]
    }

    public var hasPendingPatches: Bool {
        !tombstones.isEmpty || !sizeDeltas.isEmpty || !replacedBySubArena.isEmpty
    }

    public func updateLatestFSEventID(_ eventID: UInt64) {
        if eventID > latestFSEventID {
            latestFSEventID = eventID
        }
    }

    /// Resolves preserved-link indirections and sub-arena root aliases to a canonical `NodeRef`.
    public func canonicalRef(for ref: NodeRef) -> NodeRef {
        var current = ref
        var guardDepth = 0
        while guardDepth < 64 {
            guardDepth += 1
            if let linked = preservedLinks[current] {
                current = linked
                continue
            }
            if current.index == 0, let outer = subArenaParentSlot[current.arenaID] {
                current = outer
                continue
            }
            break
        }
        return current
    }

    public func isTombstoned(_ ref: NodeRef) -> Bool {
        tombstones.contains(canonicalRef(for: ref)) || tombstones.contains(ref)
    }

    public func node(at ref: NodeRef) -> FileNode? {
        let resolved = canonicalRef(for: ref)
        guard let arena = arenas[resolved.arenaID],
              resolved.index >= 0,
              Int(resolved.index) < arena.nodeCount else {
            return nil
        }
        return arena.node(at: resolved.index)
    }

    public func name(of ref: NodeRef) -> String {
        let resolved = canonicalRef(for: ref)
        guard let arena = arenas[resolved.arenaID],
              resolved.index >= 0,
              Int(resolved.index) < arena.nodeCount else {
            return ""
        }
        return arena.name(at: resolved.index)
    }

    public func displayPath(for ref: NodeRef) -> String {
        let path = fullDiskPath(for: ref)
        if let prefix = baseSnapshot.metadata.stripDisplayPrefix, !prefix.isEmpty {
            if path == prefix { return "/" }
            if path.hasPrefix(prefix + "/") {
                let stripped = String(path.dropFirst(prefix.count))
                return stripped.isEmpty ? "/" : stripped
            }
        }
        return path
    }

    public func fullDiskPath(for ref: NodeRef) -> String {
        let resolved = canonicalRef(for: ref)
        guard let targetNode = node(at: resolved) else {
            return baseSnapshot.metadata.scanRootPath
        }
        if targetNode.isVirtual {
            return name(of: resolved)
        }

        var segments: [String] = []
        var cursor: NodeRef? = resolved
        while let cur = cursor {
            if cur.arenaID == baseSnapshot.arenaID && cur.index == 0 {
                break
            }
            guard let n = node(at: cur) else { break }
            if !n.isVirtual {
                segments.append(name(of: cur))
            }
            cursor = parentRef(of: cur)
        }

        let base = baseSnapshot.metadata.scanRootPath
        if segments.isEmpty { return base }
        let joined = segments.reversed().joined(separator: "/")
        return base == "/" ? ("/" + joined) : (base + "/" + joined)
    }

    /// Resolves a filesystem path back to its current `NodeRef` inside the overlaid tree.
    public func resolveRef(forDiskPath diskPath: String) -> NodeRef? {
        let rootPath = baseSnapshot.metadata.scanRootPath
        if diskPath == rootPath {
            return baseSnapshot.rootRef
        }
        let prefix = rootPath == "/" ? "/" : (rootPath + "/")
        guard diskPath.hasPrefix(prefix) else { return nil }
        let rel = diskPath.dropFirst(prefix.count)
        let components = rel.split(separator: "/").map(String.init)

        var current = baseSnapshot.rootRef
        for comp in components {
            let kids = children(of: current, sortedByEffectiveSize: false)
            guard let match = kids.first(where: { name(of: $0) == comp }) else {
                return nil
            }
            current = match
        }
        return current
    }

    public func parentRef(of ref: NodeRef) -> NodeRef? {
        // Walk from the exact ref's arena (after resolving preserved link if this node is a link).
        var cur = ref
        if let linked = preservedLinks[cur] {
            // Note: parent in the *overlay* tree is the sub-arena parent, not the old base parent if sub-arena replaced it;
            // however, preservedLinks only links children inside a replacement sub-arena whose parent is the sub-arena root.
            // So check ref's own arena parent first!
            _ = linked
        }
        if cur.index == 0 {
            guard let outer = subArenaParentSlot[cur.arenaID] else { return nil }
            cur = outer
        }
        guard let arena = arenas[cur.arenaID],
              cur.index >= 0,
              Int(cur.index) < arena.nodeCount else {
            return nil
        }
        let pIdx = arena.node(at: cur.index).parentIdx
        guard pIdx >= 0 else {
            return subArenaParentSlot[cur.arenaID].flatMap { parentRef(of: $0) }
        }
        return canonicalRef(for: NodeRef(arenaID: cur.arenaID, index: pIdx))
    }

    /// O(1) effective size lookup thanks to ancestor-propagated `sizeDeltas`.
    public func effectiveAllocatedSize(of ref: NodeRef) -> UInt64 {
        let canon = canonicalRef(for: ref)
        if tombstones.contains(canon) || tombstones.contains(ref) {
            return 0
        }
        guard let n = node(at: canon) else { return 0 }
        let base = Int64(clamping: n.allocatedSize)
        let delta = sizeDeltas[canon, default: 0]
        let adjusted = base &+ delta
        return adjusted > 0 ? UInt64(adjusted) : 0
    }

    public func effectiveLogicalSize(of ref: NodeRef) -> UInt64 {
        let canon = canonicalRef(for: ref)
        if tombstones.contains(canon) || tombstones.contains(ref) {
            return 0
        }
        guard let n = node(at: canon) else { return 0 }
        return n.logicalSize
    }

    /// Returns active children of `ref`, following replaced subtrees and preserved links,
    /// and re-sorting descending by effective size (+ name tie-break) when `overlayVersion > 0`.
    public func children(of ref: NodeRef, sortedByEffectiveSize: Bool = true) -> [NodeRef] {
        let canon = canonicalRef(for: ref)
        if tombstones.contains(canon) { return [] }

        let targetArena: DiskSnapshot
        let targetIndex: Int32
        if let subID = replacedBySubArena[canon], let sub = arenas[subID] {
            targetArena = sub
            targetIndex = 0
        } else if let arena = arenas[canon.arenaID] {
            targetArena = arena
            targetIndex = canon.index
        } else {
            return []
        }

        let range = targetArena.childIndices(of: targetIndex)
        guard !range.isEmpty else { return [] }

        var result: [NodeRef] = []
        result.reserveCapacity(range.count)
        for idx in range {
            let childRef = NodeRef(arenaID: targetArena.arenaID, index: idx)
            if !isTombstoned(childRef) {
                result.append(canonicalRef(for: childRef))
            }
        }

        if sortedByEffectiveSize && overlayVersion > 0 {
            result.sort { lhs, rhs in
                let ls = effectiveAllocatedSize(of: lhs)
                let rs = effectiveAllocatedSize(of: rhs)
                if ls != rs { return ls > rs }
                return name(of: lhs) < name(of: rhs)
            }
        }
        return result
    }

    // MARK: - Mutations (Always Propagate Deltas Up Ancestor Chain)

    /// Marks `ref` deleted and subtracts its current effective size from every ancestor.
    public func tombstone(_ ref: NodeRef) {
        let canon = canonicalRef(for: ref)
        guard !tombstones.contains(canon) else { return }
        let removedSize = Int64(clamping: effectiveAllocatedSize(of: canon))
        tombstones.insert(canon)
        if removedSize != 0 {
            propagateDelta(-removedSize, startingAtParentOf: canon)
        }
        overlayVersion &+= 1
    }

    /// Models Sectr's Trash action: an APFS rename moves bytes from `sourceRef` into `~/.Trash`
    /// without freeing disk space on the Data volume.
    public func applyTrashRename(sourceRef: NodeRef, trashDirRef: NodeRef?) {
        let canonSource = canonicalRef(for: sourceRef)
        let movedBytes = Int64(clamping: effectiveAllocatedSize(of: canonSource))
        tombstone(canonSource)
        if let trashRef = trashDirRef, movedBytes > 0 {
            let canonTrash = canonicalRef(for: trashRef)
            sizeDeltas[canonTrash, default: 0] &+= movedBytes
            propagateDelta(movedBytes, startingAtParentOf: canonTrash)
            overlayVersion &+= 1
        }
    }

    /// Attaches a replacement sub-arena for `targetRef`, propagating the size delta up ancestors.
    public func attachReplacedSubtree(
        at targetRef: NodeRef,
        subSnapshot: DiskSnapshot,
        preservedLinks subLinks: [NodeRef: NodeRef] = [:]
    ) {
        let canon = canonicalRef(for: targetRef)
        let oldSize = Int64(clamping: effectiveAllocatedSize(of: canon))
        let newSize = Int64(clamping: subSnapshot.node(at: 0).allocatedSize)
        let delta = newSize &- oldSize

        arenas[subSnapshot.arenaID] = subSnapshot
        replacedBySubArena[canon] = subSnapshot.arenaID
        subArenaParentSlot[subSnapshot.arenaID] = canon
        tombstones.remove(canon)

        for (newRef, oldRef) in subLinks {
            preservedLinks[newRef] = canonicalRef(for: oldRef)
        }

        if delta != 0 {
            sizeDeltas[canon, default: 0] &+= delta
            propagateDelta(delta, startingAtParentOf: canon)
        }
        overlayVersion &+= 1
    }

    /// Performs a 1-level `getattrlistbulk` refresh on `dirRef`:
    /// - Existing subdirectories keep their base-tree `NodeRef` via `preservedLinks` (no redundant recursion).
    /// - Only newly created subdirectories are scanned recursively.
    public func refreshDirectoryOneLevel(
        at dirRef: NodeRef,
        scanner: LocalAPFSScanner = LocalAPFSScanner(),
        enableCloneAccounting: Bool = true
    ) async throws {
        let canonDir = canonicalRef(for: dirRef)
        let dirPath = fullDiskPath(for: canonDir)

        switch LocalAPFSScanner.readSingleDirectory(path: dirPath, enableCloneAccounting: enableCloneAccounting) {
        case .failure(.notFound):
            tombstone(canonDir)
            return
        case .failure(.permissionDenied), .failure(.datalessDirectory):
            return
        case .success(let (entries, batchNameBytes)):
            let existingChildren = children(of: canonDir, sortedByEffectiveSize: false)
            var existingDirsByName: [String: NodeRef] = [:]
            for child in existingChildren {
                if let n = node(at: child), n.isDirectory {
                    existingDirsByName[name(of: child)] = child
                }
            }

            let subArenaID = UUID()
            let builder = FileTreeArenaBuilder(rootName: name(of: canonDir), initialNodeCapacity: entries.count + 1)

            var preservedTargets: [(batchIndex: Int, existingRef: NodeRef, size: UInt64, logical: UInt64, descendants: UInt32)] = []
            var newDirsToScan: [(batchIndex: Int, path: String)] = []
            var adjustedEntries = entries

            for i in 0 ..< adjustedEntries.count {
                let entry = adjustedEntries[i]
                guard entry.flags.contains(.isDirectory),
                      !entry.flags.contains(.isSymlink),
                      !entry.flags.contains(.isDatalessDir),
                      !entry.isMountPoint else {
                    continue
                }

                let slice = batchNameBytes[entry.nameStartInBatch ..< (entry.nameStartInBatch + Int(entry.nameLength))]
                let childName = String(decoding: slice, as: UTF8.self)
                if let existingRef = existingDirsByName[childName],
                   let existingNode = node(at: existingRef) {
                    let effSize = effectiveAllocatedSize(of: existingRef)
                    adjustedEntries[i].allocatedSize = effSize
                    adjustedEntries[i].logicalSize = existingNode.logicalSize
                    preservedTargets.append((i, existingRef, effSize, existingNode.logicalSize, existingNode.descendantCount))
                } else {
                    let childPath = dirPath == "/" ? ("/" + childName) : (dirPath + "/" + childName)
                    newDirsToScan.append((i, childPath))
                }
            }

            // Scan only newly appeared subdirectories recursively.
            var newSubSnapshots: [(batchIndex: Int, snapshot: DiskSnapshot)] = []
            for item in newDirsToScan {
                let subSnap = try await scanner.scan(
                    target: .folder(URL(fileURLWithPath: item.path)),
                    options: ScanOptions(
                        workerCount: 4,
                        skipTCCProtectedWhenNoFDA: true,
                        enableCloneAccounting: enableCloneAccounting,
                        includeTelemetryVirtualSlices: false
                    )
                )
                let rootNode = subSnap.node(at: 0)
                adjustedEntries[item.batchIndex].allocatedSize = rootNode.allocatedSize
                adjustedEntries[item.batchIndex].logicalSize = rootNode.logicalSize
                newSubSnapshots.append((item.batchIndex, subSnap))
            }

            let (firstIdx, _) = builder.appendDirectoryBatch(
                parentIdx: 0,
                entries: adjustedEntries,
                batchNameBytes: batchNameBytes
            )

            let finalized = builder.finalize(
                arenaID: subArenaID,
                metadataBase: SnapshotMetadata(
                    rootDisplayPath: displayPath(for: canonDir),
                    scanRootPath: dirPath,
                    fdaGranted: baseSnapshot.metadata.fdaGranted,
                    isFullDataVolume: false
                ),
                enableCloneAccounting: enableCloneAccounting
            )

            // Map builder indices through compactionRemap to link preserved subdirs & new recursive subdirs.
            var links: [NodeRef: NodeRef] = [:]
            if firstIdx >= 0 {
                for item in preservedTargets {
                    let preIdx = Int(firstIdx) + item.batchIndex
                    let compactedIdx = finalized.compactionRemap[preIdx]
                    if compactedIdx >= 0 {
                        let newRef = NodeRef(arenaID: subArenaID, index: compactedIdx)
                        links[newRef] = item.existingRef
                    }
                }
                for item in newSubSnapshots {
                    let preIdx = Int(firstIdx) + item.batchIndex
                    let compactedIdx = finalized.compactionRemap[preIdx]
                    if compactedIdx >= 0 {
                        let newDirRef = NodeRef(arenaID: subArenaID, index: compactedIdx)
                        arenas[item.snapshot.arenaID] = item.snapshot
                        replacedBySubArena[newDirRef] = item.snapshot.arenaID
                        subArenaParentSlot[item.snapshot.arenaID] = newDirRef
                    }
                }
            }

            attachReplacedSubtree(at: canonDir, subSnapshot: finalized.snapshot, preservedLinks: links)
        }
    }

    /// Flattens `baseSnapshot` + all overlay patches into a single compacted `DiskSnapshot`
    /// and returns a `[NodeRef: NodeRef]` map so selection, breadcrumbs, zoom root, and the review list stay valid.
    public func compact(newArenaID: UUID = UUID()) -> (snapshot: DiskSnapshot, remap: [NodeRef: NodeRef]) {
        var newNodes = ContiguousArray<FileNode>()
        newNodes.reserveCapacity(baseSnapshot.nodeCount)
        var newNames: [UInt8] = []
        newNames.reserveCapacity(baseSnapshot.names.count)
        var remap: [NodeRef: NodeRef] = [:]

        let rootCanon = canonicalRef(for: baseSnapshot.rootRef)
        guard let rootNode = node(at: rootCanon) else {
            return (baseSnapshot, [:])
        }

        let rootNameBytes = Array(name(of: rootCanon).utf8)
        newNames.append(contentsOf: rootNameBytes)

        var compactedRoot = rootNode
        compactedRoot.parentIdx = -1
        compactedRoot.firstChildIdx = -1
        compactedRoot.childCount = 0
        compactedRoot.nameOffset = 0
        compactedRoot.nameLength = UInt16(clamping: rootNameBytes.count)
        compactedRoot.allocatedSize = effectiveAllocatedSize(of: rootCanon)
        newNodes.append(compactedRoot)
        remap[rootCanon] = NodeRef(arenaID: newArenaID, index: 0)

        // BFS traversal building a clean contiguous sorted arena.
        var queue: [(sourceRef: NodeRef, newIdx: Int32)] = [(rootCanon, 0)]
        var head = 0

        while head < queue.count {
            let (sourceParentRef, newParentIdx) = queue[head]
            head += 1

            let childRefs = children(of: sourceParentRef, sortedByEffectiveSize: true)
            guard !childRefs.isEmpty else {
                newNodes[Int(newParentIdx)].firstChildIdx = -1
                newNodes[Int(newParentIdx)].childCount = 0
                continue
            }

            let newFirst = Int32(newNodes.count)
            newNodes[Int(newParentIdx)].firstChildIdx = newFirst
            newNodes[Int(newParentIdx)].childCount = Int32(childRefs.count)

            for childSourceRef in childRefs {
                let canonChild = canonicalRef(for: childSourceRef)
                guard var childNode = node(at: canonChild) else { continue }
                let childNameBytes = Array(name(of: canonChild).utf8)
                let offset = UInt32(newNames.count)
                newNames.append(contentsOf: childNameBytes)

                childNode.parentIdx = newParentIdx
                childNode.firstChildIdx = -1
                childNode.childCount = 0
                childNode.nameOffset = offset
                childNode.nameLength = UInt16(clamping: childNameBytes.count)
                childNode.allocatedSize = effectiveAllocatedSize(of: canonChild)

                let newChildIdx = Int32(newNodes.count)
                newNodes.append(childNode)
                remap[canonChild] = NodeRef(arenaID: newArenaID, index: newChildIdx)

                if childNode.isDirectory {
                    queue.append((canonChild, newChildIdx))
                }
            }
        }

        // Recompute descendantCount bottom-up cleanly.
        if newNodes.count > 1 {
            for i in 0 ..< newNodes.count {
                newNodes[i].descendantCount = 0
            }
            for i in stride(from: newNodes.count - 1, through: 1, by: -1) {
                let p = Int(newNodes[i].parentIdx)
                if p >= 0 && p < i {
                    newNodes[p].descendantCount &+= (1 &+ newNodes[i].descendantCount)
                }
            }
        }

        let oldMeta = baseSnapshot.metadata
        let newMeta = SnapshotMetadata(
            rootDisplayPath: oldMeta.rootDisplayPath,
            scanRootPath: oldMeta.scanRootPath,
            stripDisplayPrefix: oldMeta.stripDisplayPrefix,
            timestamp: Date(),
            fdaGranted: oldMeta.fdaGranted,
            isFullDataVolume: oldMeta.isFullDataVolume,
            inaccessibleCount: oldMeta.inaccessibleCount,
            inaccessiblePaths: oldMeta.inaccessiblePaths,
            datalessDirCount: oldMeta.datalessDirCount,
            datalessFileCount: oldMeta.datalessFileCount,
            hardLinkDuplicatesRemoved: oldMeta.hardLinkDuplicatesRemoved,
            cloneDeduplicatedBytes: oldMeta.cloneDeduplicatedBytes,
            cloneAccountingActive: oldMeta.cloneAccountingActive,
            lastFSEventID: latestFSEventID,
            scanDurationSeconds: oldMeta.scanDurationSeconds,
            localSnapshotCount: oldMeta.localSnapshotCount,
            approximatePurgeableBytes: oldMeta.approximatePurgeableBytes
        )

        let compacted = DiskSnapshot(
            arenaID: newArenaID,
            nodes: .owned(newNodes),
            names: .owned(newNames),
            metadata: newMeta
        )

        self.baseSnapshot = compacted
        self.arenas = [newArenaID: compacted]
        self.tombstones.removeAll()
        self.sizeDeltas.removeAll()
        self.replacedBySubArena.removeAll()
        self.subArenaParentSlot.removeAll()
        self.preservedLinks.removeAll()
        self.overlayVersion = 0

        return (compacted, remap)
    }

    private func propagateDelta(_ delta: Int64, startingAtParentOf ref: NodeRef) {
        var cursor = parentRef(of: ref)
        var guardDepth = 0
        while let cur = cursor, guardDepth < 128 {
            guardDepth += 1
            let canon = canonicalRef(for: cur)
            sizeDeltas[canon, default: 0] &+= delta
            cursor = parentRef(of: canon)
        }
    }
}
