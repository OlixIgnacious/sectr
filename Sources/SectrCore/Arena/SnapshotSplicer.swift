import Foundation

/// Builds a new immutable `DiskSnapshot` from a base snapshot plus subtree edits, in one pass.
///
/// This replaces the old live patch layer (tombstones, size deltas, sub-arenas, links, compaction):
/// instead of patching a shared tree under a lock, callers compute edits, splice off the main actor
/// and swap in the result. Untouched subtrees are copied as they are; only the sibling lists along
/// the edited paths are re-sorted.
public enum SnapshotSplicer {
    public enum Edit: Sendable {
        /// Replaces the subtree at `index` with the root of `snapshot`: a fresh scan of that folder,
        /// or a one-node record for a file. Replacing the root returns the new snapshot as is.
        case replace(index: Int32, with: DiskSnapshot)
        /// Removes the subtree at `index`, e.g. after it was moved to the Trash.
        case remove(index: Int32)
        /// Adds the root of `snapshot` as a new child of the directory at `parent`.
        case insert(parent: Int32, DiskSnapshot)
    }

    private struct Delta {
        var allocated: Int64 = 0
        var logical: Int64 = 0
        var descendants: Int64 = 0
    }

    /// Applies `edits` to `base`. Edits on nodes inside a subtree that another edit replaces or
    /// removes are ignored. Returns `base` unchanged when no edit applies.
    public static func apply(
        _ edits: [Edit],
        to base: DiskSnapshot,
        metadata: SnapshotMetadata? = nil
    ) -> DiskSnapshot {
        let count = base.nodeCount
        guard count > 0, !edits.isEmpty else { return base }

        func isValid(_ i: Int32) -> Bool { i >= 0 && Int(i) < count }
        func parent(_ i: Int32) -> Int32 { base.node(at: i).parentIdx }

        // Source 0 is `base`; source k > 0 is subs[k - 1].
        var subs: [DiskSnapshot] = []
        var replaced: [Int32: Int] = [:]
        var removed = Set<Int32>()
        var inserts: [Int32: [Int]] = [:]
        var targeted = Set<Int32>()

        for edit in edits {
            switch edit {
            case .replace(let i, let sub):
                guard isValid(i), sub.nodeCount > 0, !targeted.contains(i) else { continue }
                if i == 0 {
                    return DiskSnapshot(nodes: sub.nodes, names: sub.names, metadata: metadata ?? base.metadata)
                }
                targeted.insert(i)
                subs.append(sub)
                replaced[i] = subs.count
            case .remove(let i):
                guard isValid(i), i != 0, !targeted.contains(i) else { continue }
                targeted.insert(i)
                removed.insert(i)
            case .insert(let p, let sub):
                guard isValid(p), sub.nodeCount > 0, base.node(at: p).isDirectory else { continue }
                subs.append(sub)
                inserts[p, default: []].append(subs.count)
            }
        }

        // Drop edits that sit inside a subtree another edit already replaces or removes.
        func hasTargetedAncestor(from start: Int32) -> Bool {
            var cursor = start
            while cursor >= 0 {
                if targeted.contains(cursor) { return true }
                cursor = parent(cursor)
            }
            return false
        }
        for i in Array(replaced.keys) where hasTargetedAncestor(from: parent(i)) {
            replaced[i] = nil
        }
        for i in Array(removed) where hasTargetedAncestor(from: parent(i)) {
            removed.remove(i)
        }
        for p in Array(inserts.keys) where hasTargetedAncestor(from: p) {
            inserts[p] = nil
        }
        guard !replaced.isEmpty || !removed.isEmpty || !inserts.isEmpty else { return base }

        // Size and descendant-count changes, propagated to every ancestor. Every node on those
        // chains is "touched": its child list is rebuilt with edits applied and re-sorted.
        var deltas: [Int32: Delta] = [:]
        var touched = Set<Int32>()
        func propagate(_ d: Delta, from start: Int32) {
            var cursor = start
            while cursor >= 0 {
                deltas[cursor, default: Delta()].allocated &+= d.allocated
                deltas[cursor, default: Delta()].logical &+= d.logical
                deltas[cursor, default: Delta()].descendants &+= d.descendants
                touched.insert(cursor)
                cursor = parent(cursor)
            }
        }
        for (i, k) in replaced {
            let old = base.node(at: i)
            let new = subs[k - 1].node(at: 0)
            propagate(Delta(
                allocated: Int64(clamping: new.allocatedSize) &- Int64(clamping: old.allocatedSize),
                logical: Int64(clamping: new.logicalSize) &- Int64(clamping: old.logicalSize),
                descendants: Int64(new.descendantCount) &- Int64(old.descendantCount)
            ), from: parent(i))
        }
        for i in removed {
            let old = base.node(at: i)
            propagate(Delta(
                allocated: -Int64(clamping: old.allocatedSize),
                logical: -Int64(clamping: old.logicalSize),
                descendants: -(1 &+ Int64(old.descendantCount))
            ), from: parent(i))
        }
        for (p, ks) in inserts {
            for k in ks {
                let new = subs[k - 1].node(at: 0)
                propagate(Delta(
                    allocated: Int64(clamping: new.allocatedSize),
                    logical: Int64(clamping: new.logicalSize),
                    descendants: 1 &+ Int64(new.descendantCount)
                ), from: p)
            }
        }

        // Names: the base buffer is reused as is; each sub's buffer is appended after it.
        var names: [UInt8] = []
        names.reserveCapacity(base.names.count + subs.reduce(0) { $0 + $1.names.count })
        base.names.withUnsafeBufferPointer { names.append(contentsOf: $0) }
        var nameBase: [UInt32] = [0]
        for sub in subs {
            nameBase.append(UInt32(clamping: names.count))
            sub.names.withUnsafeBufferPointer { names.append(contentsOf: $0) }
        }

        func source(_ k: Int) -> DiskSnapshot { k == 0 ? base : subs[k - 1] }

        func applied(_ node: FileNode, _ d: Delta?) -> FileNode {
            guard let d else { return node }
            var n = node
            n.allocatedSize = UInt64(clamping: max(0, Int64(clamping: n.allocatedSize) &+ d.allocated))
            n.logicalSize = UInt64(clamping: max(0, Int64(clamping: n.logicalSize) &+ d.logical))
            n.descendantCount = UInt32(clamping: max(0, Int64(n.descendantCount) &+ d.descendants))
            return n
        }

        var out = ContiguousArray<FileNode>()
        out.reserveCapacity(count + subs.reduce(0) { $0 + $1.nodeCount })

        var root = applied(base.node(at: 0), deltas[0])
        root.parentIdx = -1
        root.firstChildIdx = -1
        root.childCount = 0
        out.append(root)

        struct Item {
            let source: Int
            let index: Int32
            let newIndex: Int32
        }
        var queue: [Item] = [Item(source: 0, index: 0, newIndex: 0)]
        queue.reserveCapacity(max(64, count / 8))
        var head = 0

        struct Kid {
            let source: Int
            let index: Int32
            let node: FileNode
        }

        func compareNames(_ a: FileNode, _ b: FileNode) -> Bool {
            names.withUnsafeBufferPointer { buf in
                let aLen = Int(a.nameLength), bLen = Int(b.nameLength)
                let aStart = Int(a.nameOffset), bStart = Int(b.nameOffset)
                for k in 0 ..< min(aLen, bLen) {
                    let x = buf[aStart + k], y = buf[bStart + k]
                    if x != y { return x < y }
                }
                return aLen < bLen
            }
        }

        while head < queue.count {
            let item = queue[head]
            head += 1

            // Fast path: no edits below this directory, so copy its children as they are.
            if item.source != 0 || !touched.contains(item.index) {
                let src = source(item.source)
                let range = src.childIndices(of: item.index)
                guard !range.isEmpty else { continue }
                let shift = nameBase[item.source]
                out[Int(item.newIndex)].firstChildIdx = Int32(out.count)
                out[Int(item.newIndex)].childCount = Int32(range.count)
                src.nodes.withUnsafeBufferPointer { buf in
                    for c in range {
                        var n = buf[Int(c)]
                        let hasKids = n.childCount > 0
                        n.nameOffset &+= shift
                        n.parentIdx = item.newIndex
                        n.firstChildIdx = -1
                        n.childCount = 0
                        let newIndex = Int32(out.count)
                        out.append(n)
                        if hasKids {
                            queue.append(Item(source: item.source, index: c, newIndex: newIndex))
                        }
                    }
                }
                continue
            }

            // Touched directory: apply removals, replacements and inserts, then re-sort by size.
            var kids: [Kid] = []
            for c in base.childIndices(of: item.index) where !removed.contains(c) {
                if let k = replaced[c] {
                    var n = subs[k - 1].node(at: 0)
                    n.nameOffset &+= nameBase[k]
                    kids.append(Kid(source: k, index: 0, node: n))
                } else {
                    kids.append(Kid(source: 0, index: c, node: applied(base.node(at: c), deltas[c])))
                }
            }
            for k in inserts[item.index] ?? [] {
                var n = subs[k - 1].node(at: 0)
                n.nameOffset &+= nameBase[k]
                kids.append(Kid(source: k, index: 0, node: n))
            }
            kids.sort { a, b in
                if a.node.allocatedSize != b.node.allocatedSize {
                    return a.node.allocatedSize > b.node.allocatedSize
                }
                return compareNames(a.node, b.node)
            }
            guard !kids.isEmpty else { continue }

            out[Int(item.newIndex)].firstChildIdx = Int32(out.count)
            out[Int(item.newIndex)].childCount = Int32(kids.count)
            for kid in kids {
                var n = kid.node
                let hasKids = source(kid.source).node(at: kid.index).childCount > 0
                    || (kid.source == 0 && inserts[kid.index] != nil)
                n.parentIdx = item.newIndex
                n.firstChildIdx = -1
                n.childCount = 0
                let newIndex = Int32(out.count)
                out.append(n)
                if hasKids {
                    queue.append(Item(source: kid.source, index: kid.index, newIndex: newIndex))
                }
            }
        }

        return DiskSnapshot(nodes: .owned(out), names: .owned(names), metadata: metadata ?? base.metadata)
    }
}

extension DiskSnapshot {
    /// A one-node snapshot describing a single file (or an entry that isn't scanned into, such as a
    /// symlink or mount point), used to add or update one entry with `SnapshotSplicer`.
    public static func leaf(name: String, entry: PendingEntry, metadata: SnapshotMetadata) -> DiskSnapshot {
        let bytes = Array(name.utf8)
        let node = FileNode(
            allocatedSize: entry.allocatedSize,
            logicalSize: entry.logicalSize,
            parentIdx: -1,
            firstChildIdx: -1,
            childCount: 0,
            nameOffset: 0,
            descendantCount: 0,
            modTime: entry.modTime,
            reserved: 0,
            nameLength: UInt16(clamping: bytes.count),
            flags: entry.flags
        )
        return DiskSnapshot(nodes: .owned([node]), names: .owned(bytes), metadata: metadata)
    }
}
