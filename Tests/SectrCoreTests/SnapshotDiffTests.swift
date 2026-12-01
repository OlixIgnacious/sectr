import Foundation
import Testing
@testable import SectrCore

@Suite("SnapshotStore Bidirectional Threshold & FDA Diff Tests")
struct SnapshotDiffTests {
    private func makeTree(
        directories: [(pathSegments: [String], fileSize: UInt64)],
        fdaGranted: Bool,
        inaccessibleCount: Int = 0
    ) -> DiskSnapshot {
        let builder = FileTreeArenaBuilder(rootName: "Macintosh HD", initialNodeCapacity: 64)

        // Collect unique child directories & files per parent path so appendDirectoryBatch is called once per parent.
        var childDirsByParent: [[String]: Set<String>] = [:]
        var filesByParent: [[String]: UInt64] = [:]

        for item in directories {
            filesByParent[item.pathSegments, default: 0] &+= item.fileSize
            for i in 0 ..< item.pathSegments.count {
                let parent = Array(item.pathSegments[0 ..< i])
                childDirsByParent[parent, default: []].insert(item.pathSegments[i])
            }
        }

        var queue: [(segments: [String], nodeIdx: Int32)] = [([], 0)]
        var head = 0
        while head < queue.count {
            let (segs, nodeIdx) = queue[head]
            head += 1

            let subNames = Array(childDirsByParent[segs, default: []]).sorted()
            var entries: [PendingEntry] = []
            var batchBytes: [UInt8] = []

            for name in subNames {
                let start = batchBytes.count
                let utf8 = Array(name.utf8)
                batchBytes.append(contentsOf: utf8)
                entries.append(
                    PendingEntry(nameStartInBatch: start, nameLength: UInt16(utf8.count), allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
                )
            }
            if let fileSize = filesByParent[segs] {
                let start = batchBytes.count
                let utf8 = Array("blob.bin".utf8)
                batchBytes.append(contentsOf: utf8)
                entries.append(
                    PendingEntry(nameStartInBatch: start, nameLength: UInt16(utf8.count), allocatedSize: fileSize, logicalSize: fileSize, modTime: 0, flags: [])
                )
            }

            if !entries.isEmpty {
                let (_, createdDirs) = builder.appendDirectoryBatch(
                    parentIdx: nodeIdx,
                    entries: entries,
                    batchNameBytes: batchBytes
                )
                for (i, dirName) in subNames.enumerated() {
                    queue.append((segs + [dirName], createdDirs[i]))
                }
            }
        }

        return builder.finalize(
            metadataBase: SnapshotMetadata(
                rootDisplayPath: "/",
                scanRootPath: "/System/Volumes/Data",
                stripDisplayPrefix: "/System/Volumes/Data",
                fdaGranted: fdaGranted,
                isFullDataVolume: true,
                inaccessibleCount: inaccessibleCount
            )
        ) { _ in
            [(name: "System (Sealed Volume)", allocated: 12_000_000_000, logical: 12_000_000_000)]
        }.snapshot
    }

    @Test("Bidirectional pruning threshold avoids false new/deleted reports and strips Data prefix")
    func bidirectionalThresholdDiff() throws {
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("sectr-diff-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }
        let store = try SnapshotStore(databaseURL: dbURL)

        let threshold: UInt64 = 50_000_000

        // Baseline: depth-5 folder `grew` is 10 MB (< 50 MB -> pruned), `shrank` is 80 MB (>= 50 MB -> stored)
        let baseSnap = makeTree(
            directories: [
                (["Users", "dev", "work", "app", "grew"], 10_000_000),
                (["Users", "dev", "work", "app", "shrank"], 80_000_000)
            ],
            fdaGranted: true,
            inaccessibleCount: 5
        )
        let baseRecord = try store.record(snapshot: baseSnap, scanKind: .full, pruningThresholdBytes: threshold)

        // Current: `grew` exploded to 5 GB (now stored!), `shrank` dropped to 12 MB (now pruned!)
        let currSnap = makeTree(
            directories: [
                (["Users", "dev", "work", "app", "grew"], 5_000_000_000),
                (["Users", "dev", "work", "app", "shrank"], 12_000_000)
            ],
            fdaGranted: true,
            inaccessibleCount: 9
        )
        let currRecord = try store.record(snapshot: currSnap, scanKind: .incrementalFSEvents, pruningThresholdBytes: threshold)

        let report = try store.diff(baseline: baseRecord, current: currRecord)

        // Same fdaGranted (true) -> no false permission warning despite different inaccessibleCount!
        #expect(report.fdaMismatchWarning == nil)

        // Verify /System/Volumes/Data prefix stripped & virtual slice excluded
        #expect(!report.entries.contains(where: { $0.relativePath.contains("System (Sealed Volume)") }))
        #expect(!report.entries.contains(where: { $0.relativePath.hasPrefix("/System/Volumes/Data") }))

        let grewEntry = report.entries.first(where: { $0.relativePath == "/Users/dev/work/app/grew" })
        #expect(grewEntry != nil)
        if case .grewPastThreshold(let t, let minD, let maxD) = grewEntry?.kind {
            #expect(t == threshold)
            #expect(minD == 4_950_000_000)
            #expect(maxD == 5_000_000_000)
        } else {
            Issue.record("Expected grewPastThreshold diff entry")
        }

        let shrankEntry = report.entries.first(where: { $0.relativePath == "/Users/dev/work/app/shrank" })
        #expect(shrankEntry != nil)
        if case .droppedBelowThresholdOrDeleted = shrankEntry?.kind {
            // expected
        } else {
            Issue.record("Expected droppedBelowThresholdOrDeleted diff entry")
        }
    }

    @Test("FDA mismatch triggers explicit warning banner")
    func fdaMismatchWarning() throws {
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("sectr-fda-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: dbURL) }
        let store = try SnapshotStore(databaseURL: dbURL)

        let r1 = try store.record(snapshot: makeTree(directories: [(["Users", "a"], 100_000_000)], fdaGranted: false), scanKind: .full)
        let r2 = try store.record(snapshot: makeTree(directories: [(["Users", "a"], 500_000_000)], fdaGranted: true), scanKind: .full)

        let report = try store.diff(baseline: r1, current: r2)
        #expect(report.fdaMismatchWarning != nil)
    }
}
