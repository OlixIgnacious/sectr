import Foundation

/// Where an item sits in the whole scan, as a number a chart can turn into a color. It depends only on
/// the tree (which top-level folder an item is under, and its rank among its siblings), never on what
/// the chart is zoomed into, so an item keeps its color when you open the folder above it or step back.
///
/// Children are stored biggest first, so "rank" is simply the position in `FileTree.children(of:)`.
public final class FolderColorKey {
    private let tree: FileTree
    private let lock = NSLock()
    private var positions: [NodeRef: (rank: Int, count: Int)] = [:]

    public init(tree: FileTree) {
        self.tree = tree
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cached: (arenaID: UUID, key: FolderColorKey)?

    /// One key per tree, reused by every chart and list that colors from it. Rank lookups touch a folder's
    /// whole child list, which is expensive for a folder with tens of thousands of entries, so they are
    /// worth keeping until the tree is replaced.
    public static func shared(for tree: FileTree) -> FolderColorKey {
        cacheLock.lock(); defer { cacheLock.unlock() }
        let id = tree.arenaID
        if let cached, cached.arenaID == id { return cached.key }
        let key = FolderColorKey(tree: tree)
        cached = (id, key)
        return key
    }

    /// The scan root down to `ref`, inclusive.
    func chain(of ref: NodeRef) -> [NodeRef] {
        var out: [NodeRef] = [ref]
        var cursor = ref
        while let parent = tree.parentRef(of: cursor) {
            out.append(parent)
            cursor = parent
        }
        return out.reversed()
    }

    private func position(of ref: NodeRef) -> (rank: Int, count: Int) {
        lock.lock(); defer { lock.unlock() }
        if let known = positions[ref] { return known }
        guard let parent = tree.parentRef(of: ref) else { return (0, 1) }
        let kids = tree.children(of: parent)
        for (index, kid) in kids.enumerated() { positions[kid] = (index, kids.count) }
        return positions[ref] ?? (0, 1)
    }

    /// 0..<1 around the color wheel. A top-level folder takes an even slice by rank; everything inside it
    /// stays near that hue, nudged by its rank among its siblings (a little less at each level down).
    public func hueFraction(of ref: NodeRef) -> Double {
        let path = chain(of: ref)
        guard path.count > 1 else { return 0 }
        let top = position(of: path[1])
        var hue = (Double(top.rank) + 0.5) / Double(max(1, top.count))
        // The nudge stays inside the folder's own slice of the wheel (with a floor so siblings still differ),
        // so an item never takes on a neighbouring top-level folder's color.
        let amplitude = max(0.04, min(0.2, 0.8 / Double(max(1, top.count))))
        for level in 2 ..< max(2, path.count) {
            let p = position(of: path[level])
            let spread = (Double(p.rank) + 0.5) / Double(max(1, p.count)) - 0.5
            hue += spread * amplitude * pow(0.75, Double(level - 2))
        }
        hue = hue.truncatingRemainder(dividingBy: 1)
        return hue < 0 ? hue + 1 : hue
    }

    /// A palette slot for charts that use a fixed set of colors: the top-level folder's rank, stepped by
    /// the sibling ranks below it, so neighbours differ and the slot is still the same at any zoom.
    public func paletteIndex(of ref: NodeRef) -> Int {
        let path = chain(of: ref)
        guard path.count > 1 else { return 0 }
        var index = position(of: path[1]).rank
        for level in 2 ..< max(2, path.count) { index += position(of: path[level]).rank + 1 }
        return index
    }

    /// How many levels below its top-level folder an item is (0 for the folder itself), capped at 2.
    /// Brightness steps by this, not by how deep the chart happens to be drawn; the cap keeps items deep
    /// inside a folder as readable as the ones just below it.
    public func depthBelowTopLevel(of ref: NodeRef) -> Int {
        min(2, max(0, chain(of: ref).count - 2))
    }
}
