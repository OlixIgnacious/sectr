import Foundation

/// Rebuilds a read-only, folders-only tree from a scan's stored SQLite rows, so launch can show the
/// last scan without keeping the full binary tree on disk.
///
/// Each folder's size not covered by its stored subfolders becomes one virtual
/// "Files and smaller folders" entry, so every level still adds up to the stored total.
public enum SummaryTree {
    public static let remainderName = "Files and smaller folders"

    public static func snapshot(for record: StoredScanRecord, rows: [StoredDirSummary]) -> DiskSnapshot {
        let rootPath = record.rootPath
        let rootName: String = {
            if record.isFullDataVolume || rootPath == "/" { return "Macintosh HD" }
            let last = (rootPath as NSString).lastPathComponent
            return last.isEmpty ? rootPath : last
        }()

        var bytesByPath: [String: UInt64] = [:]
        for row in rows where row.path != rootPath {
            bytesByPath[row.path] = row.allocatedBytes
        }

        // Group rows under their parent. A row whose parent wasn't stored hangs off the closest
        // stored ancestor (or the root), so nothing is lost.
        var children: [String: [String]] = [:]
        for path in bytesByPath.keys {
            var parent = (path as NSString).deletingLastPathComponent
            while parent != rootPath, bytesByPath[parent] == nil {
                let next = (parent as NSString).deletingLastPathComponent
                if next == parent || !isInside(parent, root: rootPath) {
                    parent = rootPath
                    break
                }
                parent = next
            }
            children[parent, default: []].append(path)
        }

        let builder = FileTreeArenaBuilder(rootName: rootName, initialNodeCapacity: rows.count * 2 + 2)
        var queue: [(index: Int32, path: String, bytes: UInt64)] = [(0, rootPath, record.totalAllocated)]
        var head = 0
        while head < queue.count {
            let (index, path, bytes) = queue[head]
            head += 1

            let kids = (children[path] ?? []).sorted()
            var names: [UInt8] = []
            var entries: [PendingEntry] = []
            var covered: UInt64 = 0
            for kid in kids {
                let nameBytes = Array((kid as NSString).lastPathComponent.utf8)
                entries.append(PendingEntry(
                    nameStartInBatch: names.count, nameLength: UInt16(clamping: nameBytes.count),
                    allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory]
                ))
                names.append(contentsOf: nameBytes)
                covered &+= bytesByPath[kid] ?? 0
            }
            if bytes > covered {
                let nameBytes = Array(remainderName.utf8)
                entries.append(PendingEntry(
                    nameStartInBatch: names.count, nameLength: UInt16(nameBytes.count),
                    allocatedSize: bytes - covered, logicalSize: bytes - covered, modTime: 0, flags: [.isVirtual]
                ))
                names.append(contentsOf: nameBytes)
            }
            guard !entries.isEmpty else { continue }
            let (_, dirIndices) = builder.appendDirectoryBatch(parentIdx: index, entries: entries, batchNameBytes: names)
            for (dirIndex, kid) in zip(dirIndices, kids) {
                queue.append((dirIndex, kid, bytesByPath[kid] ?? 0))
            }
        }

        let metadata = SnapshotMetadata(
            rootDisplayPath: rootPath,
            scanRootPath: record.scanRootPath.isEmpty ? rootPath : record.scanRootPath,
            stripDisplayPrefix: record.stripDisplayPrefix,
            timestamp: record.timestamp,
            fdaGranted: record.fdaGranted,
            isFullDataVolume: record.isFullDataVolume,
            inaccessibleCount: record.inaccessibleCount,
            lastFSEventID: record.fsEventID,
            isSummary: true
        )
        let finalized = builder.finalize(metadataBase: metadata, enableCloneAccounting: false).snapshot
        return DiskSnapshot(nodes: finalized.nodes, names: finalized.names, metadata: metadata)
    }

    private static func isInside(_ path: String, root: String) -> Bool {
        root == "/" ? path.hasPrefix("/") : (path == root || path.hasPrefix(root + "/"))
    }
}
