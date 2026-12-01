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
    /// Moves the specified local paths to the user's Trash.
    /// Uses `FileManager.default.trashItem` directly (thread-safe, zero Finder AppleEvent dependency),
    /// falling back to `@MainActor NSWorkspace.shared.recycle` if Finder authorization is needed.
    public static func moveToTrash(paths: [String]) async -> TrashActionResult {
        let beforeCap = VolumeTelemetry.statfsCapacity(path: "/")
        let snapshots = VolumeTelemetry.localSnapshotNames(mountPoint: "/")

        var trashed: [URL] = []
        var failed: [(String, String)] = []

        for rawPath in paths {
            // Prefer canonical firmlinked user path (e.g. /Users/... instead of /System/Volumes/Data/Users/...)
            // when it resolves to the same item, falling back to rawPath if needed.
            let candidatePath: String
            if rawPath.hasPrefix("/System/Volumes/Data/") {
                let stripped = String(rawPath.dropFirst("/System/Volumes/Data".count))
                candidatePath = FileManager.default.fileExists(atPath: stripped) ? stripped : rawPath
            } else {
                candidatePath = rawPath
            }
            let url = URL(fileURLWithPath: candidatePath)

            do {
                let destURL: URL = try await Task.detached(priority: .userInitiated) {
                    var resulting: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                    return (resulting as URL?) ?? url
                }.value
                trashed.append(destURL)
            } catch {
                // Fallback to MainActor NSWorkspace.shared.recycle (can invoke Finder/auth UI for /Applications).
                do {
                    let recycledURL = try await recycleOnMainActor(url: url)
                    trashed.append(recycledURL)
                } catch let fallbackError {
                    failed.append((rawPath, fallbackError.localizedDescription))
                }
            }
        }

        let afterCap = VolumeTelemetry.statfsCapacity(path: "/")
        let delta: Int64? = if let beforeCap, let afterCap {
            Int64(clamping: afterCap.availableBytes) - Int64(clamping: beforeCap.availableBytes)
        } else {
            nil
        }

        var notes: [String] = []
        if !trashed.isEmpty {
            notes.append("Moved \(trashed.count) item(s) to Trash. Disk space is not freed until you empty the Trash.")
        }
        if !failed.isEmpty {
            let firstErr = failed[0].1
            notes.append("Could not move \(failed.count) item(s) to Trash: \(firstErr)")
        }
        if !trashed.isEmpty && !snapshots.isEmpty {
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

    @MainActor
    private static func recycleOnMainActor(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.recycle([url]) { newURLs, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: newURLs.values.first ?? url)
                }
            }
        }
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
