import Foundation
import Testing
@testable import SectrCore

@Suite("Arena & Persistence Tests")
struct ArenaTests {
    @Test("FileNode has exact 48-byte stride and size")
    func fileNodeStride() {
        #expect(MemoryLayout<FileNode>.size == 48)
        #expect(MemoryLayout<FileNode>.stride == 48)
        #expect(MemoryLayout<FileNode>.alignment == 8)
    }

    @Test("Deterministic hard-link attribution, rollup, BFS sort tie-break, and mmap roundtrip")
    func buildRollupCompactAndMmap() throws {
        let builder = FileTreeArenaBuilder(rootName: "Root", initialNodeCapacity: 32)

        // Append top-level dirs: "z_dir" and "a_dir"
        let topNames = Array("z_dira_dir".utf8)
        let (_, topDirs) = builder.appendDirectoryBatch(
            parentIdx: 0,
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 5, allocatedSize: 0, logicalSize: 0, modTime: 100, flags: [.isDirectory]),
                PendingEntry(nameStartInBatch: 5, nameLength: 5, allocatedSize: 0, logicalSize: 0, modTime: 100, flags: [.isDirectory])
            ],
            batchNameBytes: topNames
        )
        let zDir = topDirs[0]
        let aDir = topDirs[1]

        // Add children with equal size (4096) and a hard-linked pair across z_dir/deep/hl and a_dir/hl
        // Regardless of insertion order, a_dir/hl is shorter path -> canonical copy!
        let zSubNames = Array("sub".utf8)
        let (_, zSubDirs) = builder.appendDirectoryBatch(
            parentIdx: zDir,
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 3, allocatedSize: 0, logicalSize: 0, modTime: 100, flags: [.isDirectory])
            ],
            batchNameBytes: zSubNames
        )

        let hlFileID: UInt64 = 999_001
        builder.appendDirectoryBatch(
            parentIdx: zSubDirs[0],
            entries: [
                PendingEntry(
                    nameStartInBatch: 0,
                    nameLength: 2,
                    allocatedSize: 8192,
                    logicalSize: 8000,
                    modTime: 100,
                    flags: [],
                    fileID: hlFileID,
                    devID: 1,
                    linkCount: 2
                )
            ],
            batchNameBytes: Array("hl".utf8)
        )

        let aChildNames = Array("hlb_eqa_eq".utf8)
        builder.appendDirectoryBatch(
            parentIdx: aDir,
            entries: [
                PendingEntry(
                    nameStartInBatch: 0,
                    nameLength: 2,
                    allocatedSize: 8192,
                    logicalSize: 8000,
                    modTime: 100,
                    flags: [],
                    fileID: hlFileID,
                    devID: 1,
                    linkCount: 2
                ),
                PendingEntry(nameStartInBatch: 2, nameLength: 4, allocatedSize: 4096, logicalSize: 4000, modTime: 100, flags: []),
                PendingEntry(nameStartInBatch: 6, nameLength: 4, allocatedSize: 4096, logicalSize: 4000, modTime: 100, flags: [])
            ],
            batchNameBytes: aChildNames
        )

        let meta = SnapshotMetadata(
            rootDisplayPath: "/tmp/root",
            scanRootPath: "/tmp/root",
            fdaGranted: true,
            isFullDataVolume: false,
            lastFSEventID: 42_000
        )

        let result = builder.finalize(metadataBase: meta) { _ in
            [(name: "Virtual Slice", allocated: 1024, logical: 1024)]
        }

        let snap = result.snapshot
        // Total = 8192 (canonical hl) + 4096 + 4096 + 1024 (virtual) = 17408
        #expect(snap.node(at: 0).allocatedSize == 17_408)
        #expect(snap.metadata.hardLinkDuplicatesRemoved == 1)

        // Root children sorted descending: a_dir (16384), Virtual Slice (1024), z_dir (0)
        let rootKids = Array(snap.childIndices(of: 0))
        #expect(rootKids.count == 3)
        #expect(snap.name(at: rootKids[0]) == "a_dir")
        #expect(snap.name(at: rootKids[1]) == "Virtual Slice")
        #expect(snap.node(at: rootKids[1]).isVirtual)
        #expect(snap.name(at: rootKids[2]) == "z_dir")

        // Equal-sized siblings under a_dir tie-break ascending by name: hl (8192), a_eq (4096), b_eq (4096)
        let aKids = Array(snap.childIndices(of: rootKids[0]))
        #expect(aKids.map { snap.name(at: $0) } == ["hl", "a_eq", "b_eq"])

        // Verify mmap persistence roundtrip
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sectr-mmap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try SnapshotPersistence.save(snap, to: tmpDir)
        let mapped = try SnapshotPersistence.loadMapped(from: tmpDir)

        #expect(mapped.nodeCount == snap.nodeCount)
        #expect(mapped.node(at: 0).allocatedSize == 17_408)
        #expect(mapped.metadata.lastFSEventID == 42_000)
        let mappedRootKids = Array(mapped.childIndices(of: 0))
        #expect(mappedRootKids.map { mapped.name(at: $0) } == ["a_dir", "Virtual Slice", "z_dir"])
    }
}
