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

        let edits = await TreeRefresher.oneLevelEdits(in: base, directory: 0, scanner: scanner)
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
            if let edit = await TreeRefresher.subtreeEdit(in: base, at: idx, scanner: scanner) { edits.append(edit) }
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
}
