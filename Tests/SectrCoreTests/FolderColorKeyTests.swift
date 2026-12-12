import Foundation
import Testing
@testable import SectrCore

private func entry(_ names: inout [UInt8], _ name: String, size: UInt64, dir: Bool = false) -> PendingEntry {
    let bytes = Array(name.utf8)
    defer { names.append(contentsOf: bytes) }
    return PendingEntry(nameStartInBatch: names.count, nameLength: UInt16(bytes.count), allocatedSize: size,
                        logicalSize: size, modTime: 0, flags: dir ? [.isDirectory] : [])
}

/// Root
/// ├── big/      x (9_000), y (3_000)
/// ├── mid/      z (5_000)
/// └── small/    w (1_000)
private func makeTree() -> FileTree {
    let builder = FileTreeArenaBuilder(rootName: "tree", initialNodeCapacity: 16)
    var top: [UInt8] = []
    let topEntries = [entry(&top, "big", size: 0, dir: true), entry(&top, "mid", size: 0, dir: true), entry(&top, "small", size: 0, dir: true)]
    let (_, dirs) = builder.appendDirectoryBatch(parentIdx: 0, entries: topEntries, batchNameBytes: top)
    // Directories come back in size order once finalized, so look each up by name afterwards.
    var bigNames: [UInt8] = [], midNames: [UInt8] = [], smallNames: [UInt8] = []
    builder.appendDirectoryBatch(parentIdx: dirs[0], entries: [entry(&bigNames, "x", size: 9_000), entry(&bigNames, "y", size: 3_000)], batchNameBytes: bigNames)
    builder.appendDirectoryBatch(parentIdx: dirs[1], entries: [entry(&midNames, "z", size: 5_000)], batchNameBytes: midNames)
    builder.appendDirectoryBatch(parentIdx: dirs[2], entries: [entry(&smallNames, "w", size: 1_000)], batchNameBytes: smallNames)
    return FileTree(snapshot: builder.finalize(
        metadataBase: SnapshotMetadata(rootDisplayPath: "/tmp/tree", scanRootPath: "/tmp/tree", fdaGranted: true, isFullDataVolume: false)
    ).snapshot)
}

@Suite("Folder color key")
struct FolderColorKeyTests {
    private func ref(_ tree: FileTree, _ path: String) throws -> NodeRef {
        try #require(tree.resolveRef(forDiskPath: "/tmp/tree/" + path))
    }

    @Test("Top-level folders take even slices of the wheel by size rank")
    func topLevelSlices() throws {
        let tree = makeTree(), key = FolderColorKey(tree: tree)
        #expect(abs(key.hueFraction(of: try ref(tree, "big")) - 1.0 / 6.0) < 1e-9)
        #expect(abs(key.hueFraction(of: try ref(tree, "mid")) - 3.0 / 6.0) < 1e-9)
        #expect(abs(key.hueFraction(of: try ref(tree, "small")) - 5.0 / 6.0) < 1e-9)
    }

    @Test("Items inside a folder stay near its hue, and differ from each other")
    func nestedStayNear() throws {
        let tree = makeTree(), key = FolderColorKey(tree: tree)
        let big = key.hueFraction(of: try ref(tree, "big"))
        let x = key.hueFraction(of: try ref(tree, "big/x")), y = key.hueFraction(of: try ref(tree, "big/y"))
        #expect(abs(x - big) <= 0.1 + 1e-9)
        #expect(abs(y - big) <= 0.1 + 1e-9)
        #expect(x != y)
    }

    @Test("The color of an item does not depend on the key's history")
    func orderIndependent() throws {
        let tree = makeTree()
        let fresh = FolderColorKey(tree: tree)
        let warmed = FolderColorKey(tree: tree)
        for p in ["small/w", "mid/z", "big/y", "big/x", "big"] { _ = warmed.hueFraction(of: try ref(tree, p)) }
        for p in ["big", "big/x", "big/y", "mid", "mid/z", "small", "small/w"] {
            let r = try ref(tree, p)
            #expect(fresh.hueFraction(of: r) == warmed.hueFraction(of: r), "\(p)")
            #expect(fresh.paletteIndex(of: r) == warmed.paletteIndex(of: r), "\(p)")
        }
    }

    @Test("One shared key per tree, a new one when the tree is replaced")
    func sharedPerTree() {
        let a = makeTree(), b = makeTree()
        #expect(FolderColorKey.shared(for: a) === FolderColorKey.shared(for: a))
        #expect(FolderColorKey.shared(for: a) !== FolderColorKey.shared(for: b))
    }

    @Test("Depth counts levels below the top-level folder")
    func depth() throws {
        let tree = makeTree(), key = FolderColorKey(tree: tree)
        #expect(key.depthBelowTopLevel(of: tree.rootRef) == 0)
        #expect(key.depthBelowTopLevel(of: try ref(tree, "big")) == 0)
        #expect(key.depthBelowTopLevel(of: try ref(tree, "big/x")) == 1)
    }

    @Test("Palette slots: a folder's children step away from it and from each other")
    func paletteSlots() throws {
        let tree = makeTree(), key = FolderColorKey(tree: tree)
        let big = key.paletteIndex(of: try ref(tree, "big"))
        let x = key.paletteIndex(of: try ref(tree, "big/x")), y = key.paletteIndex(of: try ref(tree, "big/y"))
        #expect(x == big + 1 && y == big + 2)
    }

    @Test("The hue is always in 0..<1")
    func range() throws {
        let tree = makeTree(), key = FolderColorKey(tree: tree)
        for p in ["big", "big/x", "big/y", "mid", "mid/z", "small", "small/w"] {
            let h = key.hueFraction(of: try ref(tree, p))
            #expect(h >= 0 && h < 1, "\(p)")
        }
    }
}
