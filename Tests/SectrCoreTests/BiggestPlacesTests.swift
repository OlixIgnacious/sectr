import Foundation
import Testing
@testable import SectrCore

@Suite("Biggest places: a flat cut across the disk")
struct BiggestPlacesTests {
    private func tree(_ items: [(pathSegments: [String], fileSize: UInt64)]) -> FileTree {
        let builder = FileTreeArenaBuilder(rootName: "Macintosh HD", initialNodeCapacity: 64)
        var childDirsByParent: [[String]: Set<String>] = [:]
        var filesByParent: [[String]: UInt64] = [:]
        for item in items {
            filesByParent[item.pathSegments, default: 0] &+= item.fileSize
            for i in 0 ..< item.pathSegments.count {
                childDirsByParent[Array(item.pathSegments[0 ..< i]), default: []].insert(item.pathSegments[i])
            }
        }
        var queue: [(segments: [String], nodeIdx: Int32)] = [([], 0)]
        var head = 0
        while head < queue.count {
            let (segs, nodeIdx) = queue[head]
            head += 1
            let subNames = Array(childDirsByParent[segs, default: []]).sorted()
            var entries: [PendingEntry] = []
            var bytes: [UInt8] = []
            for name in subNames {
                let utf8 = Array(name.utf8)
                entries.append(PendingEntry(nameStartInBatch: bytes.count, nameLength: UInt16(utf8.count), allocatedSize: 0,
                                            logicalSize: 0, modTime: 0, flags: [.isDirectory]))
                bytes.append(contentsOf: utf8)
            }
            if let fileSize = filesByParent[segs] {
                let utf8 = Array("blob.bin".utf8)
                entries.append(PendingEntry(nameStartInBatch: bytes.count, nameLength: UInt16(utf8.count), allocatedSize: fileSize,
                                            logicalSize: fileSize, modTime: 0, flags: []))
                bytes.append(contentsOf: utf8)
            }
            if !entries.isEmpty {
                let (_, created) = builder.appendDirectoryBatch(parentIdx: nodeIdx, entries: entries, batchNameBytes: bytes)
                for (i, name) in subNames.enumerated() { queue.append((segs + [name], created[i])) }
            }
        }
        let snapshot = builder.finalize(metadataBase: SnapshotMetadata(
            rootDisplayPath: "/", scanRootPath: "/", stripDisplayPrefix: nil, fdaGranted: true, isFullDataVolume: true)).snapshot
        return FileTree(snapshot: snapshot)
    }

    private func names(_ t: FileTree, _ refs: [NodeRef]) -> [String] { refs.map { t.name(of: $0) } }

    @Test("A wrapper that holds one big folder is opened, so the result isn't one repeated item")
    func opensWrappers() {
        let t = tree([
            (["Users", "sam", "Movies"], 100), (["Users", "sam", "Library"], 80), (["Users", "sam", "Documents"], 30),
            (["Users", "sam", "Music"], 20), (["Applications"], 60), (["System"], 40), (["opt"], 5),
        ])
        let picked = names(t, BiggestPlaces.pick(tree: t, count: 5))
        #expect(picked.first == "Movies", "\(picked)")
        #expect(!picked.contains("Users") && !picked.contains("sam"), "\(picked)")
        #expect(picked.count == 5)
    }

    @Test("Nothing overlaps: no item is inside another, and the list is biggest first")
    func flatAndSorted() {
        let t = tree([
            (["a", "b", "c"], 50), (["a", "b", "d"], 40), (["a", "e"], 30), (["f"], 20), (["g", "h"], 10), (["i"], 5), (["j"], 4),
        ])
        let refs = BiggestPlaces.pick(tree: t, count: 5)
        let sizes = refs.map { t.allocatedSize(of: $0) }
        #expect(sizes == sizes.sorted(by: >), "\(sizes)")
        for ref in refs {
            var p = t.parentRef(of: ref)
            while let up = p { #expect(!refs.contains(up), "\(t.name(of: ref)) sits inside \(t.name(of: up))"); p = t.parentRef(of: up) }
        }
    }

    @Test("A small tree returns what there is, and nothing for a count of zero")
    func small() {
        let t = tree([(["only"], 10)])
        #expect(BiggestPlaces.pick(tree: t, count: 5).count >= 1)
        #expect(BiggestPlaces.pick(tree: t, count: 0).isEmpty)
    }
}
