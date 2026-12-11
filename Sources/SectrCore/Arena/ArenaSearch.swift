import Foundation

public struct SearchMatch: Sendable, Equatable {
    public let ref: NodeRef
    public let name: String
    public let displayPath: String
    public let allocatedSize: UInt64
    public let isDirectory: Bool

    public init(ref: NodeRef, name: String, displayPath: String, allocatedSize: UInt64, isDirectory: Bool) {
        self.ref = ref
        self.name = name
        self.displayPath = displayPath
        self.allocatedSize = allocatedSize
        self.isDirectory = isDirectory
    }
}

/// Fast per-node UTF-8 arena search.
/// - ASCII queries use a zero-allocation lowercase byte scan per filename (UTF-8 guarantees ASCII bytes
///   never appear inside multi-byte sequences; matches NFD forms like `cafe\u{0301}` for `"cafe"`
///   and does not match precomposed NFC `"caf\u{00E9}"`).
/// - Non-ASCII queries fall back to canonical Unicode case-insensitive matching.
public enum ArenaSearch {
    /// Searches the tree on screen. Cancelling `cancellation` (the next keystroke) stops the walk early.
    public static func search(
        query: String,
        in tree: FileTree,
        limit: Int = 200,
        cancellation: ScanCancellationToken? = nil
    ) -> [SearchMatch] {
        searchSnapshot(query: query, in: tree.snapshot, limit: limit, cancellation: cancellation)
    }

    /// Direct raw-buffer per-name search over every node of `snapshot`.
    /// Scans each filename slice individually and never crosses name boundaries.
    public static func searchSnapshot(
        query: String,
        in snapshot: DiskSnapshot,
        limit: Int = 200,
        cancellation: ScanCancellationToken? = nil
    ) -> [SearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0, snapshot.nodeCount > 1 else { return [] }

        let queryBytes = Array(trimmed.utf8)
        let isASCIIQuery = queryBytes.allSatisfy { $0 < 0x80 }
        let foldedQuery = isASCIIQuery ? queryBytes.map(asciiLowercase) : []

        var matchedIndices: [(idx: Int32, size: UInt64, isDir: Bool)] = []
        matchedIndices.reserveCapacity(min(limit * 4, 1024))

        var cancelled = false
        snapshot.nodes.withUnsafeBufferPointer { nodeBuf in
            snapshot.names.withUnsafeBufferPointer { nameBuf in
                for i in 1 ..< nodeBuf.count {
                    // A newer keystroke cancels this walk; check every 64K entries.
                    if i & 0xFFFF == 0, cancellation?.isCancelled == true {
                        cancelled = true
                        return
                    }
                    let node = nodeBuf[i]
                    if node.isVirtual { continue }
                    let start = Int(node.nameOffset)
                    let len = Int(node.nameLength)
                    if len == 0 { continue }

                    let matched: Bool
                    if isASCIIQuery {
                        matched = containsASCIICaseInsensitive(
                            haystack: nameBuf,
                            start: start,
                            length: len,
                            foldedNeedle: foldedQuery
                        )
                    } else {
                        let slice = UnsafeBufferPointer(rebasing: nameBuf[start ..< (start + len)])
                        let nameStr = String(decoding: slice, as: UTF8.self)
                        matched = nameStr.range(of: trimmed, options: [.caseInsensitive]) != nil
                    }

                    if matched {
                        matchedIndices.append((Int32(i), node.allocatedSize, node.isDirectory))
                    }
                }
            }
        }

        if cancelled { return [] }

        matchedIndices.sort { lhs, rhs in
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return snapshot.compareNames(lhs.idx, rhs.idx) < 0
        }

        return matchedIndices.prefix(limit).map { item in
            SearchMatch(
                ref: NodeRef(arenaID: snapshot.arenaID, index: item.idx),
                name: snapshot.name(at: item.idx),
                displayPath: snapshot.displayPath(for: item.idx),
                allocatedSize: item.size,
                isDirectory: item.isDir
            )
        }
    }

    @inlinable
    static func asciiLowercase(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b &+ 0x20) : b
    }

    @inlinable
    static func containsASCIICaseInsensitive(
        haystack: UnsafeBufferPointer<UInt8>,
        start: Int,
        length: Int,
        foldedNeedle: [UInt8]
    ) -> Bool {
        let nLen = foldedNeedle.count
        guard nLen > 0, length >= nLen, start >= 0, start + length <= haystack.count else {
            return false
        }
        let limit = start + length - nLen
        let first = foldedNeedle[0]
        for pos in start ... limit {
            if asciiLowercase(haystack[pos]) != first { continue }
            var matched = true
            var j = 1
            while j < nLen {
                if asciiLowercase(haystack[pos + j]) != foldedNeedle[j] {
                    matched = false
                    break
                }
                j += 1
            }
            if matched { return true }
        }
        return false
    }
}
