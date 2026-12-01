import Darwin
import Foundation
import SectrCore

@main
struct SectrBenchCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            printUsage()
            return
        }

        if args.contains("--probe-clones") {
            probeAPFSClones()
            return
        }

        var workers = 8
        var enableClones = true
        var target: ScanTarget?
        var searchQuery: String?
        var saveDir: String?
        var loadDir: String?
        var backgroundQoS = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--workers":
                if i + 1 < args.count, let val = Int(args[i + 1]) {
                    workers = val
                    i += 2
                    continue
                }
            case "--no-clones":
                enableClones = false
            case "--background":
                backgroundQoS = true
            case "--macintosh-hd":
                target = .macintoshHD
            case "--search":
                if i + 1 < args.count {
                    searchQuery = args[i + 1]
                    i += 2
                    continue
                }
            case "--save-snapshot":
                if i + 1 < args.count {
                    saveDir = args[i + 1]
                    i += 2
                    continue
                }
            case "--load-mmap":
                if i + 1 < args.count {
                    loadDir = args[i + 1]
                    i += 2
                    continue
                }
            default:
                if !arg.hasPrefix("-") && target == nil {
                    target = .folder(URL(fileURLWithPath: arg))
                }
            }
            i += 1
        }

        let snapshot: DiskSnapshot
        do {
            if let loadDir {
                let t0 = CFAbsoluteTimeGetCurrent()
                snapshot = try SnapshotPersistence.loadMapped(from: URL(fileURLWithPath: loadDir))
                let dt = CFAbsoluteTimeGetCurrent() - t0
                print(String(format: "Loaded mmap snapshot in %.3f ms", dt * 1000.0))
            } else {
                let resolvedTarget = target ?? .folder(URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
                let scanner = LocalAPFSScanner()
                let options = ScanOptions(
                    workerCount: workers,
                    skipTCCProtectedWhenNoFDA: true,
                    enableCloneAccounting: enableClones,
                    includeTelemetryVirtualSlices: true,
                    qos: backgroundQoS ? .backgroundThrottled : .userInitiated
                )
                snapshot = try await scanner.scan(target: resolvedTarget, options: options)
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            Foundation.exit(1)
        }

        printReport(snapshot: snapshot, workers: workers)

        if let saveDir {
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                try SnapshotPersistence.save(snapshot, to: URL(fileURLWithPath: saveDir))
                let dt = CFAbsoluteTimeGetCurrent() - t0
                print(String(format: "Saved binary snapshot to %@ in %.1f ms", saveDir, dt * 1000.0))
            } catch {
                fputs("Failed to save snapshot: \(error)\n", stderr)
            }
        }

        if let query = searchQuery {
            let t0 = CFAbsoluteTimeGetCurrent()
            let matches = ArenaSearch.searchSnapshot(query: query, in: snapshot, limit: 20)
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            print(String(format: "\nSearch '%@': %d top matches in %.2f ms", query, matches.count, dt))
            for m in matches {
                print("  \(SizeFormatter.string(fromBytes: m.allocatedSize))  \(m.displayPath)")
            }
        }
    }

    private static func printReport(snapshot: DiskSnapshot, workers: Int) {
        let root = snapshot.node(at: 0)
        var dirCount = 0
        var fileCount = 0
        snapshot.nodes.withUnsafeBufferPointer { buf in
            for i in 0 ..< buf.count {
                if buf[i].isVirtual { continue }
                if buf[i].isDirectory { dirCount += 1 } else { fileCount += 1 }
            }
        }

        let rssMB = Double(currentResidentMemoryBytes()) / (1024.0 * 1024.0)
        print("=== Sectr Scan Report ===")
        print("Root:                  \(snapshot.metadata.rootDisplayPath) (\(snapshot.metadata.scanRootPath))")
        print("Workers:               \(workers)")
        print(String(format: "Wall time:             %.3f s", snapshot.metadata.scanDurationSeconds))
        print(String(format: "Peak/Current RSS:      %.1f MB", rssMB))
        print("Nodes:                 \(snapshot.nodeCount) (\(dirCount) dirs, \(fileCount) files)")
        print("Name buffer:           \(SizeFormatter.string(fromBytes: UInt64(snapshot.names.count)))")
        print("Allocated total:       \(SizeFormatter.string(fromBytes: root.allocatedSize)) (\(root.allocatedSize) B)")
        print("Logical total:         \(SizeFormatter.string(fromBytes: root.logicalSize)) (\(root.logicalSize) B)")
        print("FDA granted:           \(snapshot.metadata.fdaGranted)")
        print("Inaccessible dirs:     \(snapshot.metadata.inaccessibleCount)")
        print("Dataless files/dirs:   \(snapshot.metadata.datalessFileCount) / \(snapshot.metadata.datalessDirCount)")
        print("Hard-link dups dedup:  \(snapshot.metadata.hardLinkDuplicatesRemoved)")
        print("Clone bytes dedup:     \(SizeFormatter.string(fromBytes: snapshot.metadata.cloneDeduplicatedBytes)) (active: \(snapshot.metadata.cloneAccountingActive))")
        print("Local snapshots:       \(snapshot.metadata.localSnapshotCount)")
        print("Last FSEvent ID:       \(snapshot.metadata.lastFSEventID)")
        print("\nTop children:")
        for idx in snapshot.childIndices(of: 0).prefix(10) {
            let child = snapshot.node(at: idx)
            let tag = child.isVirtual ? " [virtual]" : (child.isDirectory ? "/" : "")
            print("  \(SizeFormatter.string(fromBytes: child.allocatedSize).padding(toLength: 10, withPad: " ", startingAt: 0))  \(snapshot.name(at: idx))\(tag)")
        }
    }

    private static func currentResidentMemoryBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            return UInt64(info.phys_footprint)
        }
        return 0
    }

    private static func probeAPFSClones() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("sectr-clone-probe-\(UUID().uuidString)")
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let orig = tmp.appendingPathComponent("orig.bin")
        let clone1 = tmp.appendingPathComponent("clone1.bin")
        let clone2 = tmp.appendingPathComponent("clone2.bin")
        let modified = tmp.appendingPathComponent("modified.bin")

        // Write 1 MB random-ish blocks so APFS actually allocates extents
        var data = Data(count: 1024 * 1024)
        data.withUnsafeMutableBytes { ptr in
            let bytes = ptr.bindMemory(to: UInt8.self)
            for i in 0 ..< bytes.count {
                bytes[i] = UInt8((i * 31 + 7) & 0xFF)
            }
        }
        try? data.write(to: orig)
        Darwin.clonefile(orig.path, clone1.path, 0)
        Darwin.clonefile(orig.path, clone2.path, 0)
        Darwin.clonefile(orig.path, modified.path, 0)

        // Modify first 128 KB of `modified.bin` to trigger CoW extent divergence
        if let fh = FileHandle(forUpdatingAtPath: modified.path) {
            try? fh.seek(toOffset: 0)
            try? fh.write(contentsOf: Data(repeating: 0xAA, count: 128 * 1024))
            try? fh.close()
        }

        let res = LocalAPFSScanner.readSingleDirectory(path: tmp.path, enableCloneAccounting: true)
        switch res {
        case .success(let (entries, nameBytes)):
            print("=== Empirical APFS Clone Probe ===")
            for e in entries {
                let name = String(decoding: nameBytes[e.nameStartInBatch ..< (e.nameStartInBatch + Int(e.nameLength))], as: UTF8.self)
                print("  \(name.padding(toLength: 14, withPad: " ", startingAt: 0)) alloc=\(e.allocatedSize)  private=\(e.privateSize.map(String.init) ?? "nil")  cloneID=\(e.cloneID.map { String(format: "0x%llx", $0) } ?? "nil")")
            }
        case .failure(let err):
            print("Probe failed: \(err)")
        }
    }

    private static func printUsage() {
        print("""
        Usage: sectr-bench [path | --macintosh-hd] [options]
          --workers <N>         Worker threads (e.g. 4, 8, 16, 32). Default: 8
          --no-clones           Disable ATTR_CMNEXT_CLONEID / PRIVATESIZE attributes
          --background          Run with background throttled QoS
          --search <query>      Benchmark arena search after scan
          --save-snapshot <dir> Persist binary snapshot for mmap testing
          --load-mmap <dir>     Load persisted snapshot via mmap instead of scanning
          --probe-clones        Run empirical APFS clone attribute probe in temp dir
        """)
    }
}
