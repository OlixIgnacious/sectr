import Darwin
import Foundation

/// Lightweight `fstatfs`-based capacity telemetry (`< 1 ms`, safe for Menu Bar fast path).
public struct VolumeCapacity: Sendable, Equatable {
    public let totalBytes: UInt64
    public let freeBytes: UInt64
    public let availableBytes: UInt64

    public var usedBytes: UInt64 {
        totalBytes > availableBytes ? (totalBytes - availableBytes) : 0
    }

    public init(totalBytes: UInt64, freeBytes: UInt64, availableBytes: UInt64) {
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.availableBytes = availableBytes
    }
}

/// Container-level APFS summary parsed from `diskutil apfs list -plist`.
public struct APFSContainerReport: Sendable, Equatable {
    public struct VolumeInfo: Sendable, Equatable {
        public let deviceIdentifier: String
        public let name: String
        public let mountPoint: String?
        public let roles: [String]
        public let capacityInUse: UInt64
    }

    public let containerReference: String
    public let capacityCeiling: UInt64
    public let capacityUsed: UInt64
    public let volumes: [VolumeInfo]

    public var dataVolumeUsed: UInt64? {
        volumes.first(where: { $0.roles.contains("Data") || $0.mountPoint == "/System/Volumes/Data" })?.capacityInUse
    }

    public var systemVolumeUsed: UInt64? {
        volumes.first(where: { $0.roles.contains("System") || $0.mountPoint == "/" })?.capacityInUse
    }

    /// Sum of sibling container volumes (`VM`, `Preboot`, `Recovery`, `Update`, etc.) excluding `System` and `Data`.
    public var otherVolumesUsed: UInt64 {
        volumes
            .filter { !$0.roles.contains("System") && !$0.roles.contains("Data") }
            .reduce(0) { $0 &+ $1.capacityInUse }
    }
}

public enum VolumeTelemetry {
    /// Sub-millisecond `fstatfs` query for any mounted path.
    public static func statfsCapacity(path: String) -> VolumeCapacity? {
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = statfs()
        guard Darwin.fstatfs(fd, &st) == 0 else { return nil }
        let blockSize = UInt64(st.f_bsize)
        let total = UInt64(st.f_blocks) &* blockSize
        let free = UInt64(st.f_bfree) &* blockSize
        let avail = UInt64(st.f_bavail) &* blockSize
        return VolumeCapacity(totalBytes: total, freeBytes: free, availableBytes: avail)
    }

    /// Extracts the APFS container BSD name (e.g. `"disk3"` from `/dev/disk3s5`) in `< 0.1 ms` via `fstatfs`.
    public static func apfsContainerReference(forPath path: String) -> String? {
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = statfs()
        guard Darwin.fstatfs(fd, &st) == 0 else { return nil }

        let rawDevice = withUnsafePointer(to: &st.f_mntfromname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) {
                String(cString: $0)
            }
        }
        // Expected formats: "/dev/disk3s5" or "/dev/disk3s1s1"
        let bsd = rawDevice.hasPrefix("/dev/") ? String(rawDevice.dropFirst(5)) : rawDevice
        guard bsd.hasPrefix("disk") else { return nil }
        let afterDisk = bsd.dropFirst(4)
        guard let sIdx = afterDisk.firstIndex(of: "s") else {
            return nil
        }
        return "disk" + String(afterDisk[..<sIdx])
    }

    /// Queries macOS's heuristic important-usage key on demand (never run on the menu bar fast path).
    /// Returns an approximate purgeable byte count.
    public static func approximatePurgeableBytes(volumeURL: URL = URL(fileURLWithPath: "/")) -> UInt64? {
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]
        guard let values = try? volumeURL.resourceValues(forKeys: keys),
              let normalAvail = values.volumeAvailableCapacity,
              let importantAvail = values.volumeAvailableCapacityForImportantUsage,
              importantAvail > Int64(normalAvail) else {
            return nil
        }
        return UInt64(importantAvail - Int64(normalAvail))
    }

    /// Lists local APFS Time Machine snapshot names via `tmutil listlocalsnapshots /`.
    /// Note: `tmutil` provides names/dates only, not per-snapshot sizes. Skipped in App Store sandbox builds.
    public static func localSnapshotNames(mountPoint: String = "/") -> [String] {
        guard !DistributionProfile.isAppStore else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        process.arguments = ["listlocalsnapshots", mountPoint]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let output = String(data: data, encoding: .utf8) else {
                return []
            }
            return output
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.hasPrefix("com.apple.TimeMachine.") || $0.contains("snapshot") }
        } catch {
            return []
        }
    }

    /// Runs `diskutil apfs list -plist <container>` once per full scan to read mounted & unmounted APFS volume usage.
    /// Skipped in App Store sandbox builds to avoid restricted subprocess invocation.
    public static func apfsContainerReport(forDataMount dataMount: String = "/System/Volumes/Data") -> APFSContainerReport? {
        guard !DistributionProfile.isAppStore else { return nil }
        let containerRef = apfsContainerReference(forPath: dataMount)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        if let containerRef {
            process.arguments = ["apfs", "list", "-plist", containerRef]
        } else {
            process.arguments = ["apfs", "list", "-plist"]
        }

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return parseAPFSListPlist(data, targetContainerRef: containerRef, targetMountPoint: dataMount)
        } catch {
            return nil
        }
    }

    /// Pure parser for `diskutil apfs list -plist` output (exposed for unit testing).
    /// Note: `diskutil apfs list -plist` omits `MountPoint`, so matching uses `ContainerReference` and `Roles` (`System` + `Data`).
    public static func parseAPFSListPlist(
        _ data: Data,
        targetContainerRef: String? = nil,
        targetMountPoint: String = "/System/Volumes/Data"
    ) -> APFSContainerReport? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let containers = root["Containers"] as? [[String: Any]] else {
            return nil
        }

        for container in containers {
            guard let volumesRaw = container["Volumes"] as? [[String: Any]] else { continue }
            let containerRef = container["ContainerReference"] as? String ?? "disk"
            var volumes: [APFSContainerReport.VolumeInfo] = []
            var hasSystemRole = false
            var hasDataRole = false
            var hasTargetMount = false

            for vol in volumesRaw {
                let devID = vol["DeviceIdentifier"] as? String ?? ""
                let name = vol["Name"] as? String ?? "Untitled"
                let mountPoint = vol["MountPoint"] as? String
                let roles = vol["Roles"] as? [String] ?? []
                let used = (vol["CapacityInUse"] as? NSNumber)?.uint64Value ?? 0

                if roles.contains("System") { hasSystemRole = true }
                if roles.contains("Data") { hasDataRole = true }
                if mountPoint == targetMountPoint || (targetMountPoint == "/" && mountPoint == "/") {
                    hasTargetMount = true
                }
                volumes.append(
                    APFSContainerReport.VolumeInfo(
                        deviceIdentifier: devID,
                        name: name,
                        mountPoint: mountPoint,
                        roles: roles,
                        capacityInUse: used
                    )
                )
            }

            let matchesContainer = (targetContainerRef != nil && containerRef == targetContainerRef)
            let isBootVolumeGroup = (targetMountPoint == "/System/Volumes/Data" && hasSystemRole && hasDataRole)
            let isSingleContainer = (containers.count == 1)

            if matchesContainer || hasTargetMount || isBootVolumeGroup || isSingleContainer {
                let ceiling = (container["CapacityCeiling"] as? NSNumber)?.uint64Value ?? 0
                let free = (container["CapacityFree"] as? NSNumber)?.uint64Value ?? 0
                let used = ceiling > free ? (ceiling - free) : 0
                return APFSContainerReport(
                    containerReference: containerRef,
                    capacityCeiling: ceiling,
                    capacityUsed: used,
                    volumes: volumes
                )
            }
        }
        return nil
    }
}
