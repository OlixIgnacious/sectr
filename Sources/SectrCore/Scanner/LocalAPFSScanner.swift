import CoreServices
import Darwin
import Foundation
import Synchronization

/// High-speed local APFS scanner backed by Darwin's `getattrlistbulk()` on dedicated OS threads.
public final class LocalAPFSScanner: StorageProvider, @unchecked Sendable {
    public let id = "local-apfs"
    public let displayName = "Local Disk"
    public let capabilities: ProviderCapabilities = [.supportsTrash, .supportsEviction, .supportsLiveCapacity]

    /// 256 KB buffer per worker thread for batched kernel metadata reads.
    private static let bulkBufferSize = 256 * 1024

    public init() {}

    public func scan(
        target: ScanTarget,
        options: ScanOptions = ScanOptions(),
        cancellation: ScanCancellationToken = ScanCancellationToken(),
        progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> DiskSnapshot {
        let startTime = CFAbsoluteTimeGetCurrent()
        let fdaGranted = Permissions.hasFullDiskAccess()
        let currentFSEventID = UInt64(FSEventsGetCurrentEventId())

        let scanRootPath: String
        let rootDisplayPath: String
        let rootName: String
        let stripPrefix: String?
        let isFullDataVolume: Bool

        switch target {
        case .macintoshHD:
            if FileManager.default.fileExists(atPath: "/System/Volumes/Data") {
                scanRootPath = "/System/Volumes/Data"
                stripPrefix = "/System/Volumes/Data"
                isFullDataVolume = true
            } else {
                scanRootPath = "/"
                stripPrefix = nil
                isFullDataVolume = false
            }
            rootDisplayPath = "/"
            rootName = "Macintosh HD"
        case .folder(let url):
            let standardized = url.standardizedFileURL.path
            scanRootPath = standardized
            rootDisplayPath = standardized
            rootName = standardized == "/" ? "Macintosh HD" : (url.lastPathComponent.isEmpty ? standardized : url.lastPathComponent)
            stripPrefix = nil
            isFullDataVolume = false
        }

        // Verify root exists and is a readable directory before spawning workers.
        var rootStat = stat()
        guard Darwin.lstat(scanRootPath, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            throw StorageProviderError.invalidRoot(scanRootPath)
        }

        // Probe container telemetry concurrently while scanner worker threads traverse Data.
        let telemetryTask: Task<(report: APFSContainerReport?, snapshots: [String], dataCap: VolumeCapacity?), Never>? =
            isFullDataVolume ? Task.detached(priority: .utility) {
                let report = VolumeTelemetry.apfsContainerReport(forDataMount: scanRootPath)
                let snaps = VolumeTelemetry.localSnapshotNames(mountPoint: "/")
                let cap = VolumeTelemetry.statfsCapacity(path: scanRootPath)
                return (report, snaps, cap)
            } : nil

        let skipPaths = (!fdaGranted && options.skipTCCProtectedWhenNoFDA)
            ? Permissions.nonFDATCCSkipPaths()
            : []

        let builder = FileTreeArenaBuilder(rootName: rootName, initialNodeCapacity: isFullDataVolume ? 262_144 : 8192)
        let workQueue = WorkQueue(initialItem: (nodeIdx: 0, path: scanRootPath))
        let stats = ProgressTracker()

        // Run blocking syscalls on dedicated OS threads (never Swift's cooperative TaskGroup pool).
        let workerCount = options.workerCount
        let group = DispatchGroup()
        for workerIndex in 0 ..< workerCount {
            group.enter()
            let thread = Thread {
                Self.configureWorkerThreadPolicy(qos: options.qos)
                let buffer = UnsafeMutableRawPointer.allocate(
                    byteCount: Self.bulkBufferSize,
                    alignment: MemoryLayout<UInt64>.alignment
                )
                defer {
                    buffer.deallocate()
                    group.leave()
                }

                var localNameBytes: [UInt8] = []
                localNameBytes.reserveCapacity(32 * 1024)
                var localEntries: [PendingEntry] = []
                localEntries.reserveCapacity(1024)

                while !cancellation.isCancelled {
                    guard let work = workQueue.pop() else {
                        break
                    }
                    defer { workQueue.finishItem() }
                    if cancellation.isCancelled {
                        workQueue.cancel()
                        break
                    }

                    if !skipPaths.isEmpty &&
                        Permissions.shouldSkipWithoutFDA(fullDiskPath: work.path, skipPaths: skipPaths) {
                        builder.recordInaccessible(nodeIdx: work.nodeIdx, path: work.path)
                        continue
                    }

                    let outcome = Self.readDirectory(
                        path: work.path,
                        buffer: buffer,
                        bufferSize: Self.bulkBufferSize,
                        enableCloneAccounting: options.enableCloneAccounting,
                        outEntries: &localEntries,
                        outNameBytes: &localNameBytes
                    )

                    switch outcome {
                    case .success(let usedCloneAttrs):
                        _ = usedCloneAttrs
                        let (_, childDirs) = builder.appendDirectoryBatch(
                            parentIdx: work.nodeIdx,
                            entries: localEntries,
                            batchNameBytes: localNameBytes
                        )

                        // Collect subdirectories to enqueue (skipping dataless dirs and mount points).
                        if !childDirs.isEmpty {
                            var nextWork: [(Int32, String)] = []
                            nextWork.reserveCapacity(childDirs.count)

                            // Map childDirs back to their localEntries index using batch order.
                            // Since childDirs are pushed in entry order, scan localEntries once.
                            var dirCursor = 0
                            for entry in localEntries where entry.flags.contains(.isDirectory) && !entry.flags.contains(.isSymlink) {
                                let childIdx = childDirs[dirCursor]
                                dirCursor += 1

                                let nameSlice = localNameBytes[entry.nameStartInBatch ..< (entry.nameStartInBatch + Int(entry.nameLength))]
                                let childName = String(decoding: nameSlice, as: UTF8.self)
                                let childPath = work.path == "/" ? ("/" + childName) : (work.path + "/" + childName)

                                if entry.flags.contains(.isDatalessDir) {
                                    builder.recordDatalessDirectory(nodeIdx: childIdx)
                                    continue
                                }
                                if entry.isMountPoint {
                                    // Mount point: keep directory node as a 0-byte boundary marker, do not descend.
                                    continue
                                }

                                nextWork.append((childIdx, childPath))
                            }
                            if !nextWork.isEmpty {
                                workQueue.push(contentsOf: nextWork)
                            }
                        }

                        var batchBytes: UInt64 = 0
                        var fileCount = 0
                        for entry in localEntries where !entry.flags.contains(.isDirectory) {
                            batchBytes &+= entry.allocatedSize
                            fileCount += 1
                        }
                        let snap = stats.record(
                            files: fileCount,
                            dirs: 1,
                            bytes: batchBytes,
                            path: work.path
                        )
                        if snap.shouldEmit {
                            progress(
                                ScanProgress(
                                    filesScanned: snap.files,
                                    directoriesScanned: snap.dirs,
                                    bytesScanned: snap.bytes,
                                    currentPath: work.path,
                                    isBackgroundThrottled: options.qos == .backgroundThrottled
                                )
                            )
                        }

                    case .permissionDenied:
                        builder.recordInaccessible(nodeIdx: work.nodeIdx, path: work.path)

                    case .datalessDirectory:
                        builder.recordDatalessDirectory(nodeIdx: work.nodeIdx)

                    case .notFoundOrSkipped:
                        break
                    }
                }
            }
            thread.name = "com.sectr.scanner.\(workerIndex)"
            thread.qualityOfService = options.qos == .backgroundThrottled ? .background : .userInitiated
            thread.start()
        }

        await withCheckedContinuation { continuation in
            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                continuation.resume()
            }
        }

        if cancellation.isCancelled {
            telemetryTask?.cancel()
            throw StorageProviderError.cancelled
        }

        let telemetry = await telemetryTask?.value
        let containerReport = telemetry?.report
        let snapshotNames = telemetry?.snapshots ?? []
        let dataCapacity = telemetry?.dataCap

        let elapsed = CFAbsoluteTimeGetCurrent() - startTime
        let baseMetadata = SnapshotMetadata(
            rootDisplayPath: rootDisplayPath,
            scanRootPath: scanRootPath,
            stripDisplayPrefix: stripPrefix,
            timestamp: Date(),
            fdaGranted: fdaGranted,
            isFullDataVolume: isFullDataVolume,
            lastFSEventID: currentFSEventID,
            scanDurationSeconds: elapsed,
            localSnapshotCount: snapshotNames.count,
            approximatePurgeableBytes: nil
        )

        let finalized = builder.finalize(
            metadataBase: baseMetadata,
            enableCloneAccounting: options.enableCloneAccounting,
            virtualChildrenProvider: (isFullDataVolume && options.includeTelemetryVirtualSlices) ? { scannedDataBytes in
                var slices: [(name: String, allocated: UInt64, logical: UInt64)] = []
                if let report = containerReport {
                    if let ssvUsed = report.systemVolumeUsed, ssvUsed > 0 {
                        slices.append((name: "System (Sealed Volume)", allocated: ssvUsed, logical: ssvUsed))
                    }
                    let otherUsed = report.otherVolumesUsed
                    if otherUsed > 0 {
                        slices.append((name: "VM, Preboot & Recovery", allocated: otherUsed, logical: otherUsed))
                    }
                    let dataUsed = report.dataVolumeUsed ?? report.capacityUsed
                    let hidden = dataUsed > scannedDataBytes ? (dataUsed - scannedDataBytes) : 0
                    if hidden > 0 {
                        slices.append((name: "Snapshots, protected & unaccounted", allocated: hidden, logical: hidden))
                    }
                } else if let cap = dataCapacity {
                    // Fallback when diskutil telemetry is unavailable: statfs reports container-wide used bytes,
                    // never attribute the entire container used size as System volume.
                    let containerUsed = cap.usedBytes
                    let hidden = containerUsed > scannedDataBytes ? (containerUsed - scannedDataBytes) : 0
                    if hidden > 0 {
                        slices.append((name: "System, snapshots & unaccounted", allocated: hidden, logical: hidden))
                    }
                }
                return slices
            } : nil
        )

        return finalized.snapshot
    }

    /// Reads one directory level (non-recursive) for FSEvents directory-changed refreshes.
    public static func readSingleDirectory(
        path: String,
        enableCloneAccounting: Bool = true
    ) -> Result<(entries: [PendingEntry], nameBytes: [UInt8]), DirectoryReadError> {
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: bulkBufferSize,
            alignment: MemoryLayout<UInt64>.alignment
        )
        defer { buffer.deallocate() }

        var entries: [PendingEntry] = []
        var nameBytes: [UInt8] = []
        switch readDirectory(
            path: path,
            buffer: buffer,
            bufferSize: bulkBufferSize,
            enableCloneAccounting: enableCloneAccounting,
            outEntries: &entries,
            outNameBytes: &nameBytes
        ) {
        case .success:
            return .success((entries, nameBytes))
        case .permissionDenied:
            return .failure(.permissionDenied)
        case .datalessDirectory:
            return .failure(.datalessDirectory)
        case .notFoundOrSkipped:
            return .failure(.notFound)
        }
    }

    public enum DirectoryReadError: Error, Sendable {
        case permissionDenied
        case datalessDirectory
        case notFound
    }

    // MARK: - Low-Level Darwin Syscall Implementation

    private enum ReadOutcome {
        case success(usedCloneAttrs: Bool)
        case permissionDenied
        case datalessDirectory
        case notFoundOrSkipped
    }

    private static func configureWorkerThreadPolicy(qos: ScanQoS) {
        // Prevent opening or probing File Provider / iCloud Drive entries from triggering downloads.
        setiopolicy_np(
            Int32(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES),
            Int32(IOPOL_SCOPE_THREAD),
            Int32(IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        )
        if qos == .backgroundThrottled {
            setiopolicy_np(
                Int32(IOPOL_TYPE_DISK),
                Int32(IOPOL_SCOPE_THREAD),
                Int32(IOPOL_THROTTLE)
            )
        }
    }

    private static func readDirectory(
        path: String,
        buffer: UnsafeMutableRawPointer,
        bufferSize: Int,
        enableCloneAccounting: Bool,
        outEntries: inout [PendingEntry],
        outNameBytes: inout [UInt8]
    ) -> ReadOutcome {
        outEntries.removeAll(keepingCapacity: true)
        outNameBytes.removeAll(keepingCapacity: true)

        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == EACCES || err == EPERM {
                return .permissionDenied
            }
            if err == EDEADLK || err == ENODATA || err == ECANCELED || err == ENOTSUP {
                return .datalessDirectory
            }
            return .notFoundOrSkipped
        }
        defer { Darwin.close(fd) }

        var useExtended = enableCloneAccounting
        var attrList = makeAttrList(enableCloneAccounting: useExtended)
        var bulkOptions: UInt64 = useExtended ? UInt64(FSOPT_ATTR_CMN_EXTENDED) : 0

        while true {
            let count = getattrlistbulk(fd, &attrList, buffer, bufferSize, bulkOptions)
            if count < 0 {
                let err = errno
                if err == EINVAL && useExtended && outEntries.isEmpty {
                    // Volume (e.g. exFAT / SMB / non-APFS) may not support extended forkattrs; retry cleanly.
                    useExtended = false
                    attrList = makeAttrList(enableCloneAccounting: false)
                    bulkOptions = 0
                    continue
                }
                if err == EACCES || err == EPERM {
                    return .permissionDenied
                }
                if err == EDEADLK || err == ENODATA || err == ECANCELED {
                    return .datalessDirectory
                }
                return outEntries.isEmpty ? .notFoundOrSkipped : .success(usedCloneAttrs: useExtended)
            }
            if count == 0 {
                break
            }

            parseBulkBuffer(
                buffer: buffer,
                entryCount: Int(count),
                outEntries: &outEntries,
                outNameBytes: &outNameBytes
            )
        }

        return .success(usedCloneAttrs: useExtended)
    }

    private static func makeAttrList(enableCloneAccounting: Bool) -> attrlist {
        var list = attrlist()
        list.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        var common: UInt32 = 0
        common |= UInt32(ATTR_CMN_RETURNED_ATTRS)
        common |= UInt32(ATTR_CMN_ERROR)
        common |= UInt32(ATTR_CMN_NAME)
        common |= UInt32(ATTR_CMN_DEVID)
        common |= UInt32(ATTR_CMN_OBJTYPE)
        common |= UInt32(ATTR_CMN_MODTIME)
        common |= UInt32(ATTR_CMN_FLAGS)
        common |= UInt32(ATTR_CMN_FILEID)
        list.commonattr = common
        list.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        list.fileattr = UInt32(ATTR_FILE_LINKCOUNT) | UInt32(ATTR_FILE_ALLOCSIZE) | UInt32(ATTR_FILE_DATALENGTH)
        list.forkattr = enableCloneAccounting
            ? (UInt32(ATTR_CMNEXT_PRIVATESIZE) | UInt32(ATTR_CMNEXT_CLONEID))
            : 0
        return list
    }

    private static func parseBulkBuffer(
        buffer: UnsafeMutableRawPointer,
        entryCount: Int,
        outEntries: inout [PendingEntry],
        outNameBytes: inout [UInt8]
    ) {
        var entryOffset = 0
        for _ in 0 ..< entryCount {
            let entryBase = buffer.advanced(by: entryOffset)
            let recordLength = Int(entryBase.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            guard recordLength >= 4 else { break }
            defer { entryOffset += recordLength }

            var cursor = 4
            let returned = entryBase.loadUnaligned(fromByteOffset: cursor, as: attribute_set_t.self)
            cursor += MemoryLayout<attribute_set_t>.size

            if (returned.commonattr & UInt32(ATTR_CMN_ERROR)) != 0 {
                let entryErr = entryBase.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += 4
                if entryErr != 0 {
                    continue
                }
            }

            var namePtr: UnsafeRawPointer?
            var nameMaxBytes = 0
            if (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0 {
                let refAddr = entryBase.advanced(by: cursor)
                let dataOffset = Int(entryBase.loadUnaligned(fromByteOffset: cursor, as: Int32.self))
                let dataLength = Int(entryBase.loadUnaligned(fromByteOffset: cursor + 4, as: UInt32.self))
                cursor += 8
                if dataLength > 0 {
                    namePtr = UnsafeRawPointer(refAddr.advanced(by: dataOffset))
                    nameMaxBytes = dataLength
                }
            }

            var devID: Int32 = 0
            if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0 {
                devID = entryBase.loadUnaligned(fromByteOffset: cursor, as: Int32.self)
                cursor += 4
            }

            var objType: UInt32 = 0
            if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                objType = entryBase.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += 4
            }

            var modTimeSec: UInt32 = 0
            if (returned.commonattr & UInt32(ATTR_CMN_MODTIME)) != 0 {
                let tvSec = entryBase.loadUnaligned(fromByteOffset: cursor, as: Int.self)
                modTimeSec = tvSec > 0 ? UInt32(clamping: tvSec) : 0
                cursor += MemoryLayout<timespec>.size
            }

            var bsdFlags: UInt32 = 0
            if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0 {
                bsdFlags = entryBase.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += 4
            }

            var fileID: UInt64 = 0
            if (returned.commonattr & UInt32(ATTR_CMN_FILEID)) != 0 {
                fileID = entryBase.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)
                cursor += 8
            }

            var mountStatus: UInt32 = 0
            if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0 {
                mountStatus = entryBase.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += 4
            }

            var linkCount: UInt32 = 1
            if (returned.fileattr & UInt32(ATTR_FILE_LINKCOUNT)) != 0 {
                linkCount = entryBase.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += 4
            }

            var allocSize: UInt64 = 0
            if (returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE)) != 0 {
                let raw = entryBase.loadUnaligned(fromByteOffset: cursor, as: Int64.self)
                allocSize = raw > 0 ? UInt64(raw) : 0
                cursor += 8
            }

            var logicalSize: UInt64 = 0
            if (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0 {
                let raw = entryBase.loadUnaligned(fromByteOffset: cursor, as: Int64.self)
                logicalSize = raw > 0 ? UInt64(raw) : 0
                cursor += 8
            }

            var privateSize: UInt64?
            if (returned.forkattr & UInt32(ATTR_CMNEXT_PRIVATESIZE)) != 0 {
                let raw = entryBase.loadUnaligned(fromByteOffset: cursor, as: Int64.self)
                privateSize = raw >= 0 ? UInt64(raw) : 0
                cursor += 8
            }

            var cloneID: UInt64?
            if (returned.forkattr & UInt32(ATTR_CMNEXT_CLONEID)) != 0 {
                let raw = entryBase.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)
                cloneID = raw
                cursor += 8
            }

            guard let validNamePtr = namePtr, nameMaxBytes > 0 else { continue }
            let rawNameBuf = UnsafeBufferPointer(
                start: validNamePtr.assumingMemoryBound(to: UInt8.self),
                count: nameMaxBytes
            )
            // Trim trailing C NUL terminator.
            var actualLen = 0
            while actualLen < rawNameBuf.count && rawNameBuf[actualLen] != 0 {
                actualLen += 1
            }
            if actualLen == 0 { continue }
            // Safety check against '.' or '..'
            if actualLen == 1 && rawNameBuf[0] == 0x2E { continue }
            if actualLen == 2 && rawNameBuf[0] == 0x2E && rawNameBuf[1] == 0x2E { continue }

            let nameStartInBatch = outNameBytes.count
            outNameBytes.append(contentsOf: rawNameBuf[0 ..< actualLen])

            var flags = NodeFlags()
            let isDir = objType == VDIR.rawValue
            let isLink = objType == VLNK.rawValue
            if isDir { flags.insert(.isDirectory) }
            if isLink { flags.insert(.isSymlink) }
            if (bsdFlags & UInt32(SF_DATALESS)) != 0 {
                if isDir {
                    flags.insert(.isDatalessDir)
                } else {
                    flags.insert(.isDataless)
                }
            }
            if (bsdFlags & UInt32(UF_COMPRESSED)) != 0 { flags.insert(.isCompressed) }
            if (bsdFlags & UInt32(UF_HIDDEN)) != 0 || rawNameBuf[0] == 0x2E {
                flags.insert(.isHidden)
            }

            let isMountPoint = isDir && ((mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0)
            if isMountPoint { flags.insert(.isMountPoint) }

            let entry = PendingEntry(
                nameStartInBatch: nameStartInBatch,
                nameLength: UInt16(clamping: actualLen),
                allocatedSize: isDir ? 0 : allocSize,
                logicalSize: isDir ? 0 : logicalSize,
                modTime: modTimeSec,
                flags: flags,
                fileID: fileID,
                devID: devID,
                linkCount: linkCount,
                cloneID: cloneID,
                privateSize: privateSize,
                isMountPoint: isMountPoint
            )
            outEntries.append(entry)
        }
    }
}

/// Thread-safe LIFO work stack with condition-variable sleep/wakeup for dedicated scanner threads.
private final class WorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var stack: [(nodeIdx: Int32, path: String)] = []
    private var activeCount: Int = 0
    private var cancelled: Bool = false

    init(initialItem: (nodeIdx: Int32, path: String)) {
        stack.reserveCapacity(4096)
        stack.append(initialItem)
    }

    func pop() -> (nodeIdx: Int32, path: String)? {
        condition.lock()
        defer { condition.unlock() }

        while stack.isEmpty && !cancelled {
            if activeCount == 0 {
                condition.broadcast()
                return nil
            }
            condition.wait()
        }
        if cancelled {
            return nil
        }

        activeCount += 1
        return stack.removeLast()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.broadcast()
        condition.unlock()
    }

    func push(contentsOf items: [(Int32, String)]) {
        condition.lock()
        stack.append(contentsOf: items)
        condition.broadcast()
        condition.unlock()
    }

    func finishItem() {
        condition.lock()
        activeCount -= 1
        if stack.isEmpty && activeCount == 0 {
            condition.broadcast()
        }
        condition.unlock()
    }
}

private final class ProgressTracker: @unchecked Sendable {
    private struct Data {
        var files: Int = 0
        var dirs: Int = 0
        var bytes: UInt64 = 0
        var lastEmit: CFAbsoluteTime = 0
    }

    private let lock = Mutex(Data())

    func record(files: Int, dirs: Int, bytes: UInt64, path: String) -> (shouldEmit: Bool, files: Int, dirs: Int, bytes: UInt64) {
        lock.withLock { d in
            d.files += files
            d.dirs += dirs
            d.bytes &+= bytes
            let now = CFAbsoluteTimeGetCurrent()
            if now - d.lastEmit >= 0.08 { // ~12 Hz progress updates
                d.lastEmit = now
                return (true, d.files, d.dirs, d.bytes)
            }
            return (false, d.files, d.dirs, d.bytes)
        }
    }
}
