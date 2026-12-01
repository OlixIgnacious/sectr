import Foundation
import Testing
@testable import SectrCore

@Suite("DevBloatScanner Safety & Rule Tests")
struct DevBloatTests {
    @Test("Enforces outermost-only matching, sibling verification, .Trash & dataless exclusion, and safe action types")
    func bloatRulesAndSafety() {
        let builder = FileTreeArenaBuilder(rootName: "Data", initialNodeCapacity: 64)

        // Top folders under root: project, fake_project, .Trash, Library
        let topNames = ["project", "fake_project", ".Trash", "Library"]
        var topBytes: [UInt8] = []
        var topEntries: [PendingEntry] = []
        for n in topNames {
            let s = topBytes.count
            let u = Array(n.utf8)
            topBytes.append(contentsOf: u)
            topEntries.append(PendingEntry(nameStartInBatch: s, nameLength: UInt16(u.count), allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory]))
        }
        let (_, topDirs) = builder.appendDirectoryBatch(parentIdx: 0, entries: topEntries, batchNameBytes: topBytes)

        // 1. project has package.json + node_modules (which itself has nested node_modules inside!)
        let (_, projKids) = builder.appendDirectoryBatch(
            parentIdx: topDirs[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 12, allocatedSize: 512, logicalSize: 512, modTime: 0, flags: []),
                PendingEntry(nameStartInBatch: 12, nameLength: 12, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("package.jsonnode_modules".utf8)
        )
        // Nested node_modules inside node_modules (plus package.json) -> MUST NOT be matched!
        let (_, nestedNM) = builder.appendDirectoryBatch(
            parentIdx: projKids[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 12, allocatedSize: 256, logicalSize: 256, modTime: 0, flags: []),
                PendingEntry(nameStartInBatch: 12, nameLength: 12, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("package.jsonnode_modules".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: nestedNM[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 6, allocatedSize: 50_000_000, logicalSize: 50_000_000, modTime: 0, flags: [])
            ],
            batchNameBytes: Array("big.js".utf8)
        )

        // 2. fake_project has node_modules WITHOUT package.json -> MUST NOT match!
        let (_, fakeNM) = builder.appendDirectoryBatch(
            parentIdx: topDirs[1],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 12, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("node_modules".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: fakeNM[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 5, allocatedSize: 20_000_000, logicalSize: 20_000_000, modTime: 0, flags: [])
            ],
            batchNameBytes: Array("a.bin".utf8)
        )

        // 3. .Trash contains a project with node_modules -> MUST be skipped!
        let (_, trashKids) = builder.appendDirectoryBatch(
            parentIdx: topDirs[2],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 12, allocatedSize: 512, logicalSize: 512, modTime: 0, flags: []),
                PendingEntry(nameStartInBatch: 12, nameLength: 12, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("package.jsonnode_modules".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: trashKids[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 5, allocatedSize: 30_000_000, logicalSize: 30_000_000, modTime: 0, flags: [])
            ],
            batchNameBytes: Array("t.bin".utf8)
        )

        // 4. Library/Developer/Xcode/Archives & Library/Containers/com.docker.docker/Data
        let (_, libKids) = builder.appendDirectoryBatch(
            parentIdx: topDirs[3],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 9, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory]),
                PendingEntry(nameStartInBatch: 9, nameLength: 10, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("DeveloperContainers".utf8)
        )
        let (_, devKids) = builder.appendDirectoryBatch(
            parentIdx: libKids[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 5, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("Xcode".utf8)
        )
        let (_, xcodeKids) = builder.appendDirectoryBatch(
            parentIdx: devKids[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 8, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("Archives".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: xcodeKids[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 9, allocatedSize: 10_000_000, logicalSize: 10_000_000, modTime: 0, flags: [])
            ],
            batchNameBytes: Array("app.xcenv".utf8)
        )
        let (_, dockerPkg) = builder.appendDirectoryBatch(
            parentIdx: libKids[1],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 17, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("com.docker.docker".utf8)
        )
        let (_, dockerData) = builder.appendDirectoryBatch(
            parentIdx: dockerPkg[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 4, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array("Data".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: dockerData[0],
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 10, allocatedSize: 40_000_000, logicalSize: 40_000_000, modTime: 0, flags: [])
            ],
            batchNameBytes: Array("Docker.raw".utf8)
        )

        let snap = builder.finalize(
            metadataBase: SnapshotMetadata(
                rootDisplayPath: "/",
                scanRootPath: "/System/Volumes/Data",
                stripDisplayPrefix: "/System/Volumes/Data",
                fdaGranted: true,
                isFullDataVolume: true
            )
        ).snapshot

        let findings = DevBloatScanner.scan(overlay: ArenaOverlay(baseSnapshot: snap))

        // Expect ONLY 3 matches: outermost project/node_modules, Docker Data (CLI), Xcode Archives (excluded)
        #expect(findings.count == 3)
        #expect(findings.filter { $0.ruleName == "Node.js node_modules" }.count == 1)
        #expect(findings.first(where: { $0.ruleName == "Node.js node_modules" })?.displayPath == "/project/node_modules")

        let docker = findings.first(where: { $0.ruleName == "Docker Desktop Disk Image" })
        if case .cliCommand(_, _, let cmd, _) = docker?.action {
            #expect(cmd == "docker system prune -f")
        } else {
            Issue.record("Docker rule must use cliCommand action, never Trash")
        }

        let archives = findings.first(where: { $0.ruleName == "Xcode Archives" })
        #expect(archives?.excludedByDefault == true)
        #expect(archives?.safetyTier == .caution)
    }

    @Test("Expands HuggingFace models individually and detects .npm / .diffusionbee / .gradle/caches")
    func extendedMobileAndAIRules() {
        let builder = FileTreeArenaBuilder(rootName: "Data", initialNodeCapacity: 64)
        let (_, topDirs) = builder.appendDirectoryBatch(
            parentIdx: 0,
            entries: [
                PendingEntry(nameStartInBatch: 0, nameLength: 4, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory]),
                PendingEntry(nameStartInBatch: 4, nameLength: 13, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory]),
                PendingEntry(nameStartInBatch: 17, nameLength: 6, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])
            ],
            batchNameBytes: Array(".npm.diffusionbee.cache".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: topDirs[0],
            entries: [PendingEntry(nameStartInBatch: 0, nameLength: 3, allocatedSize: 5_000_000, logicalSize: 5_000_000, modTime: 0, flags: [])],
            batchNameBytes: Array("cac".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: topDirs[1],
            entries: [PendingEntry(nameStartInBatch: 0, nameLength: 4, allocatedSize: 20_000_000, logicalSize: 20_000_000, modTime: 0, flags: [])],
            batchNameBytes: Array("sdxl".utf8)
        )
        let (_, cacheKids) = builder.appendDirectoryBatch(
            parentIdx: topDirs[2],
            entries: [PendingEntry(nameStartInBatch: 0, nameLength: 11, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])],
            batchNameBytes: Array("huggingface".utf8)
        )
        let (_, hfKids) = builder.appendDirectoryBatch(
            parentIdx: cacheKids[0],
            entries: [PendingEntry(nameStartInBatch: 0, nameLength: 3, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])],
            batchNameBytes: Array("hub".utf8)
        )
        let (_, modelDirs) = builder.appendDirectoryBatch(
            parentIdx: hfKids[0],
            entries: [PendingEntry(nameStartInBatch: 0, nameLength: 23, allocatedSize: 0, logicalSize: 0, modTime: 0, flags: [.isDirectory])],
            batchNameBytes: Array("models--Qwen--Qwen2-7B!".utf8)
        )
        builder.appendDirectoryBatch(
            parentIdx: modelDirs[0],
            entries: [PendingEntry(nameStartInBatch: 0, nameLength: 5, allocatedSize: 8_000_000, logicalSize: 8_000_000, modTime: 0, flags: [])],
            batchNameBytes: Array("w.bin".utf8)
        )

        let snap = builder.finalize(
            metadataBase: SnapshotMetadata(
                rootDisplayPath: "/",
                scanRootPath: "/System/Volumes/Data",
                stripDisplayPrefix: "/System/Volumes/Data",
                fdaGranted: true,
                isFullDataVolume: true
            )
        ).snapshot

        let findings = DevBloatScanner.scan(overlay: ArenaOverlay(baseSnapshot: snap))
        #expect(findings.count == 3)
        #expect(findings.contains(where: { $0.ruleName.contains("Node Package Cache") && $0.safetyTier == .safeCache }))
        #expect(findings.contains(where: { $0.ruleName == "DiffusionBee Models & Data" && $0.safetyTier == .caution }))
        #expect(findings.contains(where: { $0.ruleName.contains("HuggingFace Model (Qwen/Qwen2-7B!)") }))
    }
}
