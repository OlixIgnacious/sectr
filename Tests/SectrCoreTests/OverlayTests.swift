import Foundation
import Testing
@testable import SectrCore

@Suite("ArenaOverlay & 1-Level FSEvents Refresh Tests")
struct OverlayTests {
    @Test("Tombstone, ancestor deltas, Trash rename, and compaction remap")
    func overlayDeltasAndCompaction() {
        let builder = FileTreeArenaBuilder(rootName: "Root", initialNodeCapacity: 16)
        let (_, dirs) = builder.appendDirectoryBatch(
            parentIdx: 0,
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 4, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory]),
                PendingEntry(nameStartInBatch: 4, nameLength: 6, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("work.Trash".utf8)
        )

        builder.appendDirectoryBatch(
            parentIdx: dirs[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 5, allocatedSize: 10_000, logicalSize: 10_000, modTime: 0, flags: []),
                PendingEntry(nameStartInBatch: 5, nameLength: 5, allocatedSize: 4_000, logicalSize: 4_000, modTime: 0, flags: [])
            ],
            batchNameBytes: Array("largeother".utf8)
        )

        let snap = builder.finalize(
            metadataBase: SnapshotMetadata(
                rootDisplayPath: "/tmp/ov",
                scanRootPath: "/tmp/ov",
                fdaGranted: true,
                isFullDataVolume: false
            )
        ).snapshot

        let overlay = ArenaOverlay(baseSnapshot: snap)
        let rootRef = snap.rootRef
        let topKids = overlay.children(of: rootRef)
        let workRef = topKids[0]
        let trashRef = topKids[1]
        let largeRef = overlay.children(of: workRef)[0]
        let otherRef = overlay.children(of: workRef)[1]

        #expect(overlay.effectiveAllocatedSize(of: rootRef) == 14_000)
        #expect(overlay.effectiveAllocatedSize(of: workRef) == 14_000)

        // Trash rename moves 10_000 from work/large into .Trash -> root total stays 14_000!
        overlay.applyTrashRename(sourceRef: largeRef, trashDirRef: trashRef)
        #expect(overlay.overlayVersion > 0)
        #expect(overlay.effectiveAllocatedSize(of: largeRef) == 0)
        #expect(overlay.effectiveAllocatedSize(of: workRef) == 4_000)
        #expect(overlay.effectiveAllocatedSize(of: trashRef) == 10_000)
        #expect(overlay.effectiveAllocatedSize(of: rootRef) == 14_000)

        // Re-sorted root children now put .Trash (10_000) before work (4_000)
        let reorderedTop = overlay.children(of: rootRef)
        #expect(overlay.name(of: reorderedTop[0]) == ".Trash")
        #expect(overlay.name(of: reorderedTop[1]) == "work")

        // Compact & check remap keeps `otherRef` valid
        let (compacted, remap) = overlay.compact()
        let mappedOther = remap[otherRef]!
        #expect(compacted.name(at: mappedOther.index) == "other")
        #expect(compacted.node(at: mappedOther.index).allocatedSize == 4_000)
        #expect(compacted.node(at: 0).allocatedSize == 14_000)
    }

    @Test("One-level FSEvents refresh preserves existing subfolders and scans only new subfolders")
    func oneLevelRefreshPreservesSubtrees() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-1lvl-\(UUID().uuidString)")
        let keepDir = root.appendingPathComponent("keepDir")
        let keepNested = keepDir.appendingPathComponent("nested")
        try fm.createDirectory(at: keepNested, withIntermediateDirectories: true)
        try Data(repeating: 0x11, count: 8192).write(to: keepNested.appendingPathComponent("payload.bin"))
        try Data(repeating: 0x22, count: 4096).write(to: root.appendingPathComponent("old.bin"))
        defer { try? fm.removeItem(at: root) }

        let scanner = LocalAPFSScanner()
        let baseSnap = try await scanner.scan(target: .folder(root))
        let overlay = ArenaOverlay(baseSnapshot: baseSnap)
        let initialTotal = overlay.effectiveAllocatedSize(of: baseSnap.rootRef)
        #expect(initialTotal >= 12_288)

        // Mutate root: delete old.bin, add a brand new folder newDir/sub.bin; keepDir is untouched
        try fm.removeItem(at: root.appendingPathComponent("old.bin"))
        let newDir = root.appendingPathComponent("newDir")
        try fm.createDirectory(at: newDir, withIntermediateDirectories: true)
        try Data(repeating: 0x33, count: 16_384).write(to: newDir.appendingPathComponent("sub.bin"))

        try await overlay.refreshDirectoryOneLevel(at: baseSnap.rootRef, scanner: scanner)

        let kids = overlay.children(of: baseSnap.rootRef)
        let kidNames = kids.map { overlay.name(of: $0) }
        #expect(Set(kidNames) == ["keepDir", "newDir"])

        // Verify untouched keepDir still resolves into nested/payload.bin!
        let resolvedKeep = kids.first(where: { overlay.name(of: $0) == "keepDir" })!
        let keepChildren = overlay.children(of: resolvedKeep)
        #expect(keepChildren.map { overlay.name(of: $0) } == ["nested"])

        // Verify newly added newDir was scanned recursively
        let resolvedNew = kids.first(where: { overlay.name(of: $0) == "newDir" })!
        let newChildren = overlay.children(of: resolvedNew)
        #expect(newChildren.map { overlay.name(of: $0) } == ["sub.bin"])
        #expect(overlay.effectiveAllocatedSize(of: resolvedNew) >= 16_384)
    }
}
