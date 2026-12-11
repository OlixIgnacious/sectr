import Foundation

/// Bitflags packed into `FileNode.flags` (2 bytes).
public struct NodeFlags: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let isDirectory      = NodeFlags(rawValue: 1 << 0)
    public static let isSymlink        = NodeFlags(rawValue: 1 << 1)
    public static let isHardLinkDup    = NodeFlags(rawValue: 1 << 2)
    public static let isDataless       = NodeFlags(rawValue: 1 << 3)
    public static let isDatalessDir    = NodeFlags(rawValue: 1 << 4)
    public static let isCompressed     = NodeFlags(rawValue: 1 << 5)
    public static let isInaccessible   = NodeFlags(rawValue: 1 << 6)
    public static let isHidden         = NodeFlags(rawValue: 1 << 7)
    public static let isVirtual        = NodeFlags(rawValue: 1 << 8)
    public static let isDevBloat       = NodeFlags(rawValue: 1 << 9)
    /// Another volume is mounted here; the scan keeps it as a 0-byte boundary and never descends.
    public static let isMountPoint     = NodeFlags(rawValue: 1 << 10)
}

/// Memory-packed 48-byte node stored contiguously in a `DiskSnapshot`.
/// Fields are ordered largest-first so natural alignment adds zero padding.
public struct FileNode: Sendable, Equatable {
    public var allocatedSize: UInt64
    public var logicalSize: UInt64
    public var parentIdx: Int32
    public var firstChildIdx: Int32
    public var childCount: Int32
    public var nameOffset: UInt32
    public var descendantCount: UInt32
    public var modTime: UInt32
    public var reserved: UInt32
    public var nameLength: UInt16
    public var flags: NodeFlags

    public init(
        allocatedSize: UInt64 = 0,
        logicalSize: UInt64 = 0,
        parentIdx: Int32 = -1,
        firstChildIdx: Int32 = -1,
        childCount: Int32 = 0,
        nameOffset: UInt32 = 0,
        descendantCount: UInt32 = 0,
        modTime: UInt32 = 0,
        reserved: UInt32 = 0,
        nameLength: UInt16 = 0,
        flags: NodeFlags = []
    ) {
        self.allocatedSize = allocatedSize
        self.logicalSize = logicalSize
        self.parentIdx = parentIdx
        self.firstChildIdx = firstChildIdx
        self.childCount = childCount
        self.nameOffset = nameOffset
        self.descendantCount = descendantCount
        self.modTime = modTime
        self.reserved = reserved
        self.nameLength = nameLength
        self.flags = flags
    }

    @inlinable public var isDirectory: Bool { flags.contains(.isDirectory) }
    @inlinable public var isSymlink: Bool { flags.contains(.isSymlink) }
    @inlinable public var isHardLinkDup: Bool { flags.contains(.isHardLinkDup) }
    @inlinable public var isDataless: Bool { flags.contains(.isDataless) }
    @inlinable public var isDatalessDir: Bool { flags.contains(.isDatalessDir) }
    @inlinable public var isCompressed: Bool { flags.contains(.isCompressed) }
    @inlinable public var isInaccessible: Bool { flags.contains(.isInaccessible) }
    @inlinable public var isHidden: Bool { flags.contains(.isHidden) }
    @inlinable public var isVirtual: Bool { flags.contains(.isVirtual) }
    @inlinable public var isDevBloat: Bool { flags.contains(.isDevBloat) }
}

/// Stable node reference across base arena, replacement sub-arenas, and compaction remapping.
public struct NodeRef: Hashable, Sendable, Codable {
    public let arenaID: UUID
    public let index: Int32

    public init(arenaID: UUID, index: Int32) {
        self.arenaID = arenaID
        self.index = index
    }
}

/// Device + inode pair used for deterministic hard-link deduplication.
public struct FileIdentity: Hashable, Sendable {
    public let devID: Int32
    public let fileID: UInt64

    public init(devID: Int32, fileID: UInt64) {
        self.devID = devID
        self.fileID = fileID
    }
}

/// Finder-matching decimal size formatting (`ByteCountFormatter` `.file` count style).
public enum SizeFormatter {
    public static func string(fromBytes bytes: UInt64) -> String {
        let clamped = bytes > UInt64(Int64.max) ? Int64.max : Int64(bytes)
        return ByteCountFormatter.string(fromByteCount: clamped, countStyle: .file)
    }

    public static func signedString(fromDelta delta: Int64) -> String {
        let absBytes = delta == Int64.min ? Int64.max : abs(delta)
        let formatted = ByteCountFormatter.string(fromByteCount: absBytes, countStyle: .file)
        if delta > 0 { return "+\(formatted)" }
        if delta < 0 { return "-\(formatted)" }
        return formatted
    }
}
