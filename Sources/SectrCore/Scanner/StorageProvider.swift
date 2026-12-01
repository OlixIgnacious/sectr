import Foundation
import Synchronization

public enum ScanTarget: Sendable, Hashable {
    /// Scans `/System/Volumes/Data` plus summarized SSV & hidden-space virtual slices.
    case macintoshHD
    /// Scans an arbitrary local directory path directly.
    case folder(URL)

    public var displayTitle: String {
        switch self {
        case .macintoshHD:
            return "Macintosh HD"
        case .folder(let url):
            return url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        }
    }
}

public enum ScanQoS: Sendable {
    case userInitiated
    case backgroundThrottled
}

public struct ScanOptions: Sendable {
    public var workerCount: Int
    public var skipTCCProtectedWhenNoFDA: Bool
    public var enableCloneAccounting: Bool
    public var includeTelemetryVirtualSlices: Bool
    public var qos: ScanQoS

    public init(
        workerCount: Int = 8,
        skipTCCProtectedWhenNoFDA: Bool = true,
        enableCloneAccounting: Bool = true,
        includeTelemetryVirtualSlices: Bool = true,
        qos: ScanQoS = .userInitiated
    ) {
        self.workerCount = max(1, workerCount)
        self.skipTCCProtectedWhenNoFDA = skipTCCProtectedWhenNoFDA
        self.enableCloneAccounting = enableCloneAccounting
        self.includeTelemetryVirtualSlices = includeTelemetryVirtualSlices
        self.qos = qos
    }
}

public struct ScanProgress: Sendable {
    public let filesScanned: Int
    public let directoriesScanned: Int
    public let bytesScanned: UInt64
    public let currentPath: String
    public let isBackgroundThrottled: Bool

    public init(
        filesScanned: Int,
        directoriesScanned: Int,
        bytesScanned: UInt64,
        currentPath: String,
        isBackgroundThrottled: Bool
    ) {
        self.filesScanned = filesScanned
        self.directoriesScanned = directoriesScanned
        self.bytesScanned = bytesScanned
        self.currentPath = currentPath
        self.isBackgroundThrottled = isBackgroundThrottled
    }
}

public final class ScanCancellationToken: @unchecked Sendable {
    private let cancelled = Mutex(false)

    public init() {}

    public var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    public func cancel() {
        cancelled.withLock { $0 = true }
    }
}

public enum StorageProviderError: Error, Sendable, LocalizedError {
    case cancelled
    case invalidRoot(String)
    case permissionDenied(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Scan was cancelled."
        case .invalidRoot(let path):
            return "Scan root does not exist or is not a directory: \(path)"
        case .permissionDenied(let path):
            return "Permission denied for scan root: \(path)"
        }
    }
}

public struct ProviderCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let supportsTrash = ProviderCapabilities(rawValue: 1 << 0)
    public static let supportsEviction = ProviderCapabilities(rawValue: 1 << 1)
    public static let supportsLiveCapacity = ProviderCapabilities(rawValue: 1 << 2)
}

public protocol StorageProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var capabilities: ProviderCapabilities { get }

    func scan(
        target: ScanTarget,
        options: ScanOptions,
        cancellation: ScanCancellationToken,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> DiskSnapshot
}
