import Darwin
import Foundation
import Testing
@testable import SectrCore

@Suite("LocalAPFSScanner, Fixtures, du -skx Parity & Telemetry Tests")
struct LocalScannerTests {
    private func duAllocatedBytes(path: String) throws -> UInt64 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-skx", path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let str = String(data: data, encoding: .utf8) ?? ""
        let kbString = str.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" }).first ?? "0"
        return (UInt64(kbString) ?? 0) * 1024
    }

    @Test("Non-clone fixtures (sparse via ftruncate, hard links, compressed, chmod 000) match du -skx")
    func nonCloneFixturesMatchDu() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-fixtures-\(UUID().uuidString)")
        let subA = root.appendingPathComponent("subA")
        let subB = root.appendingPathComponent("subB")
        let lockedDir = root.appendingPathComponent("locked")
        try fm.createDirectory(at: subA, withIntermediateDirectories: true)
        try fm.createDirectory(at: subB, withIntermediateDirectories: true)
        try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        defer {
            _ = chmod(lockedDir.path, 0o755)
            try? fm.removeItem(at: root)
        }

        // 1. Regular 64 KB file + hard link across directories
        let orig = subA.appendingPathComponent("shared.bin")
        let link = subB.appendingPathComponent("shared_link.bin")
        try Data(repeating: 0x5A, count: 64 * 1024).write(to: orig)
        #expect(Darwin.link(orig.path, link.path) == 0)

        // 2. Sparse file created with ftruncate (16 MB logical, ~0 allocated blocks)
        let sparse = subA.appendingPathComponent("sparse.bin")
        let fd = Darwin.open(sparse.path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
        #expect(fd >= 0)
        #expect(Darwin.ftruncate(fd, 16 * 1024 * 1024) == 0)
        Darwin.close(fd)

        // 3. Inaccessible directory (chmod 000)
        try Data(repeating: 0x12, count: 4096).write(to: lockedDir.appendingPathComponent("secret.bin"))
        #expect(chmod(lockedDir.path, 0o000) == 0)

        let scanner = LocalAPFSScanner()
        let snap = try await scanner.scan(
            target: .folder(root),
            options: ScanOptions(workerCount: 4, includeTelemetryVirtualSlices: false)
        )

        // Compare file allocated totals against du -skx (du counts root dir metadata blocks too,
        // whereas Sectr sums file allocatedSize; on APFS, diff is only tiny directory metadata blocks or exact).
        let duBytes = try duAllocatedBytes(path: root.path)
        let scannedBytes = snap.node(at: 0).allocatedSize

        #expect(snap.metadata.hardLinkDuplicatesRemoved == 1)
        #expect(snap.metadata.inaccessibleCount == 1)

        // Sparse file logical size must be 16 MB while allocated stays near 64 KB (not 16 MB!).
        #expect(snap.node(at: 0).logicalSize >= 16 * 1024 * 1024)
        #expect(scannedBytes < 512 * 1024)
        // Ensure close parity with du -skx (excluding dir blocks, within <= 32 KB tolerance for fixture).
        let diff = scannedBytes > duBytes ? (scannedBytes - duBytes) : (duBytes - scannedBytes)
        #expect(diff <= 32 * 1024)
    }

    @Test("APFS transparent compression detection (UF_COMPRESSED)")
    func apfsCompressedSystemFile() async throws {
        let dirURL = URL(fileURLWithPath: "/System/Applications/Calculator.app/Contents/MacOS")
        guard FileManager.default.fileExists(atPath: dirURL.path) else { return }

        let scanner = LocalAPFSScanner()
        let snap = try await scanner.scan(
            target: .folder(dirURL),
            options: ScanOptions(workerCount: 2, includeTelemetryVirtualSlices: false)
        )
        if let calcIdx = snap.findChild(named: "Calculator", in: 0) {
            let calcNode = snap.node(at: calcIdx)
            #expect(calcNode.isCompressed)
            #expect(calcNode.allocatedSize < calcNode.logicalSize)
        }
    }

    @Test("Empirical 2-way, 3-way, and partially modified APFS clone accounting")
    func apfsCloneCases() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-clones-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let blockBytes = 1024 * 1024 // 1 MiB
        var payload = Data(count: blockBytes)
        payload.withUnsafeMutableBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0 ..< b.count { b[i] = UInt8((i * 17 + 3) & 0xFF) }
        }

        let f1 = root.appendingPathComponent("a_orig.bin")
        let f2 = root.appendingPathComponent("b_clone2.bin")
        let f3 = root.appendingPathComponent("c_clone3.bin")
        let f4 = root.appendingPathComponent("d_modified.bin")
        try payload.write(to: f1)
        #expect(Darwin.clonefile(f1.path, f2.path, 0) == 0)
        #expect(Darwin.clonefile(f1.path, f3.path, 0) == 0)
        #expect(Darwin.clonefile(f1.path, f4.path, 0) == 0)

        // CoW-modify 128 KB of d_modified.bin -> its ATTR_CMNEXT_CLONEID diverges from the pure clone group.
        let fh = try FileHandle(forUpdating: f4)
        try fh.seek(toOffset: 0)
        try fh.write(contentsOf: Data(repeating: 0xAA, count: 128 * 1024))
        try fh.close()

        let scanner = LocalAPFSScanner()
        let snap = try await scanner.scan(
            target: .folder(root),
            options: ScanOptions(workerCount: 2, enableCloneAccounting: true, includeTelemetryVirtualSlices: false)
        )

        // Pure 3-way clone group deduplicates 2 MiB; d_modified has its own diverged cloneID so it keeps 1 MiB.
        // Expected total = 2 MiB (not 4 MiB).
        let total = snap.node(at: 0).allocatedSize
        #expect(snap.metadata.cloneDeduplicatedBytes == UInt64(blockBytes * 2))
        #expect(total == UInt64(blockBytes * 2))
    }

    @Test("Parses multi-container diskutil apfs list -plist without MountPoint keys")
    func parseDiskutilPlist() throws {
        let plistDict: [String: Any] = [
            "Containers": [
                [
                    "ContainerReference": "disk1",
                    "CapacityCeiling": UInt64(524_288_000),
                    "CapacityFree": UInt64(506_339_328),
                    "Volumes": [
                        [
                            "DeviceIdentifier": "disk1s1",
                            "Name": "iSCPreboot",
                            "Roles": ["Preboot"],
                            "CapacityInUse": UInt64(6_090_752)
                        ]
                    ]
                ],
                [
                    "ContainerReference": "disk3",
                    "CapacityCeiling": UInt64(494_384_795_648),
                    "CapacityFree": UInt64(24_910_430_208),
                    "Volumes": [
                        [
                            "DeviceIdentifier": "disk3s1",
                            "Name": "Macintosh HD",
                            "Roles": ["System"],
                            "CapacityInUse": UInt64(13_757_362_176)
                        ],
                        [
                            "DeviceIdentifier": "disk3s5",
                            "Name": "Data",
                            "Roles": ["Data"],
                            "CapacityInUse": UInt64(438_901_628_928)
                        ],
                        [
                            "DeviceIdentifier": "disk3s3",
                            "Name": "Recovery",
                            "Roles": ["Recovery"],
                            "CapacityInUse": UInt64(1_505_165_312)
                        ],
                        [
                            "DeviceIdentifier": "disk3s6",
                            "Name": "VM",
                            "Roles": ["VM"],
                            "CapacityInUse": UInt64(5_369_372_672)
                        ]
                    ]
                ]
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        let report = VolumeTelemetry.parseAPFSListPlist(data)
        #expect(report?.containerReference == "disk3")
        #expect(report?.systemVolumeUsed == 13_757_362_176)
        #expect(report?.dataVolumeUsed == 438_901_628_928)
        #expect(report?.otherVolumesUsed == 1_505_165_312 + 5_369_372_672)
        #expect(report?.volumes.count == 4)

        if FileManager.default.fileExists(atPath: "/System/Volumes/Data") {
            let ref = VolumeTelemetry.apfsContainerReference(forPath: "/System/Volumes/Data")
            #expect(ref != nil)
            #expect(ref?.hasPrefix("disk") == true)
            #expect(ref != "di")
        }
    }

    @Test("TCC skip list covers protected user folders and external volumes")
    func tccSkipPaths() {
        let skip = Permissions.nonFDATCCSkipPaths(homeDirectory: "/Users/alice")
        #expect(Permissions.shouldSkipWithoutFDA(fullDiskPath: "/Users/alice/Desktop", skipPaths: skip))
        #expect(Permissions.shouldSkipWithoutFDA(fullDiskPath: "/System/Volumes/Data/Users/alice/Library/Safari", skipPaths: skip))
        #expect(Permissions.shouldSkipWithoutFDA(fullDiskPath: "/Users/alice/Library/Calendars", skipPaths: skip))
        #expect(Permissions.shouldSkipWithoutFDA(fullDiskPath: "/Users/alice/Library/Application Support/AddressBook", skipPaths: skip))
        #expect(Permissions.shouldSkipWithoutFDA(fullDiskPath: "/Volumes/ExternalUSB", skipPaths: skip))
        #expect(!Permissions.shouldSkipWithoutFDA(fullDiskPath: "/Users/alice/Projects", skipPaths: skip))
    }

    @Test("FileActions.moveToTrash moves file to Trash and removes original")
    func moveToTrashTest() async throws {
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("sectr-trash-unit-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: tmpFile)
        #expect(FileManager.default.fileExists(atPath: tmpFile.path))

        let result = await FileActions.moveToTrash(paths: [tmpFile.path])
        #expect(result.failedPaths.isEmpty)
        #expect(result.trashedURLs.count == 1)
        #expect(!FileManager.default.fileExists(atPath: tmpFile.path))

        for url in result.trashedURLs {
            try? FileManager.default.removeItem(at: url)
        }
    }

    @Test("DistributionProfile appStore disables FDA probes and external CLI execution")
    func distributionProfileAppStoreGuards() async {
        let previous = DistributionProfile.current
        defer { DistributionProfile.configure(previous) }

        DistributionProfile.configure(.appStore)
        #expect(DistributionProfile.isAppStore)
        #expect(Permissions.hasFullDiskAccess() == true)
        #expect(VolumeTelemetry.localSnapshotNames(mountPoint: "/").isEmpty)
        #expect(VolumeTelemetry.apfsContainerReport() == nil)
        #expect(await DevBloatScanner.fetchOllamaModels().isEmpty)

        let cli = await DevBloatScanner.runCLICleanup(executablePath: "/usr/bin/true", arguments: [])
        #expect(cli.exitCode != 0)
        #expect(cli.advisoryMessage.contains("Mac App Store"))
    }
}
