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

    @Test("Another account's home is recognised but never called safe to clear")
    func otherAccounts() {
        for home in ["/Users/riley", "/Volumes/Backup/Users/riley", "/Volumes/Work SSD/Users/sam"] {
            let caches = match(home + "/Library/Caches/com.example.App")
            #expect(caches?.verdict == .reviewFirst, "\(home)")
            #expect(caches?.note.contains("another account") == true, "\(home)")
            #expect(match(home + "/Library/Developer/Xcode/DerivedData")?.verdict == .reviewFirst, "\(home)")
            #expect(match(home + "/Library/Application Support")?.verdict == .keep, "\(home)")
            #expect(match(home + "/Documents")?.verdict == .keep, "\(home)")
        }
        // The notes don't speak as if the folder were the reader's own.
        let trash = match("/Users/riley/.Trash")
        #expect(trash?.note.contains("Your Trash") == false)
        #expect(trash?.verdict != .regenerates)
        // Your own home is unchanged.
        #expect(match("/Users/sam/Library/Caches/com.example.App")?.verdict == .regenerates)
    }

    @Test("Only real account homes count: Shared, hidden names, and a bare /Users/<disk>/Users")
    func homeRootEdges() {
        #expect(KnownLocations.accountHomeRoot(of: "/Users/riley/x/y") == "/Users/riley")
        #expect(KnownLocations.accountHomeRoot(of: "/Volumes/Backup/Users/riley/x") == "/Volumes/Backup/Users/riley")
        #expect(KnownLocations.accountHomeRoot(of: "/Users/Shared/x") == nil)
        #expect(KnownLocations.accountHomeRoot(of: "/Volumes/Backup/Users/Shared/x") == nil)
        #expect(KnownLocations.accountHomeRoot(of: "/Users/.localized") == nil)
        #expect(KnownLocations.accountHomeRoot(of: "/Users/Deleted Users/riley.dmg") == nil)
        #expect(KnownLocations.accountHomeRoot(of: "/Users") == nil)
        #expect(KnownLocations.accountHomeRoot(of: "/Volumes/Backup/Users") == nil)
        #expect(KnownLocations.accountHomeRoot(of: "/Volumes/Backup") == nil)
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

    @Test("Phone backups are kept (the Review List refuses them), installers and system caches regenerate")
    func everyonesPlaces() {
        #expect(match("/Users/sam/Library/Application Support/MobileSync/Backup")?.verdict == .keep)
        #expect(match("/Users/sam/Library/Application Support/MobileSync/Backup/00008101-001A2B3C4D5E6F")?.verdict == .keep)
        #expect(match("/Applications/Install macOS Sequoia.app")?.verdict == .regenerates)
        #expect(match("/Applications/Install macOS Sequoia.app/Contents")?.verdict != .regenerates)
        #expect(match("/Library/Caches")?.verdict == .regenerates)
        #expect(match("/Library/Updates")?.verdict == .keep)
        #expect(match("/Library/Logs")?.verdict == .keep)
        // An installed app is still reviewed, not called safe.
        #expect(match("/Applications/Safari.app")?.verdict == .reviewFirst)
    }

    @Test("A .dmg or .pkg folder is not treated as a single installer")
    func installerKinds() {
        #expect(match("/Users/sam/Downloads/Setup.dmg", directory: false)?.verdict == .reviewFirst)
        #expect(match("/Users/sam/Downloads/Setup.pkg", directory: false)?.verdict == .reviewFirst)
        #expect(match("/Users/sam/Projects/build.pkg", directory: true) == nil)
    }

    @Test("A deleted account's saved home is checked first, not mistaken for a live account")
    func deletedUsers() {
        for path in ["/Users/Deleted Users", "/Users/Deleted Users/riley.dmg"] {
            let found = match(path, directory: path.hasSuffix("Users"))
            #expect(found?.verdict == .reviewFirst, "\(path)")
            #expect(found?.note.contains("another account's folder") == false, "\(path)")
        }
        // The Review List still refuses it (another user's files), so this is explanation, not a way to delete.
        #expect(DeletionGuard.protectionReason(forPath: "/Users/Deleted Users/riley.dmg", homeDirectory: "/Users/sam") != nil)
    }

    @Test("Xcode's device logs, module cache and other-platform support files regenerate")
    func xcodeExtras() {
        for rel in ["Library/Developer/Xcode/iOS Device Logs", "Library/Developer/Xcode/DerivedData/ModuleCache.noindex",
                    "Library/Developer/Xcode/watchOS DeviceSupport", "Library/Developer/Xcode/tvOS DeviceSupport"] {
            #expect(match("/Users/sam/" + rel)?.verdict == .regenerates, "\(rel)")
        }
        // Archives still need a look: they hold the symbols for crash reports.
        #expect(match("/Users/sam/Library/Developer/Xcode/Archives")?.verdict == .reviewFirst)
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

    @Test("The scanner tags those caches under this account, and never tags a look-alike")
    func scannerRules() {
        let tree = FileTree(snapshot: makeTree([
            (["Users", "sam", "go", "pkg", "mod"], 40_000_000),
            (["Users", "sam", ".pub-cache"], 30_000_000),
            (["Users", "sam", ".nuget", "packages"], 20_000_000),
            (["Users", "sam", ".m2", "repository"], 15_000_000),
            (["Users", "sam", "Library", "Caches", "JetBrains"], 12_000_000),
            (["Users", "sam", "Library", "Caches", "deno"], 11_000_000),
            (["Users", "sam", ".bun", "install", "cache"], 10_000_000),
            (["Users", "sam", ".yarn", "berry", "cache"], 9_000_000),
            (["Volumes", "Backup", "Users", "pat", ".conda", "pkgs"], 8_000_000),
            // Look-alikes that must NOT be tagged:
            (["Users", "sam", "work", "go", "pkg", "mod"], 50_000_000),    // a project that contains go/pkg/mod
            (["Users", "sam", "work", "mod"], 50_000_000),                 // just a folder called mod
            (["Users", "sam", "Documents", "target"], 50_000_000),         // no Cargo.toml next to it
            (["opt", "miniconda3", "pkgs"], 50_000_000),                   // not inside a home folder
        ]))
        let findings = DevBloatScanner.scan(tree: tree, homeDirectory: "/Users/sam")
        let byRule = Dictionary(uniqueKeysWithValues: findings.map { ($0.ruleName, $0.safetyTier) })
        for rule in ["Go Module Cache", "Dart & Flutter Package Cache", ".NET NuGet Cache", "JetBrains IDE Caches",
                     "Deno Cache", "Bun Cache", "Yarn Cache", "Conda Package Cache"] {
            #expect(byRule[rule] == .safeCache, "\(rule)")
        }
        #expect(byRule["Maven Local Repository"] == .caution)
        #expect(findings.count == 9, "only the real caches: \(findings.map(\.diskPath))")
    }

    @Test("The scanner tags Xcode device logs and each platform's DeviceSupport items")
    func scannerXcode() {
        let tree = FileTree(snapshot: makeTree([
            (["Users", "sam", "Library", "Developer", "Xcode", "iOS Device Logs"], 20_000_000),
            (["Users", "sam", "Library", "Developer", "Xcode", "watchOS DeviceSupport", "10.2 (21S364)"], 18_000_000),
            (["Users", "sam", "Library", "Developer", "Xcode", "iOS DeviceSupport", "17.4 (21E213)"], 16_000_000),
            // Not Xcode's:
            (["Users", "sam", "work", "Library", "Developer", "Xcode", "iOS Device Logs"], 30_000_000),
        ]))
        let findings = DevBloatScanner.scan(tree: tree, homeDirectory: "/Users/sam")
        let rules = Dictionary(uniqueKeysWithValues: findings.map { ($0.ruleName, $0.safetyTier) })
        #expect(rules["iOS Device Logs"] == .safeCache)
        #expect(rules["watchOS DeviceSupport (10.2 (21S364))"] == .safeCache)
        #expect(rules["iOS DeviceSupport (17.4 (21E213))"] == .safeCache)
        #expect(findings.count == 3, "\(findings.map(\.displayPath))")
    }

    @Test("Another account's caches are left out: the Review List would refuse them")
    func scannerSkipsOtherAccounts() {
        let tree = FileTree(snapshot: makeTree([
            (["Users", "riley", "go", "pkg", "mod"], 40_000_000),
            (["Users", "riley", ".npm"], 30_000_000),
            (["Users", "sam", ".npm"], 20_000_000),
        ]))
        let findings = DevBloatScanner.scan(tree: tree, homeDirectory: "/Users/sam")
        #expect(findings.map(\.displayPath) == ["/Users/sam/.npm"], "\(findings.map(\.displayPath))")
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
