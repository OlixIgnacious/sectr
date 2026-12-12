import Foundation
import Testing
@testable import SectrCore

/// The safe tags must hold on anyone's Mac, not only the one Sectr was built on: another account, another disk,
/// another set of developer tools. Nothing here names a real person or machine.
@Suite("Safe tags are universal")
struct UniversalSafetyTests {
    private func match(_ path: String, home: String = "/Users/sam", directory: Bool = true) -> KnownLocation? {
        KnownLocations.match(path: path, isDirectory: directory, homeDirectory: home, appName: { _ in nil })
    }

    // MARK: Whose home it is

    @Test("Another account's home folder gets the same answers as your own")
    func otherAccounts() {
        for home in ["/Users/riley", "/Volumes/Backup/Users/riley", "/Volumes/Work SSD/Users/sam"] {
            #expect(match(home + "/Library/Caches")?.verdict == .regenerates, "\(home)")
            #expect(match(home + "/Library/Caches/com.example.App")?.verdict == .regenerates, "\(home)")
            #expect(match(home + "/Library/Developer/Xcode/DerivedData")?.verdict == .regenerates, "\(home)")
            #expect(match(home + "/Library/Application Support")?.verdict == .keep, "\(home)")
            #expect(match(home + "/Documents")?.verdict == .keep, "\(home)")
        }
    }

    @Test("Another account's home itself is kept, and says whose it is")
    func otherHomeRoot() {
        let other = match("/Users/riley")
        #expect(other?.verdict == .keep)
        #expect(other?.note.contains("Another account") == true)
        #expect(match("/Users")?.verdict == .keep)
        // The shared folder isn't anyone's home.
        #expect(match("/Users/Shared")?.verdict == .reviewFirst)
    }

    @Test("A different home folder path (not /Users) still works")
    func customHome() {
        #expect(match("/home/sam/.npm", home: "/home/sam")?.verdict == .regenerates)
        #expect(match("/Users/sam/.npm", home: "/Users/sam")?.verdict == .regenerates)
    }

    // MARK: Places everyone has, developer or not

    @Test("Phone backups are checked first, installers and system caches regenerate")
    func everyonesPlaces() {
        #expect(match("/Users/sam/Library/Application Support/MobileSync/Backup")?.verdict == .reviewFirst)
        #expect(match("/Applications/Install macOS Sequoia.app")?.verdict == .regenerates)
        #expect(match("/Applications/Install macOS Sequoia.app/Contents")?.verdict != .regenerates)
        #expect(match("/Library/Caches")?.verdict == .regenerates)
        #expect(match("/Library/Updates")?.verdict == .keep)
        // An installed app is still reviewed, not called safe.
        #expect(match("/Applications/Safari.app")?.verdict == .reviewFirst)
    }

    @Test("A .dmg or .pkg folder is not treated as a single installer")
    func installerKinds() {
        #expect(match("/Users/sam/Downloads/Setup.dmg", directory: false)?.verdict == .reviewFirst)
        #expect(match("/Users/sam/Downloads/Setup.pkg", directory: false)?.verdict == .reviewFirst)
        #expect(match("/Users/sam/Projects/build.pkg", directory: true) == nil)
    }

    // MARK: Developer tools beyond one person's stack

    @Test("Common package caches regenerate, and Maven's repository is checked first")
    func toolCaches() {
        for rel in [".cache/go-build", "go/pkg/mod", "Library/Caches/Yarn", ".bun/install/cache", ".pub-cache",
                    ".nuget/packages", ".conda/pkgs", "Library/Caches/JetBrains"] {
            #expect(match("/Users/sam/" + rel)?.verdict == .regenerates, "\(rel)")
        }
        #expect(match("/Users/sam/.m2/repository")?.verdict == .reviewFirst)
    }

    // MARK: The Dev & AI Bloat scanner

    @Test("The scanner tags those caches on any account, and never tags a project's own files safe")
    func scannerRules() {
        let tree = FileTree(snapshot: makeTree([
            (["Users", "riley", "go", "pkg", "mod"], 40_000_000),
            (["Users", "riley", ".pub-cache"], 30_000_000),
            (["Users", "riley", ".nuget", "packages"], 20_000_000),
            (["Users", "riley", ".m2", "repository"], 15_000_000),
            (["Volumes", "Backup", "Users", "pat", "Library", "Caches", "JetBrains"], 12_000_000),
            // Look-alikes that must NOT be tagged:
            (["Users", "riley", "work", "go", "pkg"], 50_000_000),        // not the module cache
            (["Users", "riley", "work", "mod"], 50_000_000),              // just a folder called mod
            (["Users", "riley", "Documents", "target"], 50_000_000),      // no Cargo.toml next to it
        ]))
        let findings = DevBloatScanner.scan(tree: tree)
        let byRule = Dictionary(uniqueKeysWithValues: findings.map { ($0.ruleName, $0.safetyTier) })
        #expect(byRule["Go Module Cache"] == .safeCache)
        #expect(byRule["Dart & Flutter Package Cache"] == .safeCache)
        #expect(byRule[".NET NuGet Cache"] == .safeCache)
        #expect(byRule["JetBrains IDE Caches"] == .safeCache)
        #expect(byRule["Maven Local Repository"] == .caution)
        #expect(findings.count == 5, "only the five real caches: \(findings.map(\.ruleName))")
    }

    // MARK: Helper

    private func makeTree(_ directories: [(pathSegments: [String], fileSize: UInt64)]) -> DiskSnapshot {
        let builder = FileTreeArenaBuilder(rootName: "Macintosh HD", initialNodeCapacity: 64)
        var childDirsByParent: [[String]: Set<String>] = [:]
        var filesByParent: [[String]: UInt64] = [:]
        for item in directories {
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
        return builder.finalize(metadataBase: SnapshotMetadata(
            rootDisplayPath: "/", scanRootPath: "/System/Volumes/Data", stripDisplayPrefix: "/System/Volumes/Data",
            fdaGranted: true, isFullDataVolume: true)).snapshot
    }
}
