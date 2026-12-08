import Foundation

/// The tree on screen: one immutable `DiskSnapshot` plus `NodeRef`-based read helpers.
///
/// A `FileTree` never changes. Live updates (FSEvents refreshes, Trash, Put Back) build a new
/// snapshot off the main actor with `SnapshotSplicer` and swap in a new `FileTree`, so readers on
/// any thread (charts, search, Dev & AI Bloat) need no lock.
///
/// Every swap gets a new `arenaID`, so a `NodeRef` is only valid for the tree that produced it.
/// Anything that must outlive a swap (selection, zoom, Review List, findings) is keyed by disk path
/// and re-resolved with `resolveRef(forDiskPath:)`.
public final class FileTree: Sendable {
    public let snapshot: DiskSnapshot

    public init(snapshot: DiskSnapshot) {
        self.snapshot = snapshot
    }

    @inlinable public var arenaID: UUID { snapshot.arenaID }
    @inlinable public var metadata: SnapshotMetadata { snapshot.metadata }
    @inlinable public var nodeCount: Int { snapshot.nodeCount }
    @inlinable public var rootRef: NodeRef { snapshot.rootRef }

    @inlinable
    public func ref(_ index: Int32) -> NodeRef {
        NodeRef(arenaID: snapshot.arenaID, index: index)
    }

    /// The node index for `ref`, or `nil` if the ref belongs to another tree.
    @inlinable
    public func index(of ref: NodeRef) -> Int32? {
        guard ref.arenaID == snapshot.arenaID, ref.index >= 0, Int(ref.index) < snapshot.nodeCount else {
            return nil
        }
        return ref.index
    }

    public func contains(_ ref: NodeRef) -> Bool {
        index(of: ref) != nil
    }

    public func node(at ref: NodeRef) -> FileNode? {
        index(of: ref).map { snapshot.node(at: $0) }
    }

    public func name(of ref: NodeRef) -> String {
        index(of: ref).map { snapshot.name(at: $0) } ?? ""
    }

    public func allocatedSize(of ref: NodeRef) -> UInt64 {
        index(of: ref).map { snapshot.node(at: $0).allocatedSize } ?? 0
    }

    public func logicalSize(of ref: NodeRef) -> UInt64 {
        index(of: ref).map { snapshot.node(at: $0).logicalSize } ?? 0
    }

    /// Direct children, largest first (ties by name), as laid out in the snapshot.
    public func children(of ref: NodeRef) -> [NodeRef] {
        guard let idx = index(of: ref) else { return [] }
        let range = snapshot.childIndices(of: idx)
        guard !range.isEmpty else { return [] }
        let id = snapshot.arenaID
        return range.map { NodeRef(arenaID: id, index: $0) }
    }

    public func hasChildren(_ ref: NodeRef) -> Bool {
        guard let idx = index(of: ref) else { return false }
        return !snapshot.childIndices(of: idx).isEmpty
    }

    public func parentRef(of ref: NodeRef) -> NodeRef? {
        guard let idx = index(of: ref) else { return nil }
        let p = snapshot.node(at: idx).parentIdx
        return p >= 0 ? self.ref(p) : nil
    }

    public func fullDiskPath(for ref: NodeRef) -> String {
        guard let idx = index(of: ref) else { return snapshot.metadata.scanRootPath }
        return snapshot.fullDiskPath(for: idx)
    }

    public func displayPath(for ref: NodeRef) -> String {
        guard let idx = index(of: ref) else { return snapshot.metadata.rootDisplayPath }
        return snapshot.displayPath(for: idx)
    }

    /// Resolves a POSIX path to its node. Accepts both spellings of Data-volume paths
    /// (`/Users/x` and `/System/Volumes/Data/Users/x`) for whole-disk scans.
    public func resolveRef(forDiskPath diskPath: String) -> NodeRef? {
        snapshot.resolveIndex(forDiskPath: diskPath).map { ref($0) }
    }
}

extension DiskSnapshot {
    /// Index of the node at `diskPath`, matching names byte for byte; `nil` if it isn't in the tree.
    public func resolveIndex(forDiskPath rawPath: String) -> Int32? {
        guard nodeCount > 0 else { return nil }
        var path = rawPath
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let root = metadata.scanRootPath

        func relative(_ p: String) -> Substring? {
            if p == root { return "" }
            let prefix = root == "/" ? "/" : root + "/"
            return p.hasPrefix(prefix) ? p.dropFirst(prefix.count) : nil
        }

        let rel: Substring
        if let r = relative(path) {
            rel = r
        } else if let strip = metadata.stripDisplayPrefix, !strip.isEmpty, path.hasPrefix("/"),
                  let r = relative(strip + path) {
            rel = r
        } else if path.hasPrefix("/System/Volumes/Data/"),
                  let r = relative(String(path.dropFirst("/System/Volumes/Data".count))) {
            rel = r
        } else {
            return nil
        }

        var current: Int32 = 0
        for component in rel.split(separator: "/") {
            guard let next = findChild(named: String(component), in: current) else { return nil }
            // Virtual nodes aren't on disk, so a path can never lead into one.
            if node(at: next).isVirtual { return nil }
            current = next
        }
        return current
    }

    /// The node at `diskPath`, or its closest ancestor that is in the tree.
    public func nearestExistingIndex(forDiskPath diskPath: String) -> Int32? {
        var path = diskPath
        while true {
            if let idx = resolveIndex(forDiskPath: path) { return idx }
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path || parent.isEmpty { return nil }
            path = parent
        }
    }

    /// The top-level folder (a child of the scan root) containing `path`, or the root itself;
    /// `nil` outside the scan. Matches only the first component, so it stays cheap for huge batches.
    public func topLevelIndex(forDiskPath path: String) -> Int32? {
        guard nodeCount > 0 else { return nil }
        let root = metadata.scanRootPath
        var candidates = [path]
        if path.hasPrefix("/System/Volumes/Data/") {
            candidates.append(String(path.dropFirst("/System/Volumes/Data".count)))
        } else if let strip = metadata.stripDisplayPrefix, !strip.isEmpty {
            candidates.append(strip + path)
        }
        let prefix = root == "/" ? "/" : root + "/"
        for candidate in candidates {
            if candidate == root { return 0 }
            guard candidate.hasPrefix(prefix) else { continue }
            let first = candidate.dropFirst(prefix.count).split(separator: "/").first.map(String.init) ?? ""
            if let child = findChild(named: first, in: 0), !node(at: child).isVirtual {
                return child
            }
            return 0
        }
        return nil
    }

    /// Path of the top-level entry (a child of the scan root) that contains `path`, whether or not
    /// it's in the tree yet; the root's own path for the root; `nil` outside the scan. Used to
    /// mark changes coarsely without ever marking the root for a change inside a new folder.
    public func topLevelPath(forDiskPath path: String) -> String? {
        guard nodeCount > 0 else { return nil }
        let root = metadata.scanRootPath
        var candidates = [path]
        if path.hasPrefix("/System/Volumes/Data/") {
            candidates.append(String(path.dropFirst("/System/Volumes/Data".count)))
        } else if let strip = metadata.stripDisplayPrefix, !strip.isEmpty {
            candidates.append(strip + path)
        }
        let prefix = root == "/" ? "/" : root + "/"
        for candidate in candidates {
            if candidate == root { return root }
            guard candidate.hasPrefix(prefix),
                  let first = candidate.dropFirst(prefix.count).split(separator: "/").first.map(String.init) else { continue }
            if let child = findChild(named: first, in: 0), !node(at: child).isVirtual {
                return fullDiskPath(for: child)
            }
            return prefix + first
        }
        return nil
    }

    /// Indices of `index` and its ancestors up to the root, innermost first.
    public func ancestorChain(of index: Int32) -> [Int32] {
        var chain: [Int32] = []
        var cursor = index
        while cursor >= 0 {
            chain.append(cursor)
            cursor = node(at: cursor).parentIdx
        }
        return chain
    }
}
