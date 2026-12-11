import Foundation
import Testing
@testable import SectrCore

/// Moves a real file to the real Trash and back, the way the app does it with live refresh off:
/// scan, trash, move the subtree in the tree, put back, move it back. Opt-in because it touches
/// the Trash of whoever runs it: `SECTR_E2E_TRASH=1 swift test --filter TrashEndToEnd`.
@Suite("Move to Trash and Put Back, end to end", .enabled(if: ProcessInfo.processInfo.environment["SECTR_E2E_TRASH"] != nil))
struct TrashEndToEndTests {
    @Test("The tree follows a real Trash and Put Back without any rescan")
    func trashAndPutBack() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-trash-e2e-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("project")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let big = folder.appendingPathComponent("big.bin")
        try Data(repeating: 0xA5, count: 6_000_000).write(to: big)
        try Data(repeating: 0x5A, count: 40_000).write(to: folder.appendingPathComponent("small.bin"))

        let scanned = try await LocalAPFSScanner().scan(
            target: .folder(root), options: ScanOptions(workerCount: 2, includeTelemetryVirtualSlices: false))
        let before = FileTree(snapshot: scanned)
        let bigPath = before.fullDiskPath(for: try #require(before.resolveRef(forDiskPath: big.resolvingSymlinksInPath().path)))
        let totalBefore = before.allocatedSize(of: before.rootRef)
        #expect(totalBefore >= 6_000_000)

        // Move to Trash, then update the tree as AppModel does: the Trash is outside this scan, so it drops out.
        let trashed = await FileActions.moveToTrash(paths: [bigPath])
        #expect(trashed.failedPaths.isEmpty)
        let item = try #require(trashed.trashedItems.first)
        #expect(!fm.fileExists(atPath: bigPath))
        let moves = trashed.trashedItems.map { (from: $0.originalPath, to: $0.trashedURL.path) }
        let afterTrash = SnapshotSplicer.apply(await TreeRefresher.moveEdits(in: scanned, moves: moves).edits, to: scanned)
        let trashedTree = FileTree(snapshot: afterTrash)
        #expect(trashedTree.resolveRef(forDiskPath: bigPath) == nil)
        #expect(trashedTree.allocatedSize(of: trashedTree.rootRef) < totalBefore - 5_000_000)

        // Put Back: the file returns on disk and in the tree, with its size.
        let back = await FileActions.putBack([item])
        #expect(back.failed.isEmpty)
        #expect(fm.fileExists(atPath: bigPath))
        let backMoves = back.restoredItems.map { (from: $0.trashedURL.path, to: $0.originalPath) }
        let restored = SnapshotSplicer.apply(await TreeRefresher.moveEdits(in: afterTrash, moves: backMoves).edits, to: afterTrash)
        let restoredTree = FileTree(snapshot: restored)
        let backRef = try #require(restoredTree.resolveRef(forDiskPath: bigPath))
        #expect(restoredTree.allocatedSize(of: backRef) >= 6_000_000)
        #expect(restoredTree.allocatedSize(of: restoredTree.rootRef) == totalBefore)
    }
}
