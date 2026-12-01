import Foundation
import Testing
@testable import SectrCore

@Suite("ArenaSearch Tests")
struct SearchTests {
    private func buildSampleSnapshot() -> DiskSnapshot {
        let builder = FileTreeArenaBuilder(rootName: "Root", initialNodeCapacity: 16)
        // Two adjacent names: "barfo" + "obaz" -> must NOT match "foo" across boundary!
        // Plus NFD "cafe\u{0301}.txt" and NFC "caf\u{00E9}.txt", plus a virtual slice.
        let namesList = [
            "barfo",
            "obaz",
            "cafe\u{0301}_nfd.txt",
            "caf\u{00E9}_nfc.txt",
            "BigArchive.tar"
        ]
        var bytes: [UInt8] = []
        var entries: [PendingEntry] = []
        for (idx, name) in namesList.enumerated() {
            let start = bytes.count
            let utf8 = Array(name.utf8)
            bytes.append(contentsOf: utf8)
            entries.append(
                PendingEntry(
                    nameStartInBatch: start,
                    nameLength: UInt16(utf8.count),
                    allocatedSize: UInt64((idx + 1) * 1024),
                    logicalSize: UInt64((idx + 1) * 1000),
                    modTime: 0,
                    flags: []
                )
            )
        }
        builder.appendDirectoryBatch(parentIdx: 0, entries: entries, batchNameBytes: bytes)

        return builder.finalize(
            metadataBase: SnapshotMetadata(
                rootDisplayPath: "/tmp/search",
                scanRootPath: "/tmp/search",
                fdaGranted: true,
                isFullDataVolume: false
            )
        ) { _ in
            [(name: "BigVirtualCafe", allocated: 99_999, logical: 99_999)]
        }.snapshot
    }

    @Test("Per-name scan prevents matching across adjacent name boundaries")
    func boundaryGuard() {
        let snap = buildSampleSnapshot()
        let matches = ArenaSearch.searchSnapshot(query: "foo", in: snap)
        #expect(matches.isEmpty)
    }

    @Test("ASCII query matches NFD cafe but not NFC cafe, and excludes virtual nodes")
    func asciiVsUnicodeNormalization() {
        let snap = buildSampleSnapshot()
        let asciiMatches = ArenaSearch.searchSnapshot(query: "cafe", in: snap)
        #expect(asciiMatches.map(\.name) == ["cafe\u{0301}_nfd.txt"])

        let unicodeMatches = ArenaSearch.searchSnapshot(query: "caf\u{00E9}", in: snap)
        #expect(Set(unicodeMatches.map(\.name)) == ["cafe\u{0301}_nfd.txt", "caf\u{00E9}_nfc.txt"])
    }
}
