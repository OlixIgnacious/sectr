import AppKit
import Foundation

public struct TrashActionResult: Sendable {
    public let trashedURLs: [URL]
    public let failedPaths: [(path: String, error: String)]
    public let statfsDeltaBytes: Int64?
    public let localSnapshotCount: Int
    public let advisoryMessage: String

    public init(
        trashedURLs: [URL],
        failedPaths: [(path: String, error: String)],
        statfsDeltaBytes: Int64?,
        localSnapshotCount: Int,
        advisoryMessage: String
    ) {
        self.trashedURLs = trashedURLs
        self.failedPaths = failedPaths
        self.statfsDeltaBytes = statfsDeltaBytes
        self.localSnapshotCount = localSnapshotCount
        self.advisoryMessage = advisoryMessage
    }
}

public enum FileActions {
    /// Moves the specified local paths to the user's Trash via `NSWorkspace.shared.recycle`.
    /// Reminds the caller that Trash holds space until emptied (and local APFS snapshots may retain freed blocks).
    public static func moveToTrash(paths: [String]) async -> TrashActionResult {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        let beforeCap = VolumeTelemetry.statfsCapacity(path: "/")
        let snapshots = VolumeTelemetry.localSnapshotNames(mountPoint: "/")

        var trashed: [URL] = []
        var failed: [(String, String)] = []

        for url in urls {
            do {
                let recycledURL: URL = try await withCheckedThrowingContinuation { continuation in
                    NSWorkspace.shared.recycle([url]) { newURLs, error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let dest = newURLs[url] {
                            continuation.resume(returning: dest)
                        } else {
                            continuation.resume(returning: url)
                        }
                    }
                }
                trashed.append(recycledURL)
            } catch {
                failed.append((url.path, error.localizedDescription))
            }
        }

        let afterCap = VolumeTelemetry.statfsCapacity(path: "/")
        let delta: Int64? = if let beforeCap, let afterCap {
            Int64(clamping: afterCap.availableBytes) - Int64(clamping: beforeCap.availableBytes)
        } else {
            nil
        }

        var notes: [String] = [
            "Moved \(trashed.count) item(s) to Trash. Disk space is not freed until you empty the Trash."
        ]
        if !snapshots.isEmpty {
            notes.append(
                "\(snapshots.count) local Time Machine snapshot(s) are present; APFS snapshots retain deleted blocks until they expire, even after emptying Trash."
            )
        }

        return TrashActionResult(
            trashedURLs: trashed,
            failedPaths: failed,
            statfsDeltaBytes: delta,
            localSnapshotCount: snapshots.count,
            advisoryMessage: notes.joined(separator: " ")
        )
    }

    /// Evicts a downloaded iCloud Drive / File Provider local copy back to the cloud without deleting the remote file.
    public static func evictLocalCopy(path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.evictUbiquitousItem(at: url)
    }

    @MainActor
    public static func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @MainActor
    public static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @MainActor
    public static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
