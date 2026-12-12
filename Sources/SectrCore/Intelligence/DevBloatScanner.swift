import Foundation

public enum BloatCategory: String, CaseIterable, Sendable, Identifiable {
    case localAI = "Local AI & Models"
    case mobile = "Mobile (Xcode & Android)"
    case packageManagers = "Package Caches"
    case dependencies = "Project Dependencies"
    case containers = "Containers & VMs"

    public var id: String { rawValue }
}

public enum BloatSafetyTier: String, CaseIterable, Sendable {
    case safeCache = "Safe Cache"
    case projectArtifact = "Project Artifact"
    case caution = "Caution"
}

public enum BloatActionType: Sendable, Equatable {
    case trash
    case cliCommand(
        executablePath: String?,
        arguments: [String],
        displayCommand: String,
        warningNote: String
    )
    case revealOnly(warningNote: String)
}

public struct DevBloatFinding: Identifiable, Sendable, Equatable {
    public let id: String
    public let ref: NodeRef
    public let name: String
    public let displayPath: String
    public let diskPath: String
    public let allocatedSize: UInt64
    public let modTime: UInt32
    public let category: BloatCategory
    public let safetyTier: BloatSafetyTier
    public let ruleName: String
    public let action: BloatActionType
    public let excludedByDefault: Bool

    public init(
        ref: NodeRef,
        name: String,
        displayPath: String,
        diskPath: String,
        allocatedSize: UInt64,
        modTime: UInt32 = 0,
        category: BloatCategory,
        safetyTier: BloatSafetyTier,
        ruleName: String,
        action: BloatActionType,
        excludedByDefault: Bool = false
    ) {
        self.id = diskPath
        self.ref = ref
        self.name = name
        self.displayPath = displayPath
        self.diskPath = diskPath
        self.allocatedSize = allocatedSize
        self.modTime = modTime
        self.category = category
        self.safetyTier = safetyTier
        self.ruleName = ruleName
        self.action = action
        self.excludedByDefault = excludedByDefault
    }

    public var ageDays: Int? {
        guard modTime > 0 else { return nil }
        let now = Date().timeIntervalSince1970
        let diff = now - Double(modTime)
        guard diff >= 0 else { return 0 }
        return Int(diff / 86_400.0)
    }

    public var isStale30Days: Bool {
        (ageDays ?? 0) >= 30
    }

    public var formattedAge: String? {
        guard let days = ageDays else { return nil }
        if days == 0 { return "Today" }
        if days == 1 { return "1d ago" }
        if days < 30 { return "\(days)d ago" }
        let months = days / 30
        if months < 12 { return "\(months)mo idle" }
        let years = days / 365
        return "\(years)y idle"
    }
}

public struct OllamaModelEntry: Identifiable, Sendable, Equatable {
    public var id: String { name }
    public let name: String
    public let sizeLabel: String
}

public struct CLICleanupResult: Sendable {
    public let exitCode: Int32
    public let output: String
    public let statfsDeltaBytes: Int64?
    public let localSnapshotCount: Int
    public let advisoryMessage: String
}

/// Scans a `FileTree` for reclaimable developer & local AI artifacts using outermost-only matching,
/// `.Trash`/`SF_DATALESS` exclusion, sibling project verification, safety tiers, and explicit tool path resolution.
public enum DevBloatScanner {
    /// `homeDirectory` is the account Sectr runs as: caches inside it are tagged as usual, and findings the Review
    /// List would refuse to trash (another account's files, system locations) are left out, so the totals only
    /// count space that can actually be freed.
    public static func scan(
        tree: FileTree,
        minimumBytes: UInt64 = 1_000_000,
        homeDirectory: String = Permissions.realHomeDirectory()
    ) -> [DevBloatFinding] {
        var findings: [DevBloatFinding] = []
        var stack: [NodeRef] = [tree.rootRef]
        stack.reserveCapacity(1024)

        while let dirRef = stack.popLast() {
            let parentDisplayPath = tree.displayPath(for: dirRef)
            let children = tree.children(of: dirRef)
            guard !children.isEmpty else { continue }

            // Collect sibling names once for O(childCount) sibling checks (`package.json`, `Cargo.toml`, etc.).
            var siblingNames = Set<String>()
            siblingNames.reserveCapacity(children.count)
            for c in children {
                siblingNames.insert(tree.name(of: c))
            }

            for childRef in children {
                guard let node = tree.node(at: childRef),
                      node.isDirectory,
                      !node.isVirtual,
                      !node.isDataless,
                      !node.isDatalessDir,
                      !node.isInaccessible else {
                    continue
                }

                let name = tree.name(of: childRef)
                if name == ".Trash" { continue }

                let size = tree.allocatedSize(of: childRef)
                let displayPath = tree.displayPath(for: childRef)
                let diskPath = tree.fullDiskPath(for: childRef)

                if displayPath.contains("/.Trash/") || displayPath.hasSuffix("/.Trash") {
                    continue
                }

                // Per-item expansion inside container folders (DerivedData, HuggingFace hub, iOS DeviceSupport, Android AVDs)
                if let perItemMatch = matchChildInsideKnownContainer(
                    ref: childRef,
                    name: name,
                    parentDisplayPath: parentDisplayPath,
                    displayPath: displayPath,
                    diskPath: diskPath,
                    size: size,
                    modTime: node.modTime
                ) {
                    if size >= minimumBytes {
                        findings.append(perItemMatch)
                    }
                    continue
                }

                if let matched = matchDirectoryRule(
                    ref: childRef,
                    name: name,
                    displayPath: displayPath,
                    diskPath: diskPath,
                    size: size,
                    modTime: node.modTime,
                    siblingNames: siblingNames,
                    homeDirectory: homeDirectory
                ) {
                    if size >= minimumBytes || matched.excludedByDefault {
                        findings.append(matched)
                    }
                    // Outermost match only: do NOT descend into matched directory (prevents nested node_modules).
                    continue
                }

                stack.append(childRef)
            }
        }

        // Only the ones meant for the Trash: they are what "Stage All Safe Caches" tries to move.
        findings.removeAll {
            $0.action == .trash && DeletionGuard.protectionReason(forPath: $0.diskPath, homeDirectory: homeDirectory) != nil
        }
        findings.sort { lhs, rhs in
            if lhs.allocatedSize != rhs.allocatedSize {
                return lhs.allocatedSize > rhs.allocatedSize
            }
            return lhs.displayPath < rhs.displayPath
        }
        return findings
    }

    /// `path` ends with `suffix` and what comes before it is an account's home folder (this one, another
    /// account's, or one on another disk), so a project that merely contains `go/pkg/mod` is not taken for the cache.
    private static func isAtHome(_ path: String, suffix: String, home: String) -> Bool {
        guard path.hasSuffix(suffix) else { return false }
        let before = String(path.dropLast(suffix.count))
        return before == DeletionGuard.normalize(home) || KnownLocations.accountHomeRoot(of: before) == before
    }

    private static func matchChildInsideKnownContainer(
        ref: NodeRef,
        name: String,
        parentDisplayPath: String,
        displayPath: String,
        diskPath: String,
        size: UInt64,
        modTime: UInt32
    ) -> DevBloatFinding? {
        if parentDisplayPath.hasSuffix("/Library/Developer/Xcode/DerivedData") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .safeCache,
                ruleName: "Xcode DerivedData (\(name))",
                action: .trash
            )
        }
        for platform in ["iOS", "watchOS", "tvOS", "visionOS"]
        where parentDisplayPath.hasSuffix("/Library/Developer/Xcode/\(platform) DeviceSupport") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .safeCache,
                ruleName: "\(platform) DeviceSupport (\(name))",
                action: .trash
            )
        }
        if parentDisplayPath.hasSuffix("/.cache/huggingface/hub") && name.hasPrefix("models--") {
            let prettyModel = name.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
            return DevBloatFinding(
                ref: ref, name: String(prettyModel), displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .localAI, safetyTier: .caution,
                ruleName: "HuggingFace Model (\(prettyModel))",
                action: .trash
            )
        }
        if parentDisplayPath.hasSuffix("/.android/avd") && name.hasSuffix(".avd") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .caution,
                ruleName: "Android Emulator AVD (\(name))",
                action: .revealOnly(warningNote: "Android Virtual Device image; delete unused AVDs via Android Studio or Finder.")
            )
        }
        return nil
    }

    private static func matchDirectoryRule(
        ref: NodeRef,
        name: String,
        displayPath: String,
        diskPath: String,
        size: UInt64,
        modTime: UInt32,
        siblingNames: Set<String>,
        homeDirectory: String
    ) -> DevBloatFinding? {
        // 1. Sibling-verified project build/dependency folders
        if name == "node_modules" && siblingNames.contains("package.json") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .dependencies, safetyTier: .projectArtifact,
                ruleName: "Node.js node_modules",
                action: .trash
            )
        }
        if (name == ".next" || name == ".turbo") && siblingNames.contains("package.json") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .dependencies, safetyTier: .safeCache,
                ruleName: "JS Build Cache (\(name))",
                action: .trash
            )
        }
        if (name == ".venv" || name == "venv") &&
            (siblingNames.contains("pyproject.toml") ||
             siblingNames.contains("requirements.txt") ||
             siblingNames.contains("setup.py") ||
             siblingNames.contains("Pipfile")) {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .dependencies, safetyTier: .projectArtifact,
                ruleName: "Python VirtualEnv",
                action: .trash
            )
        }
        if name == "target" && siblingNames.contains("Cargo.toml") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .dependencies, safetyTier: .projectArtifact,
                ruleName: "Rust Cargo target",
                action: .trash
            )
        }

        // 2. Mobile (Xcode, Simulators, Android, Gradle, CocoaPods)
        if displayPath.hasSuffix("/Library/Developer/Xcode/Archives") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .caution,
                ruleName: "Xcode Archives",
                action: .revealOnly(warningNote: "Excluded by default: holds dSYMs required for crash symbolication."),
                excludedByDefault: true
            )
        }
        // Logs Xcode copied from connected devices: diagnostic only, copied again when a device reconnects.
        if isAtHome(displayPath, suffix: "/Library/Developer/Xcode/iOS Device Logs", home: homeDirectory) {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .safeCache,
                ruleName: "iOS Device Logs",
                action: .trash
            )
        }
        if displayPath.hasSuffix("/Library/Developer/CoreSimulator") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .caution,
                ruleName: "iOS/tvOS/watchOS Simulators",
                action: .cliCommand(
                    executablePath: "/usr/bin/xcrun",
                    arguments: ["simctl", "delete", "unavailable"],
                    displayCommand: "xcrun simctl delete unavailable",
                    warningNote: "Prunes unavailable simulators; check `xcrun simctl runtime list` for multi-GB runtimes."
                )
            )
        }
        if displayPath.hasSuffix("/.gradle/caches") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .safeCache,
                ruleName: "Gradle Build Caches",
                action: .trash
            )
        }
        if displayPath.hasSuffix("/.android/cache") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .safeCache,
                ruleName: "Android SDK Cache",
                action: .trash
            )
        }
        if displayPath.hasSuffix("/Library/Caches/CocoaPods") || displayPath.hasSuffix("/.cocoapods/repos") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .mobile, safetyTier: .safeCache,
                ruleName: "CocoaPods Cache",
                action: .trash
            )
        }

        // 3. Package Manager & Tool Caches
        if displayPath.hasSuffix("/Library/Caches/Homebrew") {
            let brewPath = resolveToolPath(candidates: ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"])
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .packageManagers, safetyTier: .safeCache,
                ruleName: "Homebrew Cache",
                action: .cliCommand(
                    executablePath: brewPath,
                    arguments: ["cleanup", "--prune=all"],
                    displayCommand: "brew cleanup --prune=all",
                    warningNote: "Runs Homebrew's built-in cleanup safely."
                )
            )
        }
        if displayPath.hasSuffix("/.npm") || displayPath.hasSuffix("/.pnpm-store") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .packageManagers, safetyTier: .safeCache,
                ruleName: "Node Package Cache (\(name))",
                action: .trash
            )
        }
        if displayPath.hasSuffix("/.cache/pip") || displayPath.hasSuffix("/Library/Caches/pip") || displayPath.hasSuffix("/.cache/uv") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .packageManagers, safetyTier: .safeCache,
                ruleName: "Python Package Cache (\(name))",
                action: .trash
            )
        }
        if displayPath.hasSuffix("/.cache/ms-playwright") || displayPath.hasSuffix("/Library/Caches/ms-playwright") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .packageManagers, safetyTier: .safeCache,
                ruleName: "Playwright Browser Binaries",
                action: .trash
            )
        }
        if displayPath.hasSuffix("/.cargo/registry/cache") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .packageManagers, safetyTier: .safeCache,
                ruleName: "Rust Cargo Registry Cache",
                action: .trash
            )
        }

        // More package-manager and tool caches. Each is a cache the tool refills on demand, found under any
        // account's home folder (the match is on the path's tail, not on whose Mac it is).
        let moreCaches: [(suffixes: [String], rule: String)] = [
            (["/go/pkg/mod"], "Go Module Cache"),
            (["/.cache/go-build", "/Library/Caches/go-build"], "Go Build Cache"),
            (["/Library/Caches/Yarn", "/.yarn/berry/cache"], "Yarn Cache"),
            (["/.bun/install/cache"], "Bun Cache"),
            (["/Library/Caches/deno"], "Deno Cache"),
            (["/.pub-cache"], "Dart & Flutter Package Cache"),
            (["/.nuget/packages"], ".NET NuGet Cache"),
            (["/.conda/pkgs", "/miniconda3/pkgs", "/anaconda3/pkgs", "/miniforge3/pkgs"], "Conda Package Cache"),
            (["/Library/Caches/JetBrains"], "JetBrains IDE Caches")
        ]
        for cache in moreCaches where cache.suffixes.contains(where: { isAtHome(displayPath, suffix: $0, home: homeDirectory) }) {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .packageManagers, safetyTier: .safeCache,
                ruleName: cache.rule,
                action: .trash
            )
        }
        // Maven's local repository also holds artifacts built with `mvn install` that exist nowhere else, so it is
        // a "check first", not a safe cache.
        if isAtHome(displayPath, suffix: "/.m2/repository", home: homeDirectory) {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .packageManagers, safetyTier: .caution,
                ruleName: "Maven Local Repository",
                action: .trash
            )
        }

        // 4. Containers
        if displayPath.hasSuffix("/Library/Containers/com.docker.docker/Data") {
            let dockerPath = resolveToolPath(candidates: [
                "/usr/local/bin/docker",
                "/opt/homebrew/bin/docker",
                "/Applications/Docker.app/Contents/Resources/bin/docker"
            ])
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .containers, safetyTier: .caution,
                ruleName: "Docker Desktop Disk Image",
                action: .cliCommand(
                    executablePath: dockerPath,
                    arguments: ["system", "prune", "-f"],
                    displayCommand: "docker system prune -f",
                    warningNote: "Requires Docker Desktop running; trashing Data destroys all images/volumes."
                )
            )
        }

        // 5. Local AI / LLM / Diffusion Weights
        if displayPath.hasSuffix("/.ollama/models") {
            let ollamaPath = resolveToolPath(candidates: [
                "/usr/local/bin/ollama",
                "/opt/homebrew/bin/ollama",
                "/Applications/Ollama.app/Contents/Resources/ollama"
            ])
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .localAI, safetyTier: .caution,
                ruleName: "Ollama Local Models",
                action: .cliCommand(
                    executablePath: ollamaPath,
                    arguments: ["list"],
                    displayCommand: "ollama list && ollama rm <model>",
                    warningNote: "Blobs are shared across models; delete specific models using `ollama rm`."
                )
            )
        }
        if displayPath.hasSuffix("/.lmstudio/models") || displayPath.hasSuffix("/.diffusionbee") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                category: .localAI, safetyTier: .caution,
                ruleName: name == ".diffusionbee" ? "DiffusionBee Models & Data" : "LM Studio Models",
                action: .revealOnly(warningNote: "Review and delete individual model weights selectively in Finder.")
            )
        }
        if displayPath.hasSuffix("/.cache/torch") || displayPath.hasSuffix("/.insightface") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, modTime: modTime,
                // Caution, not Safe Cache: deleting these means re-downloading gigabytes of model
                // weights, so they must never be swept up by "Stage All Safe Caches".
                category: .localAI, safetyTier: .caution,
                ruleName: "ML Model Weights Cache (\(name))",
                action: .trash
            )
        }

        return nil
    }

    /// Queries `ollama list` if installed so users can remove individual models cleanly.
    public static func fetchOllamaModels() async -> [OllamaModelEntry] {
        guard !DistributionProfile.isAppStore else { return [] }
        guard let ollamaPath = resolveToolPath(candidates: [
            "/usr/local/bin/ollama",
            "/opt/homebrew/bin/ollama",
            "/Applications/Ollama.app/Contents/Resources/ollama"
        ]) else {
            return []
        }

        return await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ollamaPath)
            process.arguments = ["list"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0,
                      let out = String(data: data, encoding: .utf8) else { return [] }
                var models: [OllamaModelEntry] = []
                for line in out.split(separator: "\n").dropFirst() {
                    let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    if cols.count >= 4 {
                        models.append(
                            OllamaModelEntry(
                                name: String(cols[0]),
                                sizeLabel: "\(cols[2]) \(cols[3])"
                            )
                        )
                    }
                }
                return models
            } catch {
                return []
            }
        }.value
    }

    /// Resolves CLI binaries explicitly since GUI macOS apps inherit a minimal `PATH`.
    public static func resolveToolPath(candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a safe CLI cleanup command and reports actual `statfs` delta + local snapshot advisory.
    public static func runCLICleanup(executablePath: String, arguments: [String]) async -> CLICleanupResult {
        if DistributionProfile.isAppStore {
            return CLICleanupResult(
                exitCode: 1,
                output: "",
                statfsDeltaBytes: nil,
                localSnapshotCount: 0,
                advisoryMessage: "Direct CLI execution is disabled in the Mac App Store edition. Copy and run the command in Terminal."
            )
        }
        return await Task.detached(priority: .userInitiated) {
            let beforeCap = VolumeTelemetry.statfsCapacity(path: "/")
            let snapshots = VolumeTelemetry.localSnapshotNames(mountPoint: "/")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            process.environment = env

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let output = String(data: data, encoding: .utf8) ?? ""
                let afterCap = VolumeTelemetry.statfsCapacity(path: "/")
                let delta: Int64? = if let beforeCap, let afterCap {
                    Int64(clamping: afterCap.availableBytes) - Int64(clamping: beforeCap.availableBytes)
                } else {
                    nil
                }

                var notes: [String] = []
                if let delta {
                    notes.append("Available space delta (`statfs`): \(SizeFormatter.signedString(fromDelta: delta)).")
                }
                if !snapshots.isEmpty {
                    notes.append("\(snapshots.count) local Time Machine snapshot(s) exist and may continue holding deleted blocks until expired.")
                }

                return CLICleanupResult(
                    exitCode: process.terminationStatus,
                    output: output,
                    statfsDeltaBytes: delta,
                    localSnapshotCount: snapshots.count,
                    advisoryMessage: notes.joined(separator: " ")
                )
            } catch {
                return CLICleanupResult(
                    exitCode: -1,
                    output: error.localizedDescription,
                    statfsDeltaBytes: nil,
                    localSnapshotCount: snapshots.count,
                    advisoryMessage: "Command failed to launch: \(error.localizedDescription)"
                )
            }
        }.value
    }
}
