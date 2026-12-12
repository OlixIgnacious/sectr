import Foundation

/// Why the disk says it holds more than a scan found. The two numbers never match exactly: macOS
/// keeps space that no folder walk can see. This only reports the gap and names the things that
/// were actually measured and could be part of it; it never claims one of them is *the* cause.
public struct ScanReconciliation: Sendable, Equatable {
    public enum Possible: Sendable, Equatable, Hashable {
        /// Space macOS can give back on demand (approximate).
        case purgeable(bytes: UInt64)
        /// Local Time Machine snapshots hold deleted files.
        case localSnapshots(count: Int)
        /// Folders the scan could not open.
        case skippedFolders(count: Int)
        /// Folders macOS protects even with Full Disk Access.
        case systemProtected(count: Int)
    }

    public let usedOnDisk: UInt64
    public let scanned: UInt64
    public let notScanned: UInt64
    /// Only what applies to this scan, in the order worth mentioning.
    public let possible: [Possible]

    /// Gaps smaller than this are rounding noise and not worth a line.
    public static let minimumGap: UInt64 = 500_000_000

    /// Nil when the comparison would be misleading: a folder scan (it is not the whole volume), a
    /// summary rebuilt from the database, or a gap too small to matter.
    public static func make(
        usedBytes: UInt64,
        scannedBytes: UInt64,
        isWholeVolumeScan: Bool,
        isSummary: Bool,
        purgeableBytes: UInt64?,
        localSnapshotCount: Int,
        inaccessibleCount: Int,
        fdaGranted: Bool
    ) -> ScanReconciliation? {
        guard isWholeVolumeScan, !isSummary, usedBytes > scannedBytes else { return nil }
        let gap = usedBytes - scannedBytes
        guard gap >= minimumGap else { return nil }

        var possible: [Possible] = []
        if let purgeableBytes, purgeableBytes > 0 { possible.append(.purgeable(bytes: purgeableBytes)) }
        if localSnapshotCount > 0 { possible.append(.localSnapshots(count: localSnapshotCount)) }
        if inaccessibleCount > 0 {
            possible.append(fdaGranted ? .systemProtected(count: inaccessibleCount) : .skippedFolders(count: inaccessibleCount))
        }
        return ScanReconciliation(usedOnDisk: usedBytes, scanned: scannedBytes, notScanned: gap, possible: possible)
    }
}
