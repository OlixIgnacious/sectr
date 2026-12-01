import CoreServices
import Foundation

public struct FSEventBatch: Sendable {
    public let changedDirectoryPaths: Set<String>
    public let recursiveScanPaths: Set<String>
    public let requiresFullRescan: Bool
    public let latestEventID: UInt64

    public init(
        changedDirectoryPaths: Set<String>,
        recursiveScanPaths: Set<String>,
        requiresFullRescan: Bool,
        latestEventID: UInt64
    ) {
        self.changedDirectoryPaths = changedDirectoryPaths
        self.recursiveScanPaths = recursiveScanPaths
        self.requiresFullRescan = requiresFullRescan
        self.latestEventID = latestEventID
    }
}

/// Wraps CoreServices `FSEventStream` for live post-scan patching and historical `sinceWhen` replay.
public final class FSEventsWatcher: @unchecked Sendable {
    private let rootPath: String
    private let onBatch: @Sendable (FSEventBatch) -> Void
    private var streamRef: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.sectr.fsevents", qos: .utility)

    public init(rootPath: String, onBatch: @escaping @Sendable (FSEventBatch) -> Void) {
        self.rootPath = rootPath
        self.onBatch = onBatch
    }

    deinit {
        stop()
    }

    public func start(sinceEventID: UInt64 = UInt64(kFSEventStreamEventIdSinceNow)) {
        stop()

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPathsPtr, eventFlagsPtr, eventIdsPtr in
            guard let info else { return }
            let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let paths = unsafeBitCast(eventPathsPtr, to: NSArray.self) as? [String] else { return }

            var oneLevelDirs = Set<String>()
            var recursiveDirs = Set<String>()
            var needsFullRescan = false
            var maxEventID: UInt64 = 0

            for i in 0 ..< numEvents {
                let flags = eventFlagsPtr[i]
                let eventID = UInt64(eventIdsPtr[i])
                if eventID > maxEventID { maxEventID = eventID }

                if (flags & UInt32(kFSEventStreamEventFlagHistoryDone)) != 0 {
                    continue
                }
                if (flags & UInt32(kFSEventStreamEventFlagUserDropped)) != 0 ||
                    (flags & UInt32(kFSEventStreamEventFlagKernelDropped)) != 0 ||
                    (flags & UInt32(kFSEventStreamEventFlagEventIdsWrapped)) != 0 ||
                    (flags & UInt32(kFSEventStreamEventFlagRootChanged)) != 0 {
                    needsFullRescan = true
                    continue
                }

                let path = paths[i]
                if (flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs)) != 0 {
                    recursiveDirs.insert(path)
                } else {
                    oneLevelDirs.insert(path)
                }
            }

            if needsFullRescan || !oneLevelDirs.isEmpty || !recursiveDirs.isEmpty {
                watcher.onBatch(
                    FSEventBatch(
                        changedDirectoryPaths: oneLevelDirs,
                        recursiveScanPaths: recursiveDirs,
                        requiresFullRescan: needsFullRescan,
                        latestEventID: maxEventID
                    )
                )
            }
        }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let pathsToWatch = [rootPath] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(sinceEventID),
            0.35,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.streamRef = stream
    }

    public func stop() {
        guard let stream = streamRef else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        streamRef = nil
    }

    /// Synchronously replays historical FSEvents from `sinceEventID` until `kFSEventStreamEventFlagHistoryDone`
    /// for incremental background scans. Forces `requiresFullRescan = true` on history drops/wraps/root changes.
    public static func replayHistoricalEvents(
        rootPath: String,
        sinceEventID: UInt64,
        timeoutSeconds: TimeInterval = 5.0
    ) async -> FSEventBatch {
        await withCheckedContinuation { continuation in
            final class ReplayCollector: @unchecked Sendable {
                var oneLevel = Set<String>()
                var recursive = Set<String>()
                var needsFull = false
                var maxID: UInt64
                var done = false
                var stream: FSEventStreamRef?
                let continuation: CheckedContinuation<FSEventBatch, Never>
                let lock = NSLock()

                init(since: UInt64, continuation: CheckedContinuation<FSEventBatch, Never>) {
                    self.maxID = since
                    self.continuation = continuation
                }

                func finish() {
                    lock.lock()
                    guard !done else {
                        lock.unlock()
                        return
                    }
                    done = true
                    let s = stream
                    stream = nil
                    let result = FSEventBatch(
                        changedDirectoryPaths: oneLevel,
                        recursiveScanPaths: recursive,
                        requiresFullRescan: needsFull,
                        latestEventID: maxID
                    )
                    lock.unlock()

                    if let s {
                        FSEventStreamStop(s)
                        FSEventStreamInvalidate(s)
                        FSEventStreamRelease(s)
                    }
                    continuation.resume(returning: result)
                }
            }

            let collector = ReplayCollector(since: sinceEventID, continuation: continuation)
            let q = DispatchQueue(label: "com.sectr.fsevents.replay", qos: .utility)

            let callback: FSEventStreamCallback = { _, info, numEvents, pathsPtr, flagsPtr, idsPtr in
                guard let info else { return }
                let col = Unmanaged<ReplayCollector>.fromOpaque(info).takeUnretainedValue()
                let paths = (unsafeBitCast(pathsPtr, to: NSArray.self) as? [String]) ?? []

                var hitDone = false
                col.lock.lock()
                for i in 0 ..< numEvents {
                    let flags = flagsPtr[i]
                    let eid = UInt64(idsPtr[i])
                    if eid > col.maxID { col.maxID = eid }

                    if (flags & UInt32(kFSEventStreamEventFlagHistoryDone)) != 0 {
                        hitDone = true
                        continue
                    }
                    if (flags & UInt32(kFSEventStreamEventFlagUserDropped)) != 0 ||
                        (flags & UInt32(kFSEventStreamEventFlagKernelDropped)) != 0 ||
                        (flags & UInt32(kFSEventStreamEventFlagEventIdsWrapped)) != 0 ||
                        (flags & UInt32(kFSEventStreamEventFlagRootChanged)) != 0 {
                        col.needsFull = true
                        continue
                    }
                    guard i < paths.count else { continue }
                    if (flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs)) != 0 {
                        col.recursive.insert(paths[i])
                    } else {
                        col.oneLevel.insert(paths[i])
                    }
                }
                col.lock.unlock()

                if hitDone {
                    col.finish()
                }
            }

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(collector).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                [rootPath] as CFArray,
                FSEventStreamEventId(sinceEventID),
                0.05,
                flags
            ) else {
                continuation.resume(
                    returning: FSEventBatch(
                        changedDirectoryPaths: [],
                        recursiveScanPaths: [],
                        requiresFullRescan: true,
                        latestEventID: sinceEventID
                    )
                )
                return
            }

            collector.lock.lock()
            collector.stream = stream
            collector.lock.unlock()

            FSEventStreamSetDispatchQueue(stream, q)
            FSEventStreamStart(stream)

            q.asyncAfter(deadline: .now() + timeoutSeconds) {
                collector.finish()
            }
        }
    }
}
