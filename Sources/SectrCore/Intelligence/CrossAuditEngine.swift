import CryptoKit
import Darwin
import Foundation

public enum CrossAuditMatchConfidence: String, Sendable, Equatable {
    case sha256Verified = "SHA-256 Verified"
    case md5Verified = "MD5 Verified"
    case nameAndSizeOnly = "Name + Size (no remote hash)"
}

public struct CrossLocationDuplicate: Identifiable, Sendable, Equatable {
    public var id: String { "\(localPath)->\(remoteDisplayPath)" }
    public let fileName: String
    public let sizeBytes: UInt64
    public let localRef: NodeRef
    public let localPath: String
    public let remoteSourceName: String
    public let remoteDisplayPath: String
    public let confidence: CrossAuditMatchConfidence
    public let isMirroredDriveCache: Bool
}

public struct LocalICloudGiant: Identifiable, Sendable, Equatable {
    public var id: String { diskPath }
    public let ref: NodeRef
    public let name: String
    public let displayPath: String
    public let diskPath: String
    public let allocatedSize: UInt64
}

public struct CrossAuditReport: Sendable, Equatable {
    public let duplicates: [CrossLocationDuplicate]
    public let iCloudLocalGiants: [LocalICloudGiant]
    public let minimumMatchBytes: UInt64
}

/// Audits local vs. cloud snapshots (`>= 50 MB` threshold) using remote hashes (`SHA-256` / `MD5` / single-part `ETag`)
/// and identifies large downloaded iCloud Drive files eligible for local eviction.
/// Always sets `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` on hashing threads to guarantee zero accidental downloads.
public enum CrossAuditEngine {
    public static let minimumAuditBytes: UInt64 = 50_000_000 // 50 MB (decimal)

    public static func audit(
        localSnapshot: DiskSnapshot,
        cloudSourceName: String,
        cloudSnapshot: DiskSnapshot,
        cloudChecksums: [NodeRef: CloudChecksum],
        minimumBytes: UInt64 = minimumAuditBytes
    ) async -> CrossAuditReport {
        await Task.detached(priority: .utility) {
            // Enforce zero-materialization policy on this hashing thread before touching any file descriptors.
            setiopolicy_np(
                Int32(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES),
                Int32(IOPOL_SCOPE_THREAD),
                Int32(IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
            )

            // 1. Collect downloaded local iCloud Drive giants & index local >= 50 MB files by size.
            var localGiants: [LocalICloudGiant] = []
            var localBySize: [UInt64: [(idx: Int32, name: String, path: String, displayPath: String)]] = [:]

            localSnapshot.nodes.withUnsafeBufferPointer { buf in
                for i in 1 ..< buf.count {
                    let node = buf[i]
                    if node.isDirectory || node.isVirtual || node.isDataless || node.isHardLinkDup {
                        continue
                    }
                    let idx = Int32(i)
                    let logical = node.logicalSize
                    let alloc = node.allocatedSize
                    guard max(logical, alloc) >= minimumBytes else { continue }

                    let diskPath = localSnapshot.fullDiskPath(for: idx)
                    let displayPath = localSnapshot.displayPath(for: idx)
                    let name = localSnapshot.name(at: idx)

                    if displayPath.contains("/Library/Mobile Documents/") && alloc >= minimumBytes {
                        localGiants.append(
                            LocalICloudGiant(
                                ref: NodeRef(arenaID: localSnapshot.arenaID, index: idx),
                                name: name,
                                displayPath: displayPath,
                                diskPath: diskPath,
                                allocatedSize: alloc
                            )
                        )
                    }

                    if logical >= minimumBytes {
                        localBySize[logical, default: []].append((idx, name, diskPath, displayPath))
                    }
                }
            }
            localGiants.sort { $0.allocatedSize > $1.allocatedSize }

            // 2. Scan cloud files >= 50 MB that have at least one size-matching local candidate.
            var duplicates: [CrossLocationDuplicate] = []
            var localHashCache: [String: (md5: String, sha256: String)] = [:]

            cloudSnapshot.nodes.withUnsafeBufferPointer { cBuf in
                for i in 1 ..< cBuf.count {
                    let cNode = cBuf[i]
                    if cNode.isDirectory || cNode.isVirtual { continue }
                    let size = cNode.logicalSize > 0 ? cNode.logicalSize : cNode.allocatedSize
                    guard size >= minimumBytes, let localCandidates = localBySize[size] else {
                        continue
                    }

                    let cIdx = Int32(i)
                    let cRef = NodeRef(arenaID: cloudSnapshot.arenaID, index: cIdx)
                    let cName = cloudSnapshot.name(at: cIdx)
                    let cPath = cloudSnapshot.displayPath(for: cIdx)
                    let checksum = cloudChecksums[cRef]

                    for local in localCandidates {
                        let isDriveDesktopMirror = local.displayPath.contains("/Library/CloudStorage/GoogleDrive-")

                        if let remoteSHA = checksum?.sha256Hex {
                            let hashes = localHashCache[local.path] ?? computeLocalHashes(path: local.path)
                            if let hashes {
                                localHashCache[local.path] = hashes
                                if hashes.sha256 == remoteSHA {
                                    duplicates.append(
                                        CrossLocationDuplicate(
                                            fileName: local.name,
                                            sizeBytes: size,
                                            localRef: NodeRef(arenaID: localSnapshot.arenaID, index: local.idx),
                                            localPath: local.displayPath,
                                            remoteSourceName: cloudSourceName,
                                            remoteDisplayPath: cPath,
                                            confidence: .sha256Verified,
                                            isMirroredDriveCache: isDriveDesktopMirror
                                        )
                                    )
                                }
                            }
                        } else if let remoteMD5 = checksum?.md5Hex {
                            let hashes = localHashCache[local.path] ?? computeLocalHashes(path: local.path)
                            if let hashes {
                                localHashCache[local.path] = hashes
                                if hashes.md5 == remoteMD5 {
                                    duplicates.append(
                                        CrossLocationDuplicate(
                                            fileName: local.name,
                                            sizeBytes: size,
                                            localRef: NodeRef(arenaID: localSnapshot.arenaID, index: local.idx),
                                            localPath: local.displayPath,
                                            remoteSourceName: cloudSourceName,
                                            remoteDisplayPath: cPath,
                                            confidence: .md5Verified,
                                            isMirroredDriveCache: isDriveDesktopMirror
                                        )
                                    )
                                }
                            }
                        } else if local.name.lowercased() == cName.lowercased() {
                            duplicates.append(
                                CrossLocationDuplicate(
                                    fileName: local.name,
                                    sizeBytes: size,
                                    localRef: NodeRef(arenaID: localSnapshot.arenaID, index: local.idx),
                                    localPath: local.displayPath,
                                    remoteSourceName: cloudSourceName,
                                    remoteDisplayPath: cPath,
                                    confidence: .nameAndSizeOnly,
                                    isMirroredDriveCache: isDriveDesktopMirror
                                )
                            )
                        }
                    }
                }
            }

            duplicates.sort { $0.sizeBytes > $1.sizeBytes }
            return CrossAuditReport(
                duplicates: duplicates,
                iCloudLocalGiants: localGiants,
                minimumMatchBytes: minimumBytes
            )
        }.value
    }

    /// Streams MD5 + SHA-256 over a local file without materializing dataless files.
    public static func computeLocalHashes(path: String) -> (md5: String, sha256: String)? {
        setiopolicy_np(
            Int32(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES),
            Int32(IOPOL_SCOPE_THREAD),
            Int32(IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        )

        var st = stat()
        guard Darwin.lstat(path, &st) == 0,
              (st.st_flags & UInt32(SF_DATALESS)) == 0 else {
            return nil
        }

        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var md5 = Insecure.MD5()
        var sha = SHA256()
        let bufSize = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buffer.deallocate() }

        while true {
            let n = Darwin.read(fd, buffer, bufSize)
            if n < 0 { return nil }
            if n == 0 { break }
            let raw = UnsafeRawBufferPointer(start: buffer, count: n)
            md5.update(bufferPointer: raw)
            sha.update(bufferPointer: raw)
        }

        let md5Hex = md5.finalize().map { String(format: "%02x", $0) }.joined()
        let shaHex = sha.finalize().map { String(format: "%02x", $0) }.joined()
        return (md5Hex, shaHex)
    }
}
