import Darwin
import Foundation
import Synchronization

/// Owns an `mmap`'d read-only memory region and calls `munmap` on deallocation.
public final class MappedRegion: @unchecked Sendable {
    public let baseAddress: UnsafeRawPointer
    public let byteCount: Int

    public init(fileURL: URL) throws {
        let fd = Darwin.open(fileURL.path, O_RDONLY)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let size = Int(st.st_size)
        guard size > 0 else {
            // Empty mapping backed by a 1-byte static pointer so baseAddress is always valid.
            self.baseAddress = UnsafeRawPointer(bitPattern: 0x1000)!
            self.byteCount = 0
            return
        }

        guard let ptr = Darwin.mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0),
              ptr != MAP_FAILED else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM)
        }
        self.baseAddress = UnsafeRawPointer(ptr)
        self.byteCount = size
    }

    deinit {
        if byteCount > 0 {
            Darwin.munmap(UnsafeMutableRawPointer(mutating: baseAddress), byteCount)
        }
    }
}

/// Read-only storage for `FileNode` records, supporting either owned arrays or zero-copy `mmap`.
public enum NodeStorage: @unchecked Sendable {
    case owned(ContiguousArray<FileNode>)
    case mapped(MappedRegion, count: Int)

    @inlinable
    public var count: Int {
        switch self {
        case .owned(let array): return array.count
        case .mapped(_, let count): return count
        }
    }

    @inlinable
    public func node(at index: Int32) -> FileNode {
        let idx = Int(index)
        switch self {
        case .owned(let array):
            return array[idx]
        case .mapped(let region, let count):
            precondition(idx >= 0 && idx < count, "FileNode index out of bounds")
            return region.baseAddress
                .assumingMemoryBound(to: FileNode.self)[idx]
        }
    }

    @inlinable
    public func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<FileNode>) throws -> R) rethrows -> R {
        switch self {
        case .owned(let array):
            return try array.withUnsafeBufferPointer(body)
        case .mapped(let region, let count):
            if count == 0 {
                return try body(UnsafeBufferPointer(start: nil, count: 0))
            }
            let ptr = region.baseAddress.assumingMemoryBound(to: FileNode.self)
            return try body(UnsafeBufferPointer(start: ptr, count: count))
        }
    }
}

/// Read-only storage for UTF-8 filenames, supporting either owned byte arrays or zero-copy `mmap`.
public enum NameStorage: @unchecked Sendable {
    case owned([UInt8])
    case mapped(MappedRegion, count: Int)

    @inlinable
    public var count: Int {
        switch self {
        case .owned(let bytes): return bytes.count
        case .mapped(_, let count): return count
        }
    }

    @inlinable
    public func withUnsafeBufferPointer<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        switch self {
        case .owned(let bytes):
            return try bytes.withUnsafeBufferPointer(body)
        case .mapped(let region, let count):
            if count == 0 {
                return try body(UnsafeBufferPointer(start: nil, count: 0))
            }
            let ptr = region.baseAddress.assumingMemoryBound(to: UInt8.self)
            return try body(UnsafeBufferPointer(start: ptr, count: count))
        }
    }
}

/// Scan telemetry and metadata captured alongside the snapshot arena.
public struct SnapshotMetadata: Sendable, Codable, Equatable {
    public let rootDisplayPath: String
    public let scanRootPath: String
    public let stripDisplayPrefix: String?
    public let timestamp: Date
    public let fdaGranted: Bool
    public let isFullDataVolume: Bool
    public let inaccessibleCount: Int
    public let inaccessiblePaths: [String]
    public let datalessDirCount: Int
    public let datalessFileCount: Int
    public let hardLinkDuplicatesRemoved: Int
    public let cloneDeduplicatedBytes: UInt64
    public let cloneAccountingActive: Bool
    public let lastFSEventID: UInt64
    public let scanDurationSeconds: Double
    public let localSnapshotCount: Int
    public let approximatePurgeableBytes: UInt64?

    public init(
        rootDisplayPath: String,
        scanRootPath: String,
        stripDisplayPrefix: String? = nil,
        timestamp: Date = Date(),
        fdaGranted: Bool,
        isFullDataVolume: Bool,
        inaccessibleCount: Int = 0,
        inaccessiblePaths: [String] = [],
        datalessDirCount: Int = 0,
        datalessFileCount: Int = 0,
        hardLinkDuplicatesRemoved: Int = 0,
        cloneDeduplicatedBytes: UInt64 = 0,
        cloneAccountingActive: Bool = false,
        lastFSEventID: UInt64 = 0,
        scanDurationSeconds: Double = 0,
        localSnapshotCount: Int = 0,
        approximatePurgeableBytes: UInt64? = nil
    ) {
        self.rootDisplayPath = rootDisplayPath
        self.scanRootPath = scanRootPath
        self.stripDisplayPrefix = stripDisplayPrefix
        self.timestamp = timestamp
        self.fdaGranted = fdaGranted
        self.isFullDataVolume = isFullDataVolume
        self.inaccessibleCount = inaccessibleCount
        self.inaccessiblePaths = inaccessiblePaths
        self.datalessDirCount = datalessDirCount
        self.datalessFileCount = datalessFileCount
        self.hardLinkDuplicatesRemoved = hardLinkDuplicatesRemoved
        self.cloneDeduplicatedBytes = cloneDeduplicatedBytes
        self.cloneAccountingActive = cloneAccountingActive
        self.lastFSEventID = lastFSEventID
        self.scanDurationSeconds = scanDurationSeconds
        self.localSnapshotCount = localSnapshotCount
        self.approximatePurgeableBytes = approximatePurgeableBytes
    }
}

/// Immutable, thread-safe snapshot of a filesystem tree backed by packed contiguous arrays or `mmap`.
public struct DiskSnapshot: Sendable {
    public let arenaID: UUID
    public let nodes: NodeStorage
    public let names: NameStorage
    public let metadata: SnapshotMetadata

    public init(
        arenaID: UUID = UUID(),
        nodes: NodeStorage,
        names: NameStorage,
        metadata: SnapshotMetadata
    ) {
        self.arenaID = arenaID
        self.nodes = nodes
        self.names = names
        self.metadata = metadata
    }

    @inlinable
    public var nodeCount: Int { nodes.count }

    @inlinable
    public var rootRef: NodeRef { NodeRef(arenaID: arenaID, index: 0) }

    @inlinable
    public func node(at index: Int32) -> FileNode {
        nodes.node(at: index)
    }

    /// Returns the raw UTF-8 filename bytes for `index` without heap allocation where possible.
    public func name(at index: Int32) -> String {
        let node = nodes.node(at: index)
        let start = Int(node.nameOffset)
        let len = Int(node.nameLength)
        guard len > 0 else { return "" }
        return names.withUnsafeBufferPointer { buf in
            let slice = UnsafeBufferPointer(rebasing: buf[start ..< (start + len)])
            return String(decoding: slice, as: UTF8.self)
        }
    }

    /// Compares the UTF-8 name bytes of two nodes lexicographically.
    public func compareNames(_ lhsIdx: Int32, _ rhsIdx: Int32) -> Int {
        let lhs = nodes.node(at: lhsIdx)
        let rhs = nodes.node(at: rhsIdx)
        return names.withUnsafeBufferPointer { buf in
            let lStart = Int(lhs.nameOffset)
            let lLen = Int(lhs.nameLength)
            let rStart = Int(rhs.nameOffset)
            let rLen = Int(rhs.nameLength)
            let minLen = min(lLen, rLen)
            for i in 0 ..< minLen {
                let lb = buf[lStart + i]
                let rb = buf[rStart + i]
                if lb != rb {
                    return lb < rb ? -1 : 1
                }
            }
            if lLen == rLen { return 0 }
            return lLen < rLen ? -1 : 1
        }
    }

    /// Reconstructs the display path (stripping `/System/Volumes/Data` when configured).
    public func displayPath(for index: Int32) -> String {
        let raw = fullDiskPath(for: index)
        if let prefix = metadata.stripDisplayPrefix, !prefix.isEmpty {
            if raw == prefix {
                return "/"
            }
            if raw.hasPrefix(prefix + "/") {
                let stripped = String(raw.dropFirst(prefix.count))
                return stripped.isEmpty ? "/" : stripped
            }
        }
        return raw
    }

    /// Reconstructs the real on-disk POSIX path by walking `parentIdx` up to root.
    public func fullDiskPath(for index: Int32) -> String {
        guard nodeCount > 0 else { return metadata.scanRootPath }
        let targetNode = nodes.node(at: index)
        if targetNode.isVirtual {
            return name(at: index)
        }

        var segments: [String] = []
        var cursor = index
        while cursor > 0 {
            let n = nodes.node(at: cursor)
            if !n.isVirtual {
                segments.append(name(at: cursor))
            }
            cursor = n.parentIdx
        }

        let base = metadata.scanRootPath
        if segments.isEmpty { return base }
        let joined = segments.reversed().joined(separator: "/")
        if base == "/" {
            return "/" + joined
        }
        return base + "/" + joined
    }

    /// Returns the index range of direct children for `index`.
    @inlinable
    public func childIndices(of index: Int32) -> Range<Int32> {
        let node = nodes.node(at: index)
        guard node.childCount > 0, node.firstChildIdx >= 0 else {
            return 0 ..< 0
        }
        return node.firstChildIdx ..< (node.firstChildIdx + node.childCount)
    }

    /// Looks up a direct child by exact UTF-8 name within a directory.
    public func findChild(named targetName: String, in parentIdx: Int32) -> Int32? {
        let range = childIndices(of: parentIdx)
        guard !range.isEmpty else { return nil }
        let targetBytes = Array(targetName.utf8)
        return names.withUnsafeBufferPointer { buf in
            for idx in range {
                let child = nodes.node(at: idx)
                if Int(child.nameLength) != targetBytes.count { continue }
                let offset = Int(child.nameOffset)
                var match = true
                for j in 0 ..< targetBytes.count where buf[offset + j] != targetBytes[j] {
                    match = false
                    break
                }
                if match { return idx }
            }
            return nil
        }
    }
}

// MARK: - Thread-Safe Arena Builder, Attribution, Rollup & BFS Compaction

/// Single entry parsed from `getattrlistbulk` in a worker's local batch before locking.
public struct PendingEntry: Sendable {
    public var nameStartInBatch: Int
    public var nameLength: UInt16
    public var allocatedSize: UInt64
    public var logicalSize: UInt64
    public var modTime: UInt32
    public var flags: NodeFlags
    public var fileID: UInt64
    public var devID: Int32
    public var linkCount: UInt32
    public var cloneID: UInt64?
    public var privateSize: UInt64?
    public var isMountPoint: Bool

    public init(
        nameStartInBatch: Int,
        nameLength: UInt16,
        allocatedSize: UInt64,
        logicalSize: UInt64,
        modTime: UInt32,
        flags: NodeFlags,
        fileID: UInt64 = 0,
        devID: Int32 = 0,
        linkCount: UInt32 = 1,
        cloneID: UInt64? = nil,
        privateSize: UInt64? = nil,
        isMountPoint: Bool = false
    ) {
        self.nameStartInBatch = nameStartInBatch
        self.nameLength = nameLength
        self.allocatedSize = allocatedSize
        self.logicalSize = logicalSize
        self.modTime = modTime
        self.flags = flags
        self.fileID = fileID
        self.devID = devID
        self.linkCount = linkCount
        self.cloneID = cloneID
        self.privateSize = privateSize
        self.isMountPoint = isMountPoint
    }
}

public struct CloneRecord: Sendable {
    public let nodeIndex: Int32
    public let allocatedSize: UInt64
    public let privateSize: UInt64
}

/// Mutable arena builder collecting directory batches under a `Mutex`, then performing
/// deterministic attribution, reverse-linear rollup, and BFS compaction.
public final class FileTreeArenaBuilder: @unchecked Sendable {
    private struct State {
        var nodes: ContiguousArray<FileNode> = []
        var nameBytes: [UInt8] = []
        var hardLinkGroups: [FileIdentity: [Int32]] = [:]
        var cloneGroups: [UInt64: [CloneRecord]] = [:]
        var inaccessiblePaths: [String] = []
        var datalessDirCount: Int = 0
        var datalessFileCount: Int = 0
    }

    private let state: Mutex<State>

    public init(rootName: String, initialNodeCapacity: Int = 4096) {
        var initial = State()
        initial.nodes.reserveCapacity(initialNodeCapacity)
        initial.nameBytes.reserveCapacity(initialNodeCapacity * 20)

        let bytes = Array(rootName.utf8)
        initial.nameBytes.append(contentsOf: bytes)
        let rootNode = FileNode(
            allocatedSize: 0,
            logicalSize: 0,
            parentIdx: -1,
            firstChildIdx: -1,
            childCount: 0,
            nameOffset: 0,
            descendantCount: 0,
            modTime: 0,
            reserved: 0,
            nameLength: UInt16(clamping: bytes.count),
            flags: [.isDirectory]
        )
        initial.nodes.append(rootNode)
        self.state = Mutex(initial)
    }

    /// Appends a complete directory's children contiguously under a single mutex acquisition.
    /// Returns `(firstChildIdx, childCount)` and the indices of newly added subdirectories.
    @discardableResult
    public func appendDirectoryBatch(
        parentIdx: Int32,
        entries: [PendingEntry],
        batchNameBytes: [UInt8],
        parentFlagsToSet: NodeFlags = []
    ) -> (firstChildIdx: Int32, childDirectories: [Int32]) {
        state.withLock { s in
            precondition(
                s.nodes[Int(parentIdx)].firstChildIdx == -1,
                "appendDirectoryBatch must be called at most once per parent directory"
            )
            if !parentFlagsToSet.isEmpty {
                s.nodes[Int(parentIdx)].flags.formUnion(parentFlagsToSet)
            }
            guard !entries.isEmpty else {
                return (-1, [])
            }

            let firstChildIdx = Int32(s.nodes.count)
            let nameBaseOffset = s.nameBytes.count
            s.nameBytes.append(contentsOf: batchNameBytes)

            var childDirs: [Int32] = []
            childDirs.reserveCapacity(entries.count / 8 + 1)

            for entry in entries {
                let nodeIdx = Int32(s.nodes.count)
                let offset = UInt32(nameBaseOffset + entry.nameStartInBatch)
                let node = FileNode(
                    allocatedSize: entry.allocatedSize,
                    logicalSize: entry.logicalSize,
                    parentIdx: parentIdx,
                    firstChildIdx: -1,
                    childCount: 0,
                    nameOffset: offset,
                    descendantCount: 0,
                    modTime: entry.modTime,
                    reserved: 0,
                    nameLength: entry.nameLength,
                    flags: entry.flags
                )
                s.nodes.append(node)

                if entry.flags.contains(.isDataless) {
                    s.datalessFileCount += 1
                }
                if entry.flags.contains(.isDirectory) && !entry.flags.contains(.isSymlink) {
                    childDirs.append(nodeIdx)
                } else {
                    if entry.linkCount > 1 && entry.fileID != 0 {
                        let identity = FileIdentity(devID: entry.devID, fileID: entry.fileID)
                        s.hardLinkGroups[identity, default: []].append(nodeIdx)
                    }
                    if let cloneID = entry.cloneID,
                       cloneID != 0,
                       let priv = entry.privateSize,
                       priv < entry.allocatedSize {
                        s.cloneGroups[cloneID, default: []].append(
                            CloneRecord(
                                nodeIndex: nodeIdx,
                                allocatedSize: entry.allocatedSize,
                                privateSize: priv
                            )
                        )
                    }
                }
            }

            s.nodes[Int(parentIdx)].firstChildIdx = firstChildIdx
            s.nodes[Int(parentIdx)].childCount = Int32(entries.count)
            return (firstChildIdx, childDirs)
        }
    }

    public func recordInaccessible(nodeIdx: Int32, path: String) {
        state.withLock { s in
            s.nodes[Int(nodeIdx)].flags.insert(.isInaccessible)
            s.inaccessiblePaths.append(path)
        }
    }

    public func recordDatalessDirectory(nodeIdx: Int32) {
        state.withLock { s in
            s.nodes[Int(nodeIdx)].flags.insert(.isDatalessDir)
            s.datalessDirCount += 1
        }
    }

    /// Inserts a virtual top-level child directly under root (`0`) before rollup & compaction.
    public func appendVirtualRootChild(name: String, allocatedSize: UInt64, logicalSize: UInt64 = 0) {
        state.withLock { s in
            let bytes = Array(name.utf8)
            let nameOffset = UInt32(s.nameBytes.count)
            s.nameBytes.append(contentsOf: bytes)

            let childIdx = Int32(s.nodes.count)
            let node = FileNode(
                allocatedSize: allocatedSize,
                logicalSize: logicalSize,
                parentIdx: 0,
                firstChildIdx: -1,
                childCount: 0,
                nameOffset: nameOffset,
                descendantCount: 0,
                modTime: 0,
                reserved: 0,
                nameLength: UInt16(clamping: bytes.count),
                flags: [.isVirtual]
            )
            s.nodes.append(node)

            // Root may already have children if root was scanned; to keep root's children contiguous,
            // we insert virtual nodes only when root's children are either empty or we re-link root cleanly
            // via a temporary wrapper array during finalization.
            // Simplest invariant: appendVirtualRootChild is called only via finalize() or before scanning.
            if s.nodes[0].childCount == 0 {
                s.nodes[0].firstChildIdx = childIdx
                s.nodes[0].childCount = 1
            } else if s.nodes[0].firstChildIdx + s.nodes[0].childCount == childIdx {
                s.nodes[0].childCount += 1
            } else {
                // Root already had children appended earlier and subsequent subdirectories after it.
                // Copy root's existing children + new virtual node into a contiguous tail slice.
                let oldFirst = Int(s.nodes[0].firstChildIdx)
                let oldCount = Int(s.nodes[0].childCount)
                let newFirst = Int32(s.nodes.count - 1) // start right before the virtual node we just pushed
                let virtualNode = s.nodes.removeLast()
                for offset in 0 ..< oldCount {
                    var moved = s.nodes[oldFirst + offset]
                    let oldChildIdx = Int32(oldFirst + offset)
                    let newChildIdx = Int32(s.nodes.count)
                    // Repoint grandchildren's parentIdx to moved directory slot.
                    if moved.childCount > 0, moved.firstChildIdx >= 0 {
                        let gcStart = Int(moved.firstChildIdx)
                        let gcEnd = gcStart + Int(moved.childCount)
                        for gc in gcStart ..< gcEnd {
                            s.nodes[gc].parentIdx = newChildIdx
                        }
                    }
                    // Update hardlink & clone index references if needed (root children are top-level dirs mostly).
                    if moved.childCount == 0 && !moved.isDirectory {
                        for (k, var list) in s.hardLinkGroups {
                            if let pos = list.firstIndex(of: oldChildIdx) {
                                list[pos] = newChildIdx
                                s.hardLinkGroups[k] = list
                            }
                        }
                    }
                    moved.parentIdx = 0
                    s.nodes.append(moved)
                }
                s.nodes.append(virtualNode)
                s.nodes[0].firstChildIdx = newFirst
                s.nodes[0].childCount = Int32(oldCount + 1)
            }
        }
    }

    public struct FinalizedResult: Sendable {
        public let snapshot: DiskSnapshot
        public let compactionRemap: [Int32] // oldIndex -> newIndex
    }

    /// Runs deterministic hard-link & clone attribution, reverse-linear rollup, and BFS compaction.
    /// Optionally invokes `virtualChildrenProvider(scannedDataBytes)` to append virtual root slices
    /// (e.g. Sealed System Volume and Hidden/Snapshots) before final compaction.
    public func finalize(
        arenaID: UUID = UUID(),
        metadataBase: SnapshotMetadata,
        enableCloneAccounting: Bool = true,
        virtualChildrenProvider: ((_ scannedBytes: UInt64) -> [(name: String, allocated: UInt64, logical: UInt64)])? = nil
    ) -> FinalizedResult {
        var s = state.withLock { existing in
            let moved = existing
            existing = State()
            return moved
        }

        // Helper for deterministic relative path comparison (shortest path, then lexicographic UTF-8).
        func pathBytesFor(_ index: Int32) -> [UInt8] {
            var parts: [ArraySlice<UInt8>] = []
            var cur = index
            while cur > 0 {
                let n = s.nodes[Int(cur)]
                let start = Int(n.nameOffset)
                let end = start + Int(n.nameLength)
                parts.append(s.nameBytes[start ..< end])
                cur = n.parentIdx
            }
            var out: [UInt8] = []
            for part in parts.reversed() {
                if !out.isEmpty { out.append(0x2F) } // '/'
                out.append(contentsOf: part)
            }
            return out
        }

        func pickCanonicalIndex(_ candidates: [Int32]) -> Int32 {
            var best = candidates[0]
            var bestPath = pathBytesFor(best)
            for candidate in candidates.dropFirst() {
                let candPath = pathBytesFor(candidate)
                if candPath.count < bestPath.count ||
                    (candPath.count == bestPath.count && candPath.lexicographicallyPrecedes(bestPath)) {
                    best = candidate
                    bestPath = candPath
                }
            }
            return best
        }

        // 1. Deterministic Hard-Link Attribution
        var hardLinkDupsRemoved = 0
        for (_, indices) in s.hardLinkGroups where indices.count > 1 {
            let canonical = pickCanonicalIndex(indices)
            for idx in indices where idx != canonical {
                s.nodes[Int(idx)].flags.insert(.isHardLinkDup)
                s.nodes[Int(idx)].allocatedSize = 0
                hardLinkDupsRemoved += 1
            }
        }

        // 2. Deterministic APFS Clone Attribution (only when clone accounting is enabled)
        var cloneDedupBytes: UInt64 = 0
        if enableCloneAccounting {
            for (_, records) in s.cloneGroups where records.count > 1 {
                let activeRecords = records.filter { !s.nodes[Int($0.nodeIndex)].flags.contains(.isHardLinkDup) }
                guard activeRecords.count > 1 else { continue }

                let canonical = pickCanonicalIndex(activeRecords.map(\.nodeIndex))
                var maxShared: UInt64 = 0
                for rec in activeRecords {
                    let shared = rec.allocatedSize > rec.privateSize ? (rec.allocatedSize - rec.privateSize) : 0
                    if shared > maxShared { maxShared = shared }
                    s.nodes[Int(rec.nodeIndex)].allocatedSize = rec.privateSize
                    if rec.nodeIndex != canonical {
                        cloneDedupBytes &+= shared
                    }
                }
                s.nodes[Int(canonical)].allocatedSize &+= maxShared
            }
        }

        // 3. Reverse-linear rollup (valid because childIdx > parentIdx prior to sorting)
        if s.nodes.count > 1 {
            for i in stride(from: s.nodes.count - 1, through: 1, by: -1) {
                let child = s.nodes[i]
                let p = Int(child.parentIdx)
                precondition(p >= 0 && p < i, "Tree invariant violated: parentIdx \(p) must precede childIdx \(i)")
                s.nodes[p].allocatedSize &+= child.allocatedSize
                s.nodes[p].logicalSize &+= child.logicalSize
                s.nodes[p].descendantCount &+= (1 &+ child.descendantCount)
            }
        }

        let scannedBytes = s.nodes[0].allocatedSize

        // Append virtual root children (SSV, Snapshots/Unaccounted) after computing scannedBytes.
        // We compute virtual slices directly and apply their sizes to root.
        var virtualNodesToAppend: [FileNode] = []
        if let virtualSlices = virtualChildrenProvider?(scannedBytes), !virtualSlices.isEmpty {
            for slice in virtualSlices where slice.allocated > 0 || slice.logical > 0 {
                let bytes = Array(slice.name.utf8)
                let offset = UInt32(s.nameBytes.count)
                s.nameBytes.append(contentsOf: bytes)
                let vNode = FileNode(
                    allocatedSize: slice.allocated,
                    logicalSize: slice.logical,
                    parentIdx: 0,
                    firstChildIdx: -1,
                    childCount: 0,
                    nameOffset: offset,
                    descendantCount: 0,
                    modTime: 0,
                    reserved: 0,
                    nameLength: UInt16(clamping: bytes.count),
                    flags: [.isVirtual]
                )
                virtualNodesToAppend.append(vNode)
                s.nodes[0].allocatedSize &+= slice.allocated
                s.nodes[0].logicalSize &+= slice.logical
                s.nodes[0].descendantCount &+= 1
            }
        }

        // 4. BFS Compaction + Descending Size Sort (with ascending UTF-8 name tie-break)
        let totalCount = s.nodes.count + virtualNodesToAppend.count
        var finalNodes = ContiguousArray<FileNode>()
        finalNodes.reserveCapacity(totalCount)
        var remap = [Int32](repeating: -1, count: s.nodes.count)

        func compareOldNames(_ aIdx: Int32, _ bIdx: Int32, nodesList: ContiguousArray<FileNode>) -> Bool {
            let a = nodesList[Int(aIdx)]
            let b = nodesList[Int(bIdx)]
            if a.allocatedSize != b.allocatedSize {
                return a.allocatedSize > b.allocatedSize
            }
            let aStart = Int(a.nameOffset)
            let aLen = Int(a.nameLength)
            let bStart = Int(b.nameOffset)
            let bLen = Int(b.nameLength)
            let minLen = min(aLen, bLen)
            for k in 0 ..< minLen {
                let ab = s.nameBytes[aStart + k]
                let bb = s.nameBytes[bStart + k]
                if ab != bb { return ab < bb }
            }
            return aLen < bLen
        }

        var rootCopy = s.nodes[0]
        rootCopy.parentIdx = -1
        rootCopy.firstChildIdx = -1
        finalNodes.append(rootCopy)
        remap[0] = 0

        var queue: [(oldIdx: Int32, newIdx: Int32)] = [(0, 0)]
        queue.reserveCapacity(max(64, s.nodes.count / 8))
        var head = 0

        // Temporary index array for virtual nodes appended only at root (negative sentinel or appended index)
        let virtualStartOldIdx = s.nodes.count
        if !virtualNodesToAppend.isEmpty {
            s.nodes.append(contentsOf: virtualNodesToAppend)
        }

        while head < queue.count {
            let (oldParentIdx, newParentIdx) = queue[head]
            head += 1

            let oldParent = s.nodes[Int(oldParentIdx)]
            var childOldIndices: [Int32] = []
            if oldParent.childCount > 0, oldParent.firstChildIdx >= 0 {
                let start = Int(oldParent.firstChildIdx)
                let end = start + Int(oldParent.childCount)
                childOldIndices.reserveCapacity(Int(oldParent.childCount) + (oldParentIdx == 0 ? virtualNodesToAppend.count : 0))
                for idx in start ..< end {
                    childOldIndices.append(Int32(idx))
                }
            }
            if oldParentIdx == 0 && !virtualNodesToAppend.isEmpty {
                for vOffset in 0 ..< virtualNodesToAppend.count {
                    childOldIndices.append(Int32(virtualStartOldIdx + vOffset))
                }
            }

            guard !childOldIndices.isEmpty else {
                finalNodes[Int(newParentIdx)].firstChildIdx = -1
                finalNodes[Int(newParentIdx)].childCount = 0
                continue
            }

            childOldIndices.sort { compareOldNames($0, $1, nodesList: s.nodes) }

            let newFirst = Int32(finalNodes.count)
            finalNodes[Int(newParentIdx)].firstChildIdx = newFirst
            finalNodes[Int(newParentIdx)].childCount = Int32(childOldIndices.count)

            for oldChildIdx in childOldIndices {
                var childCopy = s.nodes[Int(oldChildIdx)]
                childCopy.parentIdx = newParentIdx
                childCopy.firstChildIdx = -1
                let newChildIdx = Int32(finalNodes.count)
                if Int(oldChildIdx) < remap.count {
                    remap[Int(oldChildIdx)] = newChildIdx
                }
                finalNodes.append(childCopy)

                if childCopy.isDirectory && childCopy.childCount > 0 {
                    queue.append((oldChildIdx, newChildIdx))
                }
            }
        }

        let updatedMeta = SnapshotMetadata(
            rootDisplayPath: metadataBase.rootDisplayPath,
            scanRootPath: metadataBase.scanRootPath,
            stripDisplayPrefix: metadataBase.stripDisplayPrefix,
            timestamp: metadataBase.timestamp,
            fdaGranted: metadataBase.fdaGranted,
            isFullDataVolume: metadataBase.isFullDataVolume,
            inaccessibleCount: s.inaccessiblePaths.count,
            inaccessiblePaths: s.inaccessiblePaths,
            datalessDirCount: s.datalessDirCount,
            datalessFileCount: s.datalessFileCount,
            hardLinkDuplicatesRemoved: hardLinkDupsRemoved,
            cloneDeduplicatedBytes: cloneDedupBytes,
            cloneAccountingActive: enableCloneAccounting,
            lastFSEventID: metadataBase.lastFSEventID,
            scanDurationSeconds: metadataBase.scanDurationSeconds,
            localSnapshotCount: metadataBase.localSnapshotCount,
            approximatePurgeableBytes: metadataBase.approximatePurgeableBytes
        )

        let snapshot = DiskSnapshot(
            arenaID: arenaID,
            nodes: .owned(finalNodes),
            names: .owned(s.nameBytes),
            metadata: updatedMeta
        )

        return FinalizedResult(snapshot: snapshot, compactionRemap: remap)
    }
}
