import Foundation
import Testing
@testable import SectrCore

@Suite("Deletion guard, FSEvents exclusions and TCC preflight")
struct SafetyTests {
    let home = "/Users/demo"

    private func reason(_ path: String, own: [String] = []) -> String? {
        DeletionGuard.protectionReason(forPath: path, homeDirectory: home, ownDataDirectories: own)
    }

    @Test("System and macOS locations are never trashable")
    func blocksSystemLocations() {
        for path in [
            "/", "/System", "/System/Library/Fonts", "/System/Volumes/Data", "/usr", "/usr/bin/swift",
            "/bin", "/sbin/mount", "/private/var/db", "/etc/hosts", "/var/log", "/tmp", "/cores", "/dev",
            "/Library", "/Library/Application Support/com.apple.TCC", "/Library/Preferences",
            "/System/Volumes/Data/private/var/folders"
        ] {
            #expect(reason(path) != nil, "expected \(path) to be protected")
        }
    }

    @Test("Structural folders are protected but their contents are not")
    func structuralFoldersOnly() {
        for path in [
            "/Users", home, home + "/Library", home + "/Documents", home + "/Downloads", home + "/.Trash",
            home + "/Library/Caches", home + "/Library/Containers", home + "/Library/Application Support",
            "/Applications", "/Volumes", "/usr/local", "/Library/Caches", "/System/Volumes/Data" + home
        ] {
            #expect(reason(path) != nil, "expected \(path) to be protected")
        }
        for path in [
            home + "/Documents/old-project", home + "/Downloads/installer.dmg",
            home + "/Library/Caches/Homebrew", home + "/Library/Developer/Xcode/DerivedData",
            home + "/Library/Containers/com.docker.docker/Data", home + "/.npm", home + "/.cache/huggingface/hub/models--x",
            "/Applications/SomeApp.app", "/usr/local/lib/node_modules", "/Library/Caches/com.example",
            "/System/Volumes/Data" + home + "/Projects/app/node_modules"
        ] {
            #expect(reason(path) == nil, "expected \(path) to be allowed")
        }
    }

    @Test("Personal data stores, Sectr and Sectr's data are protected")
    func blocksPersonalDataAndSectr() {
        #expect(reason(home + "/Library/Keychains") != nil)
        #expect(reason(home + "/Library/Keychains/login.keychain-db") != nil)
        #expect(reason(home + "/Library/Mail/V10") != nil)
        #expect(reason(home + "/Library/Messages/chat.db") != nil)
        #expect(reason("/Applications/Sectr.app") != nil)
        let own = home + "/Library/Containers/com.olixstudios.Sectr/Data"
        #expect(reason(own + "/Library/Application Support/Sectr/LastSnapshot", own: [own]) != nil)
    }

    @Test("Parents of protected locations are protected")
    func blocksParents() {
        #expect(reason(home + "/../demo") != nil) // normalizes to the home folder
        #expect(reason(home + "/Library/Group Containers/group.com.apple.notes") != nil)
    }

    @Test("FSEvents exclusions match the folder, its contents and the Data-volume spelling")
    func fsEventExclusions() {
        let excluded = FSEventsWatcher.expandFirmlinkVariants([home + "/Library/Application Support/Sectr/"])
        #expect(FSEventsWatcher.isExcluded(home + "/Library/Application Support/Sectr", excluded: excluded))
        #expect(FSEventsWatcher.isExcluded(home + "/Library/Application Support/Sectr/LastSnapshot/", excluded: excluded))
        #expect(FSEventsWatcher.isExcluded("/System/Volumes/Data" + home + "/Library/Application Support/Sectr/x", excluded: excluded))
        #expect(!FSEventsWatcher.isExcluded(home + "/Library/Application Support/SectrOther", excluded: excluded))
        #expect(!FSEventsWatcher.isExcluded(home + "/Library/Application Support", excluded: excluded))
    }

    @Test("Preflight targets protected folders strictly inside the scan root")
    func preflightTargets() {
        let existing: Set<String> = [home + "/Desktop", home + "/Documents"]
        let targets = Permissions.tccPreflightTargets(
            scanRoot: home,
            homeDirectory: home,
            fileExists: { existing.contains($0) },
            listDirectory: { _ in [".DS_Store", "com.olixstudios.Sectr", "com.docker.docker"] },
            ownBundleIdentifier: "com.olixstudios.Sectr"
        )
        #expect(targets.map(\.label) == ["Desktop", "Documents", "other apps' data"])
        #expect(targets.last?.path == home + "/Library/Containers/com.docker.docker/Data")

        // Picking Documents itself in the Open panel is consent already: nothing to preflight.
        let none = Permissions.tccPreflightTargets(
            scanRoot: home + "/Documents",
            homeDirectory: home,
            fileExists: { _ in true },
            listDirectory: { _ in [] },
            ownBundleIdentifier: nil
        )
        #expect(none.isEmpty)
    }

    @Test("Other users' home folders are protected; /Users/Shared contents are not")
    func blocksOtherUsers() {
        #expect(reason("/Users/someoneelse") != nil)
        #expect(reason("/Users/someoneelse/Documents/x") != nil)
        #expect(reason("/Users/Shared") != nil)
        #expect(reason("/Users/Shared/Installers/old.dmg") == nil)
    }

    @Test("iCloud Drive and CloudStorage items are recognized as cloud-synced")
    func cloudSynced() {
        #expect(DeletionGuard.isCloudSynced(path: home + "/Library/Mobile Documents/com~apple~CloudDocs/a.pdf", homeDirectory: home))
        #expect(DeletionGuard.isCloudSynced(path: "/System/Volumes/Data" + home + "/Library/CloudStorage/GoogleDrive-x/My Drive/b", homeDirectory: home))
        #expect(!DeletionGuard.isCloudSynced(path: home + "/Library/CloudStorage", homeDirectory: home))
        #expect(!DeletionGuard.isCloudSynced(path: home + "/Documents/c", homeDirectory: home))
    }

    @Test("Put Back restores an item and never overwrites")
    func putBack() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-putback-\(UUID().uuidString)")
        let fakeTrash = root.appendingPathComponent("Trash")
        try fm.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let original = root.appendingPathComponent("project/node_modules")
        let trashed = fakeTrash.appendingPathComponent("node_modules")
        try fm.createDirectory(at: trashed, withIntermediateDirectories: true)

        let result = await FileActions.putBack([TrashedItem(originalPath: original.path, trashedURL: trashed)])
        #expect(result.restored == [original.path])
        #expect(fm.fileExists(atPath: original.path))
        #expect(!fm.fileExists(atPath: trashed.path))

        // Something already at the original path: refuse rather than overwrite.
        try fm.createDirectory(at: trashed, withIntermediateDirectories: true)
        let second = await FileActions.putBack([TrashedItem(originalPath: original.path, trashedURL: trashed)])
        #expect(second.restored.isEmpty)
        #expect(second.failed.count == 1)
    }
}

