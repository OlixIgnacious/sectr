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
    /// Normalized folders whose events are dropped, e.g. Sectr's own snapshot and database folder.
    /// Without this, saving a snapshot inside the watched tree fires events that trigger a refresh,
    /// an idle compaction and another save: an endless rescan loop.
    private let excludedPaths: [String]

    public init(
        rootPath: String,
        excludedPaths: [String] = [],
        onBatch: @escaping @Sendable (FSEventBatch) -> Void
    ) {
        self.rootPath = rootPath
        self.excludedPaths = Self.expandFirmlinkVariants(excludedPaths)
        self.onBatch = onBatch
    }

    /// `true` when `path` is one of `excluded` or inside one of them.
    public static func isExcluded(_ path: String, excluded: [String]) -> Bool {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return excluded.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    /// Adds the `/System/Volumes/Data` spelling of each path (and strips it), since a whole-disk
    /// stream reports paths under the Data volume mount.
    static func expandFirmlinkVariants(_ paths: [String]) -> [String] {
        var out = Set<String>()
        for raw in paths {
            var p = raw
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            guard p.hasPrefix("/"), p != "/" else { continue }
            if p.hasPrefix("/System/Volumes/Data/") {
                out.insert(p)
                out.insert(String(p.dropFirst("/System/Volumes/Data".count)))
            } else {
                out.insert(p)
                out.insert("/System/Volumes/Data" + p)
            }
        }
        return out.sorted()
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
            var ignoredCount = 0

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
                if FSEventsWatcher.isExcluded(path, excluded: watcher.excludedPaths) {
                    ignoredCount += 1
                    continue
                }
                if (flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs)) != 0 {
                    recursiveDirs.insert(path)
                } else {
                    oneLevelDirs.insert(path)
                }
            }

            if ignoredCount > 0 {
                SectrLog.fsevents.debug("Ignored \(ignoredCount, privacy: .public) event(s) in Sectr's own folders")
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

        // The stream retains the watcher for as long as it exists, so a callback already queued
        // on `queue` can never run against a deallocated watcher. Call `stop()` to release it.
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<FSEventsWatcher>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<FSEventsWatcher>.fromOpaque(info).release()
            },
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
            5.0, // Coalesce for 5 s: a disk analyzer doesn't need sub-second updates, and it saves energy.
            flags
        ) else {
            return
        }

        // Let the kernel drop our own folders too (FSEvents accepts at most 8 exclusion paths).
        let kernelExclusions = Array(excludedPaths.filter { $0.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") }.prefix(8))
        if !kernelExclusions.isEmpty {
            _ = FSEventStreamSetExclusionPaths(stream, kernelExclusions as CFArray)
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.streamRef = stream
        SectrLog.fsevents.info("Watching \(self.rootPath, privacy: .public) since event \(sinceEventID, privacy: .public); excluding \(self.excludedPaths.count, privacy: .public) path(s): \(self.excludedPaths.joined(separator: ", "), privacy: .public)")
    }

    public func stop() {
        guard let stream = streamRef else { return }
        SectrLog.fsevents.info("Stopped watching \(self.rootPath, privacy: .public)")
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
        excludedPaths: [String] = [],
        timeoutSeconds: TimeInterval = 5.0
    ) async -> FSEventBatch {
        let excluded = expandFirmlinkVariants(excludedPaths)
        return await withCheckedContinuation { continuation in
            final class ReplayCollector: @unchecked Sendable {
                var oneLevel = Set<String>()
                var recursive = Set<String>()
                var needsFull = false
                var maxID: UInt64
                var done = false
                var stream: FSEventStreamRef?
                let continuation: CheckedContinuation<FSEventBatch, Never>
                let lock = NSLock()
                let excluded: [String]

                init(since: UInt64, excluded: [String], continuation: CheckedContinuation<FSEventBatch, Never>) {
                    self.maxID = since
                    self.excluded = excluded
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

            let collector = ReplayCollector(since: sinceEventID, excluded: excluded, continuation: continuation)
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
                    if FSEventsWatcher.isExcluded(paths[i], excluded: col.excluded) { continue }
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
                // Timed out before HistoryDone: the batch is incomplete, so the caller must not
                // treat it as the full history (that would silently drop the remaining events).
                collector.lock.lock()
                let finished = collector.done
                if !finished { collector.needsFull = true }
                collector.lock.unlock()
                if !finished {
                    SectrLog.fsevents.notice("History replay timed out after \(timeoutSeconds, privacy: .public) s; requesting a full rescan")
                }
                collector.finish()
            }
        }
    }
}
