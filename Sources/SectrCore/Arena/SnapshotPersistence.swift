import Foundation

/// Binary persistence for `DiskSnapshot` supporting instant read-only `mmap` restoration on launch.
public enum SnapshotPersistence {
    public struct Manifest: Codable, Sendable, Equatable {
        public let formatVersion: Int
        public let arenaID: UUID
        public let nodeCount: Int
        public let nameByteCount: Int
        public let metadata: SnapshotMetadata
    }

    public enum PersistenceError: Error, Sendable {
        case unsupportedFormatVersion(Int)
        case sizeMismatch(expected: Int, actual: Int)
    }

    private static let currentFormatVersion = 1

    /// Writes `nodes.bin`, `names.bin`, and `manifest.json` atomically into `directoryURL`.
    public static func save(_ snapshot: DiskSnapshot, to directoryURL: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let nodesURL = directoryURL.appendingPathComponent("nodes.bin")
        let namesURL = directoryURL.appendingPathComponent("names.bin")
        let manifestURL = directoryURL.appendingPathComponent("manifest.json")

        try snapshot.nodes.withUnsafeBufferPointer { buf in
            if buf.count == 0 {
                try Data().write(to: nodesURL, options: .atomic)
            } else {
                let raw = UnsafeRawBufferPointer(buf)
                let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none)
                try data.write(to: nodesURL, options: .atomic)
            }
        }

        try snapshot.names.withUnsafeBufferPointer { buf in
            if buf.count == 0 {
                try Data().write(to: namesURL, options: .atomic)
            } else {
                let raw = UnsafeRawBufferPointer(buf)
                let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none)
                try data.write(to: namesURL, options: .atomic)
            }
        }

        let manifest = Manifest(
            formatVersion: currentFormatVersion,
            arenaID: snapshot.arenaID,
            nodeCount: snapshot.nodeCount,
            nameByteCount: snapshot.names.count,
            metadata: snapshot.metadata
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: manifestURL, options: .atomic)
    }

    /// Maps `nodes.bin` and `names.bin` read-only via `mmap` for instant launch restoration.
    public static func loadMapped(from directoryURL: URL) throws -> DiskSnapshot {
        let nodesURL = directoryURL.appendingPathComponent("nodes.bin")
        let namesURL = directoryURL.appendingPathComponent("names.bin")
        let manifestURL = directoryURL.appendingPathComponent("manifest.json")

        let manifestData = try Data(contentsOf: manifestURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(Manifest.self, from: manifestData)

        guard manifest.formatVersion == currentFormatVersion else {
            throw PersistenceError.unsupportedFormatVersion(manifest.formatVersion)
        }

        let nodesRegion = try MappedRegion(fileURL: nodesURL)
        let expectedNodeBytes = manifest.nodeCount * MemoryLayout<FileNode>.stride
        guard nodesRegion.byteCount == expectedNodeBytes else {
            throw PersistenceError.sizeMismatch(expected: expectedNodeBytes, actual: nodesRegion.byteCount)
        }

        let namesRegion = try MappedRegion(fileURL: namesURL)
        guard namesRegion.byteCount == manifest.nameByteCount else {
            throw PersistenceError.sizeMismatch(expected: manifest.nameByteCount, actual: namesRegion.byteCount)
        }

        return DiskSnapshot(
            arenaID: manifest.arenaID,
            nodes: .mapped(nodesRegion, count: manifest.nodeCount),
            names: .mapped(namesRegion, count: manifest.nameByteCount),
            metadata: manifest.metadata
        )
    }
}
