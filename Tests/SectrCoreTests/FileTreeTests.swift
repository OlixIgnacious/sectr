import Foundation
import Testing
@testable import SectrCore

/// Checks the layout invariants every snapshot must keep after any number of splices.
func expectWellFormed(_ snap: DiskSnapshot, sourceLocation: SourceLocation = #_sourceLocation) {
    let count = snap.nodeCount
    #expect(count > 0, sourceLocation: sourceLocation)
    #expect(snap.node(at: 0).parentIdx == -1, sourceLocation: sourceLocation)
    var seenAsChild = [Bool](repeating: false, count: count)
    for i in 0 ..< Int32(count) {
        let node = snap.node(at: i)
        let range = snap.childIndices(of: i)
        var sum: UInt64 = 0
        var descendants: UInt32 = 0
        var previous: FileNode?
        for c in range {
            let child = snap.node(at: c)
            #expect(child.parentIdx == i, "child \(c) of \(i) points to \(child.parentIdx)", sourceLocation: sourceLocation)
            #expect(c > i, "child \(c) must come after parent \(i)", sourceLocation: sourceLocation)
            seenAsChild[Int(c)] = true
            sum &+= child.allocatedSize
            descendants &+= 1 &+ child.descendantCount
            if let previous {
                #expect(previous.allocatedSize >= child.allocatedSize, "children of \(i) not sorted", sourceLocation: sourceLocation)
            }
            previous = child
        }
        #expect(node.allocatedSize >= sum, "\(snap.name(at: i)) smaller than its children", sourceLocation: sourceLocation)
        #expect(node.descendantCount == descendants, "descendantCount of \(snap.name(at: i))", sourceLocation: sourceLocation)
    }
    #expect(seenAsChild.dropFirst().allSatisfy { $0 }, "every node except the root has a parent slot", sourceLocation: sourceLocation)
}

/// Relative path -> logical size for every file, for comparing a refreshed tree with a fresh scan.
func fileMap(_ snap: DiskSnapshot) -> [String: UInt64] {
    var out: [String: UInt64] = [:]
    let root = snap.metadata.scanRootPath
    for i in 1 ..< Int32(snap.nodeCount) {
        let node = snap.node(at: i)
        guard !node.isDirectory, !node.isVirtual else { continue }
        out[String(snap.fullDiskPath(for: i).dropFirst(root.count))] = node.logicalSize
    }
    return out
}

private func entry(_ names: inout [UInt8], _ name: String, size: UInt64, dir: Bool = false) -> PendingEntry {
    let bytes = Array(name.utf8)
    defer { names.append(contentsOf: bytes) }
    return PendingEntry(nameStartInBatch: names.count, nameLength: UInt16(bytes.count), allocatedSize: size,
                        logicalSize: size, modTime: 0, flags: dir ? [.isDirectory] : [])
}

/// Root
/// ├── work/        large (10_000), other (4_000)
/// ├── .Trash/      (empty)
/// └── notes.txt    (1_000)
private func sampleSnapshot() -> DiskSnapshot {
    let builder = FileTreeArenaBuilder(rootName: "Root", initialNodeCapacity: 16)
    var top: [UInt8] = []
    let topEntries = [entry(&top, "work", size: 0, dir: true), entry(&top, ".Trash", size: 0, dir: true), entry(&top, "notes.txt", size: 1_000)]
    let (_, dirs) = builder.appendDirectoryBatch(parentIdx: 0, entries: topEntries, batchNameBytes: top)
    var work: [UInt8] = []
    let workEntries = [entry(&work, "large", size: 10_000), entry(&work, "other", size: 4_000)]
    builder.appendDirectoryBatch(parentIdx: dirs[0], entries: workEntries, batchNameBytes: work)
    return builder.finalize(
        metadataBase: SnapshotMetadata(rootDisplayPath: "/tmp/tree", scanRootPath: "/tmp/tree", fdaGranted: true, isFullDataVolume: false)
    ).snapshot
}

private func subtree(_ rootName: String, files: [(String, UInt64)]) -> DiskSnapshot {
    let builder = FileTreeArenaBuilder(rootName: rootName, initialNodeCapacity: 8)
    var names: [UInt8] = []
    let entries = files.map { entry(&names, $0.0, size: $0.1) }
    builder.appendDirectoryBatch(parentIdx: 0, entries: entries, batchNameBytes: names)
    return builder.finalize(
        metadataBase: SnapshotMetadata(rootDisplayPath: "/x", scanRootPath: "/x", fdaGranted: true, isFullDataVolume: false)
    ).snapshot
}

@Suite("FileTree, SnapshotSplicer & TreeRefresher")
struct FileTreeTests {
    @Test("Removing a subtree updates ancestors and re-sorts siblings")
    func removeUpdatesAncestors() throws {
        let base = sampleSnapshot()
        expectWellFormed(base)
        let tree = FileTree(snapshot: base)
        #expect(tree.allocatedSize(of: tree.rootRef) == 15_000)
        let large = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/work/large"))

        let spliced = SnapshotSplicer.apply([.remove(index: large.index)], to: base)
        expectWellFormed(spliced)
        let after = FileTree(snapshot: spliced)
        #expect(after.arenaID != tree.arenaID)
        #expect(after.allocatedSize(of: after.rootRef) == 5_000)
        #expect(after.resolveRef(forDiskPath: "/tmp/tree/work/large") == nil)
        let work = try #require(after.resolveRef(forDiskPath: "/tmp/tree/work"))
        #expect(after.allocatedSize(of: work) == 4_000)
        #expect(after.node(at: work)?.descendantCount == 1)
        #expect(after.children(of: after.rootRef).map { after.name(of: $0) } == ["work", "notes.txt", ".Trash"])
        // Refs from the old tree don't resolve in the new one.
        #expect(after.node(at: large) == nil)
    }

    @Test("Replace and insert splice in new subtrees; edits inside replaced subtrees are ignored")
    func replaceAndInsert() throws {
        let base = sampleSnapshot()
        let tree = FileTree(snapshot: base)
        let work = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/work"))
        let other = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/work/other"))
        let trash = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/.Trash"))

        let newWork = subtree("work", files: [("a.bin", 2_000), ("b.bin", 3_000)])
        let trashed = subtree("large", files: [("payload", 10_000)])
        let spliced = SnapshotSplicer.apply([
            .replace(index: work.index, with: newWork),
            .remove(index: other.index), // inside the replaced subtree: ignored
            .insert(parent: trash.index, trashed)
        ], to: base)
        expectWellFormed(spliced)

        let after = FileTree(snapshot: spliced)
        #expect(after.allocatedSize(of: after.rootRef) == 16_000)
        #expect(after.children(of: after.rootRef).map { after.name(of: $0) } == [".Trash", "work", "notes.txt"])
        let newWorkRef = try #require(after.resolveRef(forDiskPath: "/tmp/tree/work"))
        #expect(after.children(of: newWorkRef).map { after.name(of: $0) } == ["b.bin", "a.bin"])
        let payload = try #require(after.resolveRef(forDiskPath: "/tmp/tree/.Trash/large/payload"))
        #expect(after.allocatedSize(of: payload) == 10_000)
        #expect(after.node(at: after.rootRef)?.descendantCount == 7)
    }

    @Test("Splicing edits from several subtrees in one pass keeps everything else intact")
    func manyEditsKeepUntouchedSubtrees() throws {
        let base = sampleSnapshot()
        let tree = FileTree(snapshot: base)
        let notes = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/notes.txt"))
        let large = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/work/large"))
        let leafEntry = PendingEntry(nameStartInBatch: 0, nameLength: 9, allocatedSize: 7_000, logicalSize: 7_000, modTime: 5, flags: [])
        let spliced = SnapshotSplicer.apply([
            .replace(index: notes.index, with: .leaf(name: "notes.txt", entry: leafEntry, metadata: base.metadata)),
            .remove(index: large.index)
        ], to: base)
        expectWellFormed(spliced)
        let after = FileTree(snapshot: spliced)
        #expect(after.allocatedSize(of: after.rootRef) == 11_000)
        let newNotes = try #require(after.resolveRef(forDiskPath: "/tmp/tree/notes.txt"))
        #expect(after.node(at: newNotes)?.modTime == 5)
        #expect(after.resolveRef(forDiskPath: "/tmp/tree/work/other") != nil)
    }

    @Test("Paths resolve with either spelling of the Data volume")
    func resolvesDataVolumePaths() throws {
        let builder = FileTreeArenaBuilder(rootName: "Macintosh HD", initialNodeCapacity: 8)
        var names: [UInt8] = []
        let (_, dirs) = builder.appendDirectoryBatch(parentIdx: 0, entries: [entry(&names, "Users", size: 0, dir: true)], batchNameBytes: names)
        var user: [UInt8] = []
        builder.appendDirectoryBatch(parentIdx: dirs[0], entries: [entry(&user, "me", size: 100)], batchNameBytes: user)
        let snap = builder.finalize(metadataBase: SnapshotMetadata(
            rootDisplayPath: "/", scanRootPath: "/System/Volumes/Data", stripDisplayPrefix: "/System/Volumes/Data",
            fdaGranted: true, isFullDataVolume: true
        )).snapshot
        let tree = FileTree(snapshot: snap)
        let a = try #require(tree.resolveRef(forDiskPath: "/Users/me"))
        let b = try #require(tree.resolveRef(forDiskPath: "/System/Volumes/Data/Users/me"))
        #expect(a == b)
        #expect(tree.displayPath(for: a) == "/Users/me")
        #expect(tree.resolveRef(forDiskPath: "/Users/nobody") == nil)
    }

    @Test("One-level refresh keeps existing subfolders, scans new ones and matches a fresh scan")
    func oneLevelRefreshMatchesFreshScan() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-1lvl-\(UUID().uuidString)").resolvingSymlinksInPath()
        let keepNested = root.appendingPathComponent("keepDir/nested")
        try fm.createDirectory(at: keepNested, withIntermediateDirectories: true)
        try Data(repeating: 0x11, count: 8192).write(to: keepNested.appendingPathComponent("payload.bin"))
        try Data(repeating: 0x22, count: 4096).write(to: root.appendingPathComponent("old.bin"))
        try Data(repeating: 0x44, count: 100).write(to: root.appendingPathComponent("grows.txt"))
        defer { try? fm.removeItem(at: root) }

        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))
        expectWellFormed(base)

        // Delete old.bin, grow grows.txt, add newDir/sub.bin; keepDir is untouched.
        try fm.removeItem(at: root.appendingPathComponent("old.bin"))
        try Data(repeating: 0x44, count: 50_000).write(to: root.appendingPathComponent("grows.txt"))
        let newDir = root.appendingPathComponent("newDir")
        try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
        try Data(repeating: 0x33, count: 16_384).write(to: newDir.appendingPathComponent("sub.bin"))

        let edits = await TreeRefresher.oneLevelEdits(in: base, directory: 0, scanner: scanner).edits
        let refreshed = SnapshotSplicer.apply(edits, to: base)
        expectWellFormed(refreshed)

        let tree = FileTree(snapshot: refreshed)
        #expect(Set(tree.children(of: tree.rootRef).map { tree.name(of: $0) }) == ["keepDir", "newDir", "grows.txt"])
        #expect(tree.resolveRef(forDiskPath: root.path + "/keepDir/nested/payload.bin") != nil)

        let fresh = try await scanner.scan(target: .folder(root))
        #expect(fileMap(refreshed) == fileMap(fresh))
    }

    @Test("Subtree refresh rescans a folder, and removes it once it's gone")
    func subtreeRefreshMatchesFreshScan() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-sub-\(UUID().uuidString)").resolvingSymlinksInPath()
        let deep = root.appendingPathComponent("proj/build/cache")
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data(repeating: 0x01, count: 4096).write(to: deep.appendingPathComponent("a.o"))
        try fm.createDirectory(at: root.appendingPathComponent("gone"), withIntermediateDirectories: true)
        try Data(repeating: 0x02, count: 2048).write(to: root.appendingPathComponent("gone/x"))
        defer { try? fm.removeItem(at: root) }

        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))

        try Data(repeating: 0x03, count: 65_536).write(to: deep.appendingPathComponent("b.o"))
        try fm.removeItem(at: root.appendingPathComponent("gone"))

        let proj = try #require(base.resolveIndex(forDiskPath: root.path + "/proj"))
        let gone = try #require(base.resolveIndex(forDiskPath: root.path + "/gone"))
        var edits: [SnapshotSplicer.Edit] = []
        for idx in [proj, gone] {
            edits += await TreeRefresher.subtreeEdit(in: base, at: idx, scanner: scanner).edits
        }
        let refreshed = SnapshotSplicer.apply(edits, to: base)
        expectWellFormed(refreshed)
        let fresh = try await scanner.scan(target: .folder(root))
        #expect(fileMap(refreshed) == fileMap(fresh))
        #expect(refreshed.resolveIndex(forDiskPath: root.path + "/gone") == nil)
    }

    @Test("Top-level and nearest-existing lookups accept both path spellings")
    func topLevelAndNearestLookups() throws {
        let base = sampleSnapshot()
        let work = try #require(base.resolveIndex(forDiskPath: "/tmp/tree/work"))
        #expect(base.topLevelIndex(forDiskPath: "/tmp/tree/work/large/deeper/x") == work)
        #expect(base.topLevelIndex(forDiskPath: "/tmp/tree") == 0)
        #expect(base.topLevelIndex(forDiskPath: "/tmp/tree/unknown/a") == 0)
        #expect(base.topLevelIndex(forDiskPath: "/elsewhere") == nil)
        #expect(base.nearestExistingIndex(forDiskPath: "/tmp/tree/work/new/folder") == work)
    }

    @Test("FSEvents batches refresh small folders, pick up new ones and flag large ones")
    func fsEventEditsRefreshOrFlag() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-fse-\(UUID().uuidString)").resolvingSymlinksInPath()
        let small = root.appendingPathComponent("small")
        let big = root.appendingPathComponent("big")
        try fm.createDirectory(at: small, withIntermediateDirectories: true)
        try fm.createDirectory(at: big, withIntermediateDirectories: true)
        for i in 0 ..< 12 {
            try Data(repeating: 1, count: 512).write(to: big.appendingPathComponent("f\(i)"))
        }
        defer { try? fm.removeItem(at: root) }

        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))

        try Data(repeating: 2, count: 8192).write(to: small.appendingPathComponent("added.bin"))
        let created = small.appendingPathComponent("brand/new")
        try fm.createDirectory(at: created, withIntermediateDirectories: true)
        try Data(repeating: 3, count: 4096).write(to: created.appendingPathComponent("deep.bin"))
        try Data(repeating: 4, count: 4096).write(to: big.appendingPathComponent("more"))

        let result = await TreeRefresher.fsEventEdits(
            in: base,
            changed: [small.path, created.path],
            recursive: [big.path],
            descendantLimit: 10,
            scanner: scanner
        )
        #expect(result.tooLarge == [big.path])
        let refreshed = SnapshotSplicer.apply(result.edits, to: base)
        expectWellFormed(refreshed)
        #expect(refreshed.resolveIndex(forDiskPath: small.path + "/added.bin") != nil)
        #expect(refreshed.resolveIndex(forDiskPath: created.path + "/deep.bin") != nil)
        // `big` was only flagged, so its new file isn't in the tree yet.
        #expect(refreshed.resolveIndex(forDiskPath: big.path + "/more") == nil)
    }

    // MARK: - Review fixes (docs/PHASE2-REVIEW.md #1-#4)

    @Test("Inserts never duplicate a name under the same parent")
    func insertsAreDeduplicatedByName() throws {
        let base = sampleSnapshot()
        let tree = FileTree(snapshot: base)
        let work = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/work"))
        let other = try #require(tree.resolveRef(forDiskPath: "/tmp/tree/work/other"))
        let spliced = SnapshotSplicer.apply([
            .insert(parent: work.index, subtree("large", files: [("x", 1)])),   // clashes with an existing child
            .insert(parent: work.index, subtree("fresh", files: [("a", 500)])),
            .insert(parent: work.index, subtree("fresh", files: [("a", 500)])), // the same insert twice
            .remove(index: other.index),
            .insert(parent: work.index, subtree("other", files: [("b", 700)])) // replaces a removed child's name
        ], to: base)
        expectWellFormed(spliced)
        let after = FileTree(snapshot: spliced)
        let newWork = try #require(after.resolveRef(forDiskPath: "/tmp/tree/work"))
        #expect(after.children(of: newWork).map { after.name(of: $0) } == ["large", "other", "fresh"])
        #expect(after.allocatedSize(of: newWork) == 11_200)
    }

    @Test("Refreshes never enter mount points, unreadable or iCloud-only folders")
    func refreshSkipsFoldersTheScanSkipped() async throws {
        // The folders exist on disk (so nothing is removed as missing); the flags come from the scan.
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-skip-\(UUID().uuidString)").resolvingSymlinksInPath()
        for name in ["Volume/a/b", "Documents/x", "Cloud/y"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        let r = root.path
        let builder = FileTreeArenaBuilder(rootName: "Root", initialNodeCapacity: 16)
        var names: [UInt8] = []
        var flagged: [PendingEntry] = []
        for (name, flags) in [("Volume", NodeFlags([.isDirectory, .isMountPoint])),
                              ("Documents", NodeFlags([.isDirectory])),
                              ("Cloud", NodeFlags([.isDirectory, .isDatalessDir]))] {
            let bytes = Array(name.utf8)
            flagged.append(PendingEntry(nameStartInBatch: names.count, nameLength: UInt16(bytes.count),
                                        allocatedSize: 0, logicalSize: 0, modTime: 0, flags: flags))
            names += bytes
        }
        let (_, dirs) = builder.appendDirectoryBatch(parentIdx: 0, entries: flagged, batchNameBytes: names)
        builder.recordInaccessible(nodeIdx: dirs[1], path: r + "/Documents")
        let base = builder.finalize(metadataBase: SnapshotMetadata(
            rootDisplayPath: r, scanRootPath: r, fdaGranted: false, isFullDataVolume: false
        )).snapshot

        for name in ["Volume", "Documents", "Cloud"] {
            let idx = try #require(base.resolveIndex(forDiskPath: r + "/" + name))
            #expect(!TreeRefresher.canRefreshInside(base.node(at: idx)), "\(name)")
            #expect(await TreeRefresher.oneLevelEdits(in: base, directory: idx).edits.isEmpty)
            #expect(await TreeRefresher.subtreeEdit(in: base, at: idx).edits.isEmpty)
        }
        let result = await TreeRefresher.fsEventEdits(
            in: base,
            changed: [r + "/Volume/a/b", r + "/Documents/x", r + "/Cloud/y"],
            recursive: [r + "/Volume/a"],
            descendantLimit: 50_000
        )
        #expect(result.edits.isEmpty)
        #expect(result.tooLarge.isEmpty)
    }

    @Test("New folders over the entry budget are reported, not scanned")
    func newFolderOverBudgetIsFlagged() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-budget-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))

        let big = root.appendingPathComponent("unzipped")
        try fm.createDirectory(at: big, withIntermediateDirectories: true)
        for i in 0 ..< 40 {
            try Data(repeating: 9, count: 64).write(to: big.appendingPathComponent("f\(i)"))
        }
        try Data(repeating: 1, count: 64).write(to: root.appendingPathComponent("small.txt"))

        let result = await TreeRefresher.oneLevelEdits(in: base, directory: 0, scanner: scanner, entryBudget: 5)
        #expect(result.tooLarge == [big.path])
        let refreshed = SnapshotSplicer.apply(result.edits, to: base)
        #expect(refreshed.resolveIndex(forDiskPath: root.path + "/small.txt") != nil)
        #expect(refreshed.resolveIndex(forDiskPath: big.path) == nil)
    }

    @Test("Hard links and clones keep the sizes a full scan would give")
    func refreshedFilesAreAttributed() {
        var link = PendingEntry(nameStartInBatch: 0, nameLength: 1, allocatedSize: 8_192, logicalSize: 8_000,
                                modTime: 1, flags: [], fileID: 42, linkCount: 2)
        // A new hard link shares data counted elsewhere.
        #expect(TreeRefresher.attributed(link, old: nil).allocatedSize == 0)
        #expect(TreeRefresher.attributed(link, old: nil).flags.contains(.isHardLinkDup))
        // The canonical link keeps its size; a duplicate stays a duplicate.
        let canonical = FileNode(allocatedSize: 8_192, flags: [])
        let duplicate = FileNode(allocatedSize: 0, flags: [.isHardLinkDup])
        #expect(TreeRefresher.attributed(link, old: canonical).allocatedSize == 8_192)
        #expect(TreeRefresher.attributed(link, old: duplicate).allocatedSize == 0)
        link.linkCount = 1
        #expect(TreeRefresher.attributed(link, old: duplicate).allocatedSize == 8_192)

        // A new APFS clone (Finder Duplicate) only adds its private blocks.
        let clone = PendingEntry(nameStartInBatch: 0, nameLength: 1, allocatedSize: 20_000_000, logicalSize: 20_000_000,
                                 modTime: 1, flags: [], cloneID: 7, privateSize: 4_096)
        #expect(TreeRefresher.attributed(clone, old: nil).allocatedSize == 4_096)
        // The original that carried the shared blocks keeps them.
        #expect(TreeRefresher.attributed(clone, old: FileNode(allocatedSize: 20_000_000)).allocatedSize == 20_000_000)
    }

    @Test("Trash and Put Back move subtrees inside the tree without rescanning")
    func moveEditsMoveSubtrees() async throws {
        let base = sampleSnapshot()
        // Move to Trash: work/large -> .Trash/large 2
        let trashed = await TreeRefresher.moveEdits(in: base, moves: [(from: "/tmp/tree/work/large", to: "/tmp/tree/.Trash/large 2")])
        let afterTrash = SnapshotSplicer.apply(trashed.edits, to: base)
        expectWellFormed(afterTrash)
        let t = FileTree(snapshot: afterTrash)
        #expect(t.resolveRef(forDiskPath: "/tmp/tree/work/large") == nil)
        let inTrash = try #require(t.resolveRef(forDiskPath: "/tmp/tree/.Trash/large 2"))
        #expect(t.allocatedSize(of: inTrash) == 10_000)
        #expect(t.allocatedSize(of: t.rootRef) == 15_000)

        // Put Back: .Trash/large 2 -> work/large
        let back = await TreeRefresher.moveEdits(in: afterTrash, moves: [(from: "/tmp/tree/.Trash/large 2", to: "/tmp/tree/work/large")])
        let restored = SnapshotSplicer.apply(back.edits, to: afterTrash)
        expectWellFormed(restored)
        #expect(fileMap(restored) == fileMap(base))

        // Trash outside the scan: the item is just dropped.
        let outside = await TreeRefresher.moveEdits(in: base, moves: [(from: "/tmp/tree/notes.txt", to: "/Users/me/.Trash/notes.txt")])
        #expect(SnapshotSplicer.apply(outside.edits, to: base).resolveIndex(forDiskPath: "/tmp/tree/notes.txt") == nil)
    }

    @Test("Put Back into recreated folders refreshes their shared ancestor once")
    func putBackIntoRecreatedFoldersInsertsOnce() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-putback-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))

        // Put Back recreated A/B1 and A/B2; the Trash isn't part of this scan.
        for name in ["B1", "B2"] {
            let dir = root.appendingPathComponent("A/\(name)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 5, count: 4_096).write(to: dir.appendingPathComponent("item"))
        }
        let result = await TreeRefresher.moveEdits(in: base, moves: [
            (from: "/elsewhere/.Trash/item", to: root.path + "/A/B1/item"),
            (from: "/elsewhere/.Trash/item 2", to: root.path + "/A/B2/item")
        ], scanner: scanner)
        let refreshed = SnapshotSplicer.apply(result.edits, to: base)
        expectWellFormed(refreshed)
        #expect(fileMap(refreshed) == fileMap(try await scanner.scan(target: .folder(root))))
        let a = try #require(refreshed.resolveIndex(forDiskPath: root.path + "/A"))
        #expect(refreshed.childIndices(of: 0).count == 1)
        #expect(refreshed.childIndices(of: a).count == 2)
    }

    // MARK: - Review fixes (docs/PHASE2-REVIEW.md #5-#10) and test gaps

    @Test("Splicing keeps only live names, so the name buffer never grows from dead entries")
    func nameBufferHoldsOnlyLiveNames() throws {
        var snap = sampleSnapshot()
        for _ in 0 ..< 5 {
            let work = try #require(snap.resolveIndex(forDiskPath: "/tmp/tree/work"))
            snap = SnapshotSplicer.apply([.replace(index: work, with: subtree("work", files: [("a-long-file-name.bin", 10)]))], to: snap)
            expectWellFormed(snap)
            let live = (0 ..< Int32(snap.nodeCount)).reduce(0) { $0 + Int(snap.node(at: $1).nameLength) }
            #expect(snap.names.count == live)
        }
        #expect(FileTree(snapshot: snap).resolveRef(forDiskPath: "/tmp/tree/work/a-long-file-name.bin") != nil)
    }

    @Test("Coarse marks go on the top-level folder, never on the root for a new folder")
    func topLevelPathsForMarks() {
        let base = sampleSnapshot()
        #expect(base.topLevelPath(forDiskPath: "/tmp/tree/work/large") == "/tmp/tree/work")
        #expect(base.topLevelPath(forDiskPath: "/tmp/tree/brand-new/deep/file") == "/tmp/tree/brand-new")
        #expect(base.topLevelPath(forDiskPath: "/tmp/tree") == "/tmp/tree")
        #expect(base.topLevelPath(forDiskPath: "/elsewhere/x") == nil)
    }

    @Test("Splicer: insert into an empty folder, and replace at the root")
    func insertIntoEmptyFolderAndReplaceRoot() throws {
        let base = sampleSnapshot()
        let trash = try #require(base.resolveIndex(forDiskPath: "/tmp/tree/.Trash"))
        #expect(base.childIndices(of: trash).isEmpty)
        let inserted = SnapshotSplicer.apply([.insert(parent: trash, subtree("box", files: [("z", 300)]))], to: base)
        expectWellFormed(inserted)
        #expect(inserted.resolveIndex(forDiskPath: "/tmp/tree/.Trash/box/z") != nil)
        #expect(inserted.node(at: 0).allocatedSize == 15_300)

        let replacement = subtree("tree", files: [("only", 42)])
        let replaced = SnapshotSplicer.apply([.replace(index: 0, with: replacement), .remove(index: trash)], to: base)
        expectWellFormed(replaced)
        #expect(replaced.metadata.scanRootPath == "/tmp/tree")
        #expect(replaced.node(at: 0).allocatedSize == 42)
    }

    @Test("One-level refresh handles a file turning into a folder and back")
    func oneLevelRefreshTypeChanges() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-type-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: root.appendingPathComponent("was-folder"), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4_096).write(to: root.appendingPathComponent("was-folder/inner"))
        try Data(repeating: 2, count: 4_096).write(to: root.appendingPathComponent("was-file"))
        defer { try? fm.removeItem(at: root) }
        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))

        try fm.removeItem(at: root.appendingPathComponent("was-folder"))
        try Data(repeating: 3, count: 2_048).write(to: root.appendingPathComponent("was-folder"))
        try fm.removeItem(at: root.appendingPathComponent("was-file"))
        try fm.createDirectory(at: root.appendingPathComponent("was-file"), withIntermediateDirectories: true)
        try Data(repeating: 4, count: 8_192).write(to: root.appendingPathComponent("was-file/now-inside"))

        let result = await TreeRefresher.oneLevelEdits(in: base, directory: 0, scanner: scanner)
        let refreshed = SnapshotSplicer.apply(result.edits, to: base)
        expectWellFormed(refreshed)
        #expect(fileMap(refreshed) == fileMap(try await scanner.scan(target: .folder(root))))
        let folder = try #require(refreshed.resolveIndex(forDiskPath: root.path + "/was-file"))
        #expect(refreshed.node(at: folder).isDirectory)
        let file = try #require(refreshed.resolveIndex(forDiskPath: root.path + "/was-folder"))
        #expect(!refreshed.node(at: file).isDirectory)
    }

    // MARK: - Second review (fix commits)

    @Test("Put Back with the Trash in the scan refreshes a recreated destination folder")
    func putBackIntoRecreatedFolderWithTrashInTree() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-pb2-\(UUID().uuidString)").resolvingSymlinksInPath()
        let trashed = root.appendingPathComponent(".Trash/item")
        try fm.createDirectory(at: trashed, withIntermediateDirectories: true)
        try Data(repeating: 6, count: 4_096).write(to: trashed.appendingPathComponent("payload"))
        defer { try? fm.removeItem(at: root) }
        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))

        // Put Back recreates A/B and moves the item there.
        let destination = root.appendingPathComponent("A/B/item")
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: trashed, to: destination)

        let result = await TreeRefresher.moveEdits(in: base, moves: [(from: trashed.path, to: destination.path)], scanner: scanner)
        let refreshed = SnapshotSplicer.apply(result.edits, to: base)
        expectWellFormed(refreshed)
        #expect(refreshed.resolveIndex(forDiskPath: destination.path + "/payload") != nil)
        #expect(refreshed.resolveIndex(forDiskPath: trashed.path) == nil)
        #expect(fileMap(refreshed) == fileMap(try await scanner.scan(target: .folder(root))))
    }

    @Test("Folders already known to be too large aren't rescanned on every event")
    func knownTooLargeFoldersAreNotRescanned() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-known-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))
        let growing = root.appendingPathComponent("unzipping")
        try fm.createDirectory(at: growing, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: growing.appendingPathComponent("f"))

        let result = await TreeRefresher.fsEventEdits(
            in: base, changed: [growing.path], recursive: [], descendantLimit: 50_000,
            knownTooLarge: [growing.path], scanner: scanner
        )
        #expect(result.edits.isEmpty)
        #expect(result.tooLarge == [growing.path])
    }

    @Test("A recursive change under a new folder scans it in instead of marking the root")
    func recursiveChangeUnderNewFolder() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-recnew-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let scanner = LocalAPFSScanner()
        let base = try await scanner.scan(target: .folder(root))
        let deep = root.appendingPathComponent("cloned/repo/src")
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data(repeating: 2, count: 1_024).write(to: deep.appendingPathComponent("main.swift"))

        let result = await TreeRefresher.fsEventEdits(
            in: base, changed: [], recursive: [deep.path], descendantLimit: 50_000, scanner: scanner
        )
        #expect(result.tooLarge.isEmpty)
        let refreshed = SnapshotSplicer.apply(result.edits, to: base)
        #expect(refreshed.resolveIndex(forDiskPath: deep.path + "/main.swift") != nil)
    }

    @Test("Refresh This Folder may enter folders the scan couldn't read, but never another volume")
    func userInitiatedRefreshEntersSkippedFolders() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-user-\(UUID().uuidString)").resolvingSymlinksInPath()
        for name in ["Documents", "Volume"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data(repeating: 3, count: 2_048).write(to: root.appendingPathComponent(name + "/file"))
        }
        defer { try? fm.removeItem(at: root) }
        let builder = FileTreeArenaBuilder(rootName: "Root", initialNodeCapacity: 8)
        var names: [UInt8] = []
        var entries: [PendingEntry] = []
        for (name, flags) in [("Documents", NodeFlags([.isDirectory])), ("Volume", NodeFlags([.isDirectory, .isMountPoint]))] {
            let bytes = Array(name.utf8)
            entries.append(PendingEntry(nameStartInBatch: names.count, nameLength: UInt16(bytes.count),
                                        allocatedSize: 0, logicalSize: 0, modTime: 0, flags: flags))
            names += bytes
        }
        let (_, dirs) = builder.appendDirectoryBatch(parentIdx: 0, entries: entries, batchNameBytes: names)
        builder.recordInaccessible(nodeIdx: dirs[0], path: root.path + "/Documents")
        let base = builder.finalize(metadataBase: SnapshotMetadata(
            rootDisplayPath: root.path, scanRootPath: root.path, fdaGranted: false, isFullDataVolume: false
        )).snapshot

        let documents = try #require(base.resolveIndex(forDiskPath: root.path + "/Documents"))
        let volume = try #require(base.resolveIndex(forDiskPath: root.path + "/Volume"))
        #expect(await TreeRefresher.subtreeEdit(in: base, at: documents).edits.isEmpty)
        let explicit = await TreeRefresher.subtreeEdit(in: base, at: documents, userInitiated: true)
        let refreshed = SnapshotSplicer.apply(explicit.edits, to: base)
        #expect(refreshed.resolveIndex(forDiskPath: root.path + "/Documents/file") != nil)
        #expect(await TreeRefresher.subtreeEdit(in: base, at: volume, userInitiated: true).edits.isEmpty)
    }
}
