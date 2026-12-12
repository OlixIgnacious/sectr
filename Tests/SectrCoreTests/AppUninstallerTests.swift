import Foundation
import Testing
@testable import SectrCore

@Suite("App uninstaller: an app and only its own leftovers")
struct AppUninstallerTests {
    private func tree(_ dirs: [[String]], sizes: [[String]: UInt64] = [:]) -> FileTree {
        let builder = FileTreeArenaBuilder(rootName: "Macintosh HD", initialNodeCapacity: 64)
        var childDirsByParent: [[String]: Set<String>] = [:]
        var filesByParent: [[String]: UInt64] = [:]
        for path in dirs {
            filesByParent[path, default: 0] &+= sizes[path] ?? 1_000_000
            for i in 0 ..< path.count { childDirsByParent[Array(path[0 ..< i]), default: []].insert(path[i]) }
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
            if let size = filesByParent[segs] {
                let utf8 = Array("blob.bin".utf8)
                entries.append(PendingEntry(nameStartInBatch: bytes.count, nameLength: UInt16(utf8.count), allocatedSize: size,
                                            logicalSize: size, modTime: 0, flags: []))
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

    private let home = "/Users/sam"

    private func infoFor(_ ids: [String: String]) -> (String, NodeRef) -> AppBundleInfo {
        { path, _ in
            let file = (path as NSString).lastPathComponent
            return AppBundleInfo(bundleID: ids[file], version: "1.0", lastUsed: nil)
        }
    }

    @Test("It finds apps in /Applications, ~/Applications and one folder down, biggest first")
    func findsApps() {
        let t = tree([
            ["Applications", "Slack.app", "Contents"], ["Applications", "Adobe Suite", "Photoshop.app", "Contents"],
            ["Applications", "Utilities", "Notes.txt"], ["Users", "sam", "Applications", "Tool.app", "Contents"],
            ["Users", "sam", "Documents", "Fake.app", "Contents"],           // not an Applications folder
        ], sizes: [["Applications", "Slack.app", "Contents"]: 5_000_000, ["Applications", "Adobe Suite", "Photoshop.app", "Contents"]: 9_000_000])
        let apps = AppUninstaller.installedApps(tree: t, homeDirectory: home, bundleInfo: infoFor([:]))
        #expect(apps.map(\.name) == ["Photoshop", "Slack", "Tool"], "\(apps.map(\.name))")
    }

    @Test("Leftovers are the app's own: exact bundle-ID names, plus its name in a few places")
    func ownLeftovers() {
        let t = tree([
            ["Applications", "Slack.app", "Contents"],
            ["Users", "sam", "Library", "Application Support", "com.tinyspeck.slackmacgap"],
            ["Users", "sam", "Library", "Application Support", "Slack"],
            ["Users", "sam", "Library", "Caches", "com.tinyspeck.slackmacgap"],
            ["Users", "sam", "Library", "Containers", "com.tinyspeck.slackmacgap"],
            ["Users", "sam", "Library", "Group Containers", "BQR82RBBHL.com.tinyspeck.slackmacgap"],
            ["Users", "sam", "Library", "Preferences", "com.tinyspeck.slackmacgap.plist"],
            // Somebody else's, which must not be taken:
            ["Users", "sam", "Library", "Caches", "com.tinyspeck.slackmacgap2"],
            ["Users", "sam", "Library", "Application Support", "Slack Helper Tools"],
            ["Users", "sam", "Library", "Group Containers", "group.com.other.app"],
        ])
        let apps = AppUninstaller.installedApps(tree: t, homeDirectory: home,
                                                bundleInfo: infoFor(["Slack.app": "com.tinyspeck.slackmacgap"]))
        let paths = Set(apps.first?.leftovers.map { ($0.diskPath as NSString).lastPathComponent } ?? [])
        #expect(paths.contains("com.tinyspeck.slackmacgap"))
        #expect(paths.contains("Slack"))
        #expect(paths.contains("BQR82RBBHL.com.tinyspeck.slackmacgap"))
        #expect(paths.contains("com.tinyspeck.slackmacgap.plist"))
        #expect(!paths.contains("com.tinyspeck.slackmacgap2"))
        #expect(!paths.contains("Slack Helper Tools"))
        #expect(!paths.contains("group.com.other.app"))
        #expect(apps.first?.leftovers.count == 6, "\(paths)")
    }

    @Test("Chrome never takes Chrome Canary's files, and an odd identifier takes nothing")
    func exactNotPrefix() {
        let t = tree([
            ["Applications", "Google Chrome.app", "Contents"], ["Applications", "Google Chrome Canary.app", "Contents"],
            ["Users", "sam", "Library", "Preferences", "com.google.Chrome.plist"],
            ["Users", "sam", "Library", "Preferences", "com.google.Chrome.canary.plist"],
            ["Users", "sam", "Library", "HTTPStorages", "com.google.Chrome"],
            ["Users", "sam", "Library", "HTTPStorages", "com.google.Chrome.canary"],
            ["Users", "sam", "Library", "Group Containers", "EQHXZ8M8AV.com.google.Chrome"],
            ["Users", "sam", "Library", "Group Containers", "EQHXZ8M8AV.com.google.Chrome.canary"],
            ["Users", "sam", "Library", "Cookies", "com.google.Chrome.binarycookies"],   // the guard refuses cookies
        ])
        let apps = AppUninstaller.installedApps(tree: t, homeDirectory: home, bundleInfo: infoFor([
            "Google Chrome.app": "com.google.Chrome", "Google Chrome Canary.app": "com.google.Chrome.canary"]))
        let chrome = Set(apps.first { $0.name == "Google Chrome" }?.leftovers.map { ($0.diskPath as NSString).lastPathComponent } ?? [])
        #expect(chrome == ["com.google.Chrome.plist", "com.google.Chrome", "EQHXZ8M8AV.com.google.Chrome"], "\(chrome)")
        #expect(!AppUninstaller.isPlainBundleID("com.x/../etc"))
        #expect(!AppUninstaller.isPlainBundleID("a b"))
        #expect(AppUninstaller.isPlainBundleID("com.tinyspeck.slackmacgap"))
    }

    @Test("Without a bundle identifier only the name is used, and a short name is not used at all")
    func nameOnly() {
        let t = tree([
            ["Applications", "Figma.app", "Contents"], ["Applications", "Go.app", "Contents"],
            ["Users", "sam", "Library", "Application Support", "Figma"], ["Users", "sam", "Library", "Application Support", "Go"],
        ])
        let apps = AppUninstaller.installedApps(tree: t, homeDirectory: home, bundleInfo: infoFor([:]))
        #expect(apps.first { $0.name == "Figma" }?.leftovers.count == 1)
        #expect(apps.first { $0.name == "Go" }?.leftovers.isEmpty == true)
    }

    @Test("Saved data is counted apart from settings and caches, so a big virtual machine isn't hidden in a total")
    func dataBytes() {
        let t = tree([
            ["Applications", "VM.app", "Contents"],
            ["Users", "sam", "Library", "Containers", "com.example.vm"], ["Users", "sam", "Library", "Caches", "com.example.vm"],
        ], sizes: [["Users", "sam", "Library", "Containers", "com.example.vm"]: 7_000_000,
                   ["Users", "sam", "Library", "Caches", "com.example.vm"]: 3_000_000])
        let apps = AppUninstaller.installedApps(tree: t, homeDirectory: home, bundleInfo: infoFor(["VM.app": "com.example.vm"]))
        #expect(apps.first?.leftoverBytes == 10_000_000)
        #expect(apps.first?.dataBytes == 7_000_000)
    }

    @Test("Apple apps people install themselves can go; an empty leftover folder isn't listed")
    func realWorldFixes() {
        #expect(AppUninstaller.blockedReason(bundleID: "com.apple.TransporterApp", diskPath: "/Applications/Transporter.app", home: home) == nil)
        #expect(AppUninstaller.blockedReason(bundleID: "com.apple.configurator.ui", diskPath: "/Applications/Apple Configurator.app", home: home) == nil)
        let t = tree([["Applications", "Word.app", "Contents"], ["Users", "sam", "Library", "Application Scripts", "com.microsoft.Word"]],
                     sizes: [["Users", "sam", "Library", "Application Scripts", "com.microsoft.Word"]: 0])
        let apps = AppUninstaller.installedApps(tree: t, homeDirectory: home, bundleInfo: infoFor(["Word.app": "com.microsoft.Word"]))
        #expect(apps.first?.leftovers.isEmpty == true, "\(apps.first?.leftovers.map(\.diskPath) ?? [])")
    }

    @Test("macOS's own apps stay; Apple apps people install, and everyone else's, can go")
    func whatCanBeRemoved() {
        #expect(AppUninstaller.blockedReason(bundleID: "com.apple.Safari", diskPath: "/Applications/Safari.app", home: home) != nil)
        #expect(AppUninstaller.blockedReason(bundleID: "com.apple.dt.Xcode", diskPath: "/Applications/Xcode.app", home: home) == nil)
        #expect(AppUninstaller.blockedReason(bundleID: "com.tinyspeck.slackmacgap", diskPath: "/Applications/Slack.app", home: home) == nil)
        #expect(AppUninstaller.blockedReason(bundleID: "com.olixstudios.Sectr", diskPath: "/Applications/Sectr.app", home: home) != nil)
        #expect(AppUninstaller.blockedReason(bundleID: nil, diskPath: "/System/Applications/Mail.app", home: home) != nil)
    }
}
