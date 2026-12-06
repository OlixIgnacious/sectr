import Foundation
import SQLite3

public enum SnapshotScanKind: String, Sendable, Codable {
    case full
    case incrementalFSEvents = "incremental_fsevents"
}

public struct StoredScanRecord: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let scanUUID: String
    public let rootPath: String
    public let timestamp: Date
    public let totalAllocated: UInt64
    public let pruningThresholdBytes: UInt64
    public let fdaGranted: Bool
    public let inaccessibleCount: Int
    public let scanKind: SnapshotScanKind
}

public enum DiffEntryKind: Sendable, Equatable {
    case changed(delta: Int64)
    case grewPastThreshold(baselineThreshold: UInt64, minDelta: Int64, maxDelta: Int64)
    case droppedBelowThresholdOrDeleted(currentThreshold: UInt64, minShrink: Int64, maxShrink: Int64)
}

public struct SnapshotDiffEntry: Identifiable, Sendable, Equatable {
    public var id: String { relativePath }
    public let relativePath: String
    public let baselineBytes: UInt64?
    public let currentBytes: UInt64?
    public let kind: DiffEntryKind

    /// Representative signed change used for sorting (positive = growth, negative = shrinkage).
    public var sortMagnitude: UInt64 {
        switch kind {
        case .changed(let delta):
            return delta == Int64.min ? UInt64(Int64.max) : UInt64(abs(delta))
        case .grewPastThreshold(_, _, let maxDelta):
            return maxDelta > 0 ? UInt64(maxDelta) : 0
        case .droppedBelowThresholdOrDeleted(_, _, let maxShrink):
            return maxShrink > 0 ? UInt64(maxShrink) : 0
        }
    }

    public var isGrowth: Bool {
        switch kind {
        case .changed(let d): return d > 0
        case .grewPastThreshold: return true
        case .droppedBelowThresholdOrDeleted: return false
        }
    }

    public var formattedDelta: String {
        switch kind {
        case .changed(let delta):
            return SizeFormatter.signedString(fromDelta: delta)
        case .grewPastThreshold(let thresh, let minD, let maxD):
            let minStr = SizeFormatter.signedString(fromDelta: max(0, minD))
            let maxStr = SizeFormatter.signedString(fromDelta: max(0, maxD))
            let threshStr = SizeFormatter.string(fromBytes: thresh)
            return "New large folder: grew by \(minStr) to \(maxStr) (previously under \(threshStr), so not tracked)"
        case .droppedBelowThresholdOrDeleted(let thresh, _, _):
            let threshStr = SizeFormatter.string(fromBytes: thresh)
            return "Shrank below \(threshStr) or was deleted"
        }
    }
}

public struct SnapshotDiffReport: Sendable, Equatable {
    public let baseline: StoredScanRecord
    public let current: StoredScanRecord
    public let fdaMismatchWarning: String?
    public let entries: [SnapshotDiffEntry]

    public var totalDeltaBytes: Int64 {
        Int64(clamping: current.totalAllocated) &- Int64(clamping: baseline.totalAllocated)
    }
}

/// Lightweight WAL-mode `libsqlite3` snapshot history & threshold-aware diff engine.
/// Only clean full scans or compacted FSEvents-replayed scans should be recorded here—never uncompacted overlays.
public final class SnapshotStore: @unchecked Sendable {
    public static let defaultPruningThresholdBytes: UInt64 = 50_000_000 // 50 MB (decimal)

    private let dbURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public static var defaultDatabaseURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Sectr/snapshots.sqlite")
    }

    public init(databaseURL: URL = SnapshotStore.defaultDatabaseURL) throws {
        self.dbURL = databaseURL
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(
            databaseURL.path,
            &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open failed"
            if let handle { sqlite3_close(handle) }
            throw NSError(domain: "Sectr.SnapshotStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
        self.db = handle
        try migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrate() throws {
        try exec("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;

        CREATE TABLE IF NOT EXISTS scans (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            scan_uuid TEXT NOT NULL UNIQUE,
            root_path TEXT NOT NULL,
            timestamp REAL NOT NULL,
            total_allocated INTEGER NOT NULL,
            pruning_threshold_bytes INTEGER NOT NULL,
            fda_granted INTEGER NOT NULL,
            inaccessible_count INTEGER NOT NULL,
            scan_kind TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS dir_summaries (
            scan_id INTEGER NOT NULL REFERENCES scans(id) ON DELETE CASCADE,
            relative_path TEXT NOT NULL,
            allocated_bytes INTEGER NOT NULL,
            file_count INTEGER NOT NULL,
            depth INTEGER NOT NULL,
            PRIMARY KEY (scan_id, relative_path)
        );

        CREATE INDEX IF NOT EXISTS idx_scans_root_time ON scans(root_path, timestamp DESC);
        """)
    }

    /// Persists a compacted `DiskSnapshot` summary (excluding `isVirtual` nodes).
    @discardableResult
    public func record(
        snapshot: DiskSnapshot,
        scanKind: SnapshotScanKind,
        pruningThresholdBytes: UInt64 = SnapshotStore.defaultPruningThresholdBytes
    ) throws -> StoredScanRecord {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw storeError("Database closed") }

        let rootDisplay = snapshot.metadata.rootDisplayPath
        // Compute total excluding virtual top-level slices so system/snapshot variance doesn't pollute diffs.
        var nonVirtualTotal: UInt64 = 0
        for childIdx in snapshot.childIndices(of: 0) {
            let child = snapshot.node(at: childIdx)
            if !child.isVirtual {
                nonVirtualTotal &+= child.allocatedSize
            }
        }
        if snapshot.childIndices(of: 0).isEmpty {
            nonVirtualTotal = snapshot.node(at: 0).allocatedSize
        }

        // Collect pruned directory rows (depth <= 4 OR allocatedSize >= pruningThresholdBytes), excluding isVirtual.
        struct SummaryRow {
            let path: String
            let bytes: UInt64
            let fileCount: UInt32
            let depth: Int
        }

        var rows: [SummaryRow] = []
        rows.reserveCapacity(2048)

        var queue: [(idx: Int32, depth: Int)] = [(0, 0)]
        var head = 0
        while head < queue.count {
            let (idx, depth) = queue[head]
            head += 1

            let node = snapshot.node(at: idx)
            guard node.isDirectory, !node.isVirtual else { continue }

            let shouldStore = depth > 0 && (depth <= 4 || node.allocatedSize >= pruningThresholdBytes)
            if shouldStore {
                rows.append(
                    SummaryRow(
                        path: snapshot.displayPath(for: idx),
                        bytes: node.allocatedSize,
                        fileCount: node.descendantCount,
                        depth: depth
                    )
                )
            }

            for childIdx in snapshot.childIndices(of: idx) {
                let child = snapshot.node(at: childIdx)
                if child.isDirectory && !child.isVirtual && (depth + 1 <= 4 || child.allocatedSize >= pruningThresholdBytes) {
                    queue.append((childIdx, depth + 1))
                }
            }
        }

        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let scanUUID = snapshot.arenaID.uuidString
            let insertScanSQL = """
            INSERT INTO scans (scan_uuid, root_path, timestamp, total_allocated, pruning_threshold_bytes, fda_granted, inaccessible_count, scan_kind)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, insertScanSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw lastSQLiteError()
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, scanUUID, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, rootDisplay, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 3, snapshot.metadata.timestamp.timeIntervalSince1970)
            sqlite3_bind_int64(stmt, 4, Int64(bitPattern: nonVirtualTotal))
            sqlite3_bind_int64(stmt, 5, Int64(bitPattern: pruningThresholdBytes))
            sqlite3_bind_int(stmt, 6, snapshot.metadata.fdaGranted ? 1 : 0)
            sqlite3_bind_int(stmt, 7, Int32(snapshot.metadata.inaccessibleCount))
            sqlite3_bind_text(stmt, 8, scanKind.rawValue, -1, SQLITE_TRANSIENT)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastSQLiteError()
            }
            let scanID = sqlite3_last_insert_rowid(db)

            let insertRowSQL = """
            INSERT OR REPLACE INTO dir_summaries (scan_id, relative_path, allocated_bytes, file_count, depth)
            VALUES (?, ?, ?, ?, ?);
            """
            var rowStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, insertRowSQL, -1, &rowStmt, nil) == SQLITE_OK, let rowStmt else {
                throw lastSQLiteError()
            }
            defer { sqlite3_finalize(rowStmt) }

            for row in rows {
                sqlite3_reset(rowStmt)
                sqlite3_clear_bindings(rowStmt)
                sqlite3_bind_int64(rowStmt, 1, scanID)
                sqlite3_bind_text(rowStmt, 2, row.path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(rowStmt, 3, Int64(bitPattern: row.bytes))
                sqlite3_bind_int64(rowStmt, 4, Int64(row.fileCount))
                sqlite3_bind_int(rowStmt, 5, Int32(row.depth))
                guard sqlite3_step(rowStmt) == SQLITE_DONE else {
                    throw lastSQLiteError()
                }
            }

            try exec("COMMIT;")

            return StoredScanRecord(
                id: scanID,
                scanUUID: scanUUID,
                rootPath: rootDisplay,
                timestamp: snapshot.metadata.timestamp,
                totalAllocated: nonVirtualTotal,
                pruningThresholdBytes: pruningThresholdBytes,
                fdaGranted: snapshot.metadata.fdaGranted,
                inaccessibleCount: snapshot.metadata.inaccessibleCount,
                scanKind: scanKind
            )
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func listScans(forRootPath rootPath: String? = nil, limit: Int = 50) throws -> [StoredScanRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { throw storeError("Database closed") }

        let sql: String
        if rootPath != nil {
            sql = """
            SELECT id, scan_uuid, root_path, timestamp, total_allocated, pruning_threshold_bytes, fda_granted, inaccessible_count, scan_kind
            FROM scans WHERE root_path = ? ORDER BY timestamp DESC LIMIT ?;
            """
        } else {
            sql = """
            SELECT id, scan_uuid, root_path, timestamp, total_allocated, pruning_threshold_bytes, fda_granted, inaccessible_count, scan_kind
            FROM scans ORDER BY timestamp DESC LIMIT ?;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastSQLiteError()
        }
        defer { sqlite3_finalize(stmt) }

        if let rootPath {
            sqlite3_bind_text(stmt, 1, rootPath, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, Int32(limit))
        } else {
            sqlite3_bind_int(stmt, 1, Int32(limit))
        }

        var out: [StoredScanRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let uuid = String(cString: sqlite3_column_text(stmt, 1))
            let root = String(cString: sqlite3_column_text(stmt, 2))
            let ts = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
            let total = UInt64(bitPattern: sqlite3_column_int64(stmt, 4))
            let thresh = UInt64(bitPattern: sqlite3_column_int64(stmt, 5))
            let fda = sqlite3_column_int(stmt, 6) != 0
            let inacc = Int(sqlite3_column_int(stmt, 7))
            let kindStr = String(cString: sqlite3_column_text(stmt, 8))
            let kind = SnapshotScanKind(rawValue: kindStr) ?? .full

            out.append(
                StoredScanRecord(
                    id: id,
                    scanUUID: uuid,
                    rootPath: root,
                    timestamp: ts,
                    totalAllocated: total,
                    pruningThresholdBytes: thresh,
                    fdaGranted: fda,
                    inaccessibleCount: inacc,
                    scanKind: kind
                )
            )
        }
        return out
    }

    /// Computes a bidirectional threshold-aware & FDA-aware diff between `baseline` and `current`.
    public func diff(baseline: StoredScanRecord, current: StoredScanRecord) throws -> SnapshotDiffReport {
        lock.lock()
        let baseMap: [String: UInt64]
        let currMap: [String: UInt64]
        do {
            baseMap = try loadSummariesUnlocked(scanID: baseline.id)
            currMap = try loadSummariesUnlocked(scanID: current.id)
            lock.unlock()
        } catch {
            lock.unlock()
            throw error
        }

        let warning: String? = (baseline.fdaGranted != current.fdaGranted)
            ? "Full Disk Access differed between these scans (baseline: \(baseline.fdaGranted ? "Granted" : "Not Granted"), current: \(current.fdaGranted ? "Granted" : "Not Granted")). Permission differences may explain large changes."
            : nil

        let allPaths = Set(baseMap.keys).union(currMap.keys)
        var entries: [SnapshotDiffEntry] = []
        entries.reserveCapacity(allPaths.count)

        for path in allPaths {
            switch (baseMap[path], currMap[path]) {
            case let (.some(b), .some(c)):
                if b != c {
                    let delta = Int64(clamping: c) &- Int64(clamping: b)
                    entries.append(
                        SnapshotDiffEntry(
                            relativePath: path,
                            baselineBytes: b,
                            currentBytes: c,
                            kind: .changed(delta: delta)
                        )
                    )
                }

            case let (.none, .some(c)):
                let thresh = baseline.pruningThresholdBytes
                let minDelta = Int64(clamping: c) &- Int64(clamping: thresh)
                let maxDelta = Int64(clamping: c)
                entries.append(
                    SnapshotDiffEntry(
                        relativePath: path,
                        baselineBytes: nil,
                        currentBytes: c,
                        kind: .grewPastThreshold(baselineThreshold: thresh, minDelta: minDelta, maxDelta: maxDelta)
                    )
                )

            case let (.some(b), .none):
                let thresh = current.pruningThresholdBytes
                let minShrink = Int64(clamping: b) &- Int64(clamping: thresh)
                let maxShrink = Int64(clamping: b)
                entries.append(
                    SnapshotDiffEntry(
                        relativePath: path,
                        baselineBytes: b,
                        currentBytes: nil,
                        kind: .droppedBelowThresholdOrDeleted(currentThreshold: thresh, minShrink: minShrink, maxShrink: maxShrink)
                    )
                )

            case (.none, .none):
                break
            }
        }

        entries.sort { lhs, rhs in
            if lhs.sortMagnitude != rhs.sortMagnitude {
                return lhs.sortMagnitude > rhs.sortMagnitude
            }
            return lhs.relativePath < rhs.relativePath
        }

        return SnapshotDiffReport(
            baseline: baseline,
            current: current,
            fdaMismatchWarning: warning,
            entries: entries
        )
    }

    private func loadSummariesUnlocked(scanID: Int64) throws -> [String: UInt64] {
        guard let db else { throw storeError("Database closed") }
        let sql = "SELECT relative_path, allocated_bytes FROM dir_summaries WHERE scan_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw lastSQLiteError()
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, scanID)

        var map: [String: UInt64] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let path = String(cString: sqlite3_column_text(stmt, 0))
            let bytes = UInt64(bitPattern: sqlite3_column_int64(stmt, 1))
            map[path] = bytes
        }
        return map
    }

    private func exec(_ sql: String) throws {
        guard let db else { throw storeError("Database closed") }
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? "SQLite error \(rc)"
            sqlite3_free(errPtr)
            throw storeError(msg)
        }
    }

    private func lastSQLiteError() -> Error {
        let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
        return storeError(msg)
    }

    private func storeError(_ msg: String) -> Error {
        NSError(domain: "Sectr.SnapshotStore", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
