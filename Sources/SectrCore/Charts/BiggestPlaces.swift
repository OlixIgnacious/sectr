import Foundation

/// The few biggest places on a disk, for a glance: folders and files that don't overlap, each big enough to
/// matter, with wrappers opened up (a lone "Users" holding one home folder would only repeat itself).
public enum BiggestPlaces {
    /// Up to `count` non-overlapping items, biggest first. It starts from the top-level items and keeps opening
    /// the biggest folder until there are enough pieces, so the result is a flat cut across the disk, not a
    /// parent and its own children.
    public static func pick(tree: FileTree, count: Int = 5) -> [NodeRef] {
        guard count > 0 else { return [] }
        var pieces = tree.children(of: tree.rootRef)
        let total = Double(max(1, tree.allocatedSize(of: tree.rootRef)))
        // Open the biggest folder while it is a wrapper (nearly all of it is one child), or holds a big share of
        // the disk, or there are too few pieces to choose from. A folder that is a fine item on its own stays shut.
        var guardRail = 200
        while guardRail > 0 {
            guardRail -= 1
            guard let biggest = pieces
                .filter({ canOpen($0, tree: tree) })
                .max(by: { tree.allocatedSize(of: $0) < tree.allocatedSize(of: $1) }) else { break }
            let size = Double(max(1, tree.allocatedSize(of: biggest)))
            let kids = tree.children(of: biggest).filter { tree.allocatedSize(of: $0) > 0 }
            guard let largestKid = kids.map({ Double(tree.allocatedSize(of: $0)) }).max() else { break }
            // A wrapper is nearly all one *folder*; a folder that is nearly all one file is shown as itself.
            let biggestKidIsFolder = kids.max(by: { tree.allocatedSize(of: $0) < tree.allocatedSize(of: $1) })
                .flatMap { tree.node(at: $0)?.isDirectory } ?? false
            let isWrapper = biggestKidIsFolder && largestKid / size >= 0.85
            guard pieces.count < count || size / total >= 0.30 || isWrapper else { break }
            pieces.removeAll { $0 == biggest }
            pieces.append(contentsOf: kids)
        }
        return Array(pieces
            .sorted { tree.allocatedSize(of: $0) > tree.allocatedSize(of: $1) }
            .prefix(count))
    }

    private static func canOpen(_ ref: NodeRef, tree: FileTree) -> Bool {
        guard let node = tree.node(at: ref), node.isDirectory, !node.isVirtual, !node.isDataless, !node.isDatalessDir,
              !node.isInaccessible else { return false }
        return !tree.children(of: ref).isEmpty
    }
}
