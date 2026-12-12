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

    @Test("Top-level folders take the palette's hues in size order")
    func topLevelSlots() throws {
        let tree = makeTree(), key = FolderColorKey(tree: tree)
        let expected = (0 ..< 3).map { FolderPalette.swatch(topRank: $0, depth: 0) }
        #expect(key.swatch(of: try ref(tree, "big")) == expected[0])
        #expect(key.swatch(of: try ref(tree, "mid")) == expected[1])
        #expect(key.swatch(of: try ref(tree, "small")) == expected[2])
    }

    @Test("Items inside a folder are darker than it and differ from each other")
    func nestedStepDown() throws {
        let tree = makeTree(), key = FolderColorKey(tree: tree)
        let big = key.swatch(of: try ref(tree, "big"))
        let x = key.swatch(of: try ref(tree, "big/x")), y = key.swatch(of: try ref(tree, "big/y"))
        #expect(x.relativeLuminance < big.relativeLuminance)
        #expect(y.relativeLuminance < big.relativeLuminance)
        #expect(x != y)
    }

    @Test("The color of an item does not depend on the key's history")
    func orderIndependent() throws {
        let tree = makeTree()
        let fresh = FolderColorKey(tree: tree)
        let warmed = FolderColorKey(tree: tree)
        for p in ["small/w", "mid/z", "big/y", "big/x", "big"] { _ = warmed.swatch(of: try ref(tree, p)) }
        for p in ["big", "big/x", "big/y", "mid", "mid/z", "small", "small/w"] {
            let r = try ref(tree, p)
            #expect(fresh.swatch(of: r) == warmed.swatch(of: r), "\(p)")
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
}

@Suite("Folder palette")
struct FolderPaletteTests {
    private func hue(of swatch: FolderSwatch) -> Double {
        // Recover the OKLCH hue from sRGB, to check the palette keeps clear of the reserved ranges.
        let c = swatch.linear
        let l = 0.4122214708 * c.red + 0.5363325363 * c.green + 0.0514459929 * c.blue
        let m = 0.2119034982 * c.red + 0.6806995451 * c.green + 0.1073969566 * c.blue
        let s = 0.0883024619 * c.red + 0.2817188376 * c.green + 0.6299787005 * c.blue
        let l_ = cbrt(l), m_ = cbrt(m), s_ = cbrt(s)
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let b = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        let degrees = atan2(b, a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    @Test("No folder hue sits in the red/orange or teal ranges the app keeps for meaning")
    func reservedHuesStayFree() {
        for rank in 0 ..< FolderPalette.hues.count {
            let h = hue(of: FolderPalette.swatch(topRank: rank, depth: 0))
            #expect(!(15 ... 90).contains(h), "rank \(rank) hue \(h)")
            #expect(!(170 ... 210).contains(h), "rank \(rank) hue \(h)")
        }
    }

    @Test("The seven hues are at least 25 degrees apart")
    func huesAreDistinct() {
        let sorted = FolderPalette.hues.sorted()
        for (a, b) in zip(sorted, sorted.dropFirst() + [sorted[0] + 360]) { #expect(b - a >= 25, "\(a) to \(b)") }
    }

    @Test("Same depth, same brightness: no hue shouts")
    func evenLightness() {
        let lums = (0 ..< FolderPalette.hues.count).map { FolderPalette.swatch(topRank: $0, depth: 0).relativeLuminance }
        // Perceived lightness is equal; relative luminance varies a little by hue, but never wildly.
        #expect((lums.max() ?? 0) - (lums.min() ?? 0) < 0.25, "\(lums)")
    }

    @Test("Deeper levels are darker, and folders past the seventh are quiet")
    func depthAndNeutral() {
        let top = FolderPalette.swatch(topRank: 0, depth: 0).relativeLuminance
        let mid = FolderPalette.swatch(topRank: 0, depth: 1).relativeLuminance
        let deep = FolderPalette.swatch(topRank: 0, depth: 2).relativeLuminance
        #expect(top > mid && mid > deep)
        func spread(_ s: FolderSwatch) -> Double { max(s.red, s.green, s.blue) - min(s.red, s.green, s.blue) }
        let quiet = spread(FolderPalette.swatch(topRank: 9, depth: 0))
        let neon = (0 ..< FolderPalette.hues.count).map { spread(FolderPalette.swatch(topRank: $0, depth: 0)) }.min() ?? 1
        #expect(quiet < neon * 0.7, "quiet \(quiet) vs the least saturated neon hue \(neon)")   // clearly quieter
    }

    @Test("Components stay in range, and the text choice flips with brightness")
    func rangeAndContrast() {
        for rank in 0 ..< 10 { for depth in 0 ... 3 {
            let s = FolderPalette.swatch(topRank: rank, depth: depth)
            for v in [s.red, s.green, s.blue] { #expect(v >= 0 && v <= 1) }
        } }
        #expect(FolderSwatch(red: 0.95, green: 0.95, blue: 0.95).prefersDarkText)
        #expect(!FolderSwatch(red: 0.1, green: 0.1, blue: 0.2).prefersDarkText)
    }
}
