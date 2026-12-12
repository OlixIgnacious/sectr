import Testing
@testable import SectrCore

@Suite("Scan reconciliation")
struct ScanReconciliationTests {
    private let gb: UInt64 = 1_000_000_000

    private func make(used: UInt64 = 386, scanned: UInt64 = 318, whole: Bool = true, summary: Bool = false,
                      purgeable: UInt64? = nil, snapshots: Int = 0, skipped: Int = 0, fda: Bool = false) -> ScanReconciliation? {
        ScanReconciliation.make(usedBytes: used * gb, scannedBytes: scanned * gb, isWholeVolumeScan: whole, isSummary: summary,
                                purgeableBytes: purgeable.map { $0 * gb }, localSnapshotCount: snapshots,
                                inaccessibleCount: skipped, fdaGranted: fda)
    }

    @Test func reportsTheGap() {
        let r = make()
        #expect(r?.notScanned == 68 * gb)
        #expect(r?.possible.isEmpty == true)
    }

    @Test func namesOnlyWhatWasMeasured() {
        let r = make(purgeable: 12, snapshots: 3, skipped: 4, fda: false)
        #expect(r?.possible == [.purgeable(bytes: 12 * gb), .localSnapshots(count: 3), .skippedFolders(count: 4)])
    }

    @Test func protectedFoldersAreDescribedDifferentlyWithFullDiskAccess() {
        #expect(make(skipped: 2, fda: true)?.possible == [.systemProtected(count: 2)])
    }

    @Test func zeroPurgeableIsNotMentioned() {
        #expect(make(purgeable: 0)?.possible.isEmpty == true)
    }

    @Test func noComparisonForFolderScansOrSummaries() {
        #expect(make(whole: false) == nil)
        #expect(make(summary: true) == nil)
    }

    @Test func noLineWhenScanFoundMoreThanTheDiskOrTheGapIsTiny() {
        #expect(make(used: 300, scanned: 318) == nil)
        #expect(ScanReconciliation.make(usedBytes: 100 * gb + 100_000_000, scannedBytes: 100 * gb, isWholeVolumeScan: true,
                                        isSummary: false, purgeableBytes: nil, localSnapshotCount: 0,
                                        inaccessibleCount: 0, fdaGranted: false) == nil)
    }
}
