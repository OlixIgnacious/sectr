import Foundation
import Testing
@testable import SectrCore

@Suite("Demo disk for screenshots")
struct DemoDiskTests {
    @Test("Builds a well-formed, realistic tree")
    func wellFormed() {
        let snapshot = DemoDisk.snapshot()
        expectWellFormed(snapshot)
        let tree = FileTree(snapshot: snapshot)
        let total = tree.allocatedSize(of: tree.rootRef)
        #expect(total > 300_000_000_000 && total < 400_000_000_000, "total \(total)")
        #expect(snapshot.nodeCount > 10_000, "\(snapshot.nodeCount) entries")
        #expect(tree.resolveRef(forDiskPath: "/System/Volumes/Data/Users/alex/.ollama/models") != nil)
        #expect(tree.displayPath(for: tree.resolveRef(forDiskPath: "/System/Volumes/Data/Users/alex")!) == "/Users/alex")
    }

    @Test("Is the same every time")
    func deterministic() {
        let a = FileTree(snapshot: DemoDisk.snapshot())
        let b = FileTree(snapshot: DemoDisk.snapshot())
        #expect(a.allocatedSize(of: a.rootRef) == b.allocatedSize(of: b.rootRef))
        #expect(a.nodeCount == b.nodeCount)
    }

    @Test("Grows over the four weeks, with some things shrinking")
    func history() {
        func size(_ week: Int, _ path: String) -> UInt64 {
            let tree = FileTree(snapshot: DemoDisk.snapshot(week: week))
            return tree.resolveRef(forDiskPath: "/System/Volumes/Data" + path).map { tree.allocatedSize(of: $0) } ?? 0
        }
        #expect(size(4, "/Users/alex") > size(0, "/Users/alex"))
        #expect(size(0, "/Users/alex/Movies/Iceland 2026.fcpbundle") == 0)
        #expect(size(4, "/Users/alex/Movies/Iceland 2026.fcpbundle") > 20_000_000_000)
        #expect(size(4, "/Users/alex/Library/Caches/com.spotify.client") < size(0, "/Users/alex/Library/Caches/com.spotify.client"))
    }

    @Test("Sectr's own Dev & AI Bloat rules find its caches")
    func bloat() {
        let findings = DevBloatScanner.scan(tree: FileTree(snapshot: DemoDisk.snapshot()), homeDirectory: DemoDisk.home)
        let rules = Set(findings.map(\.ruleName))
        let categories = Set(findings.map(\.category))
        #expect(categories == Set(BloatCategory.allCases), "categories: \(categories)")
        #expect(rules.contains("Ollama Local Models"), "rules: \(rules)")
        #expect(findings.contains { $0.displayPath.hasSuffix("/orbit-web/node_modules") })
        #expect(findings.contains { $0.displayPath.hasSuffix("/ml-notebooks/.venv") })
        #expect(findings.contains { $0.displayPath.hasSuffix("/ledger-cli/target") })
        #expect(findings.count >= 15, "\(findings.count) findings")
    }
}
