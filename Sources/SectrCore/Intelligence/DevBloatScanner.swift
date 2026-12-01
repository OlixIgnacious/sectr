import Foundation

public enum BloatCategory: String, CaseIterable, Sendable, Identifiable {
    case dependencies = "Build & Package Dependencies"
    case xcodeAndSimulators = "Xcode & Simulators"
    case containers = "Containers & VMs"
    case packageManagers = "Package Caches"
    case localAI = "Local AI & LLM Models"

    public var id: String { rawValue }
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
    public let category: BloatCategory
    public let ruleName: String
    public let action: BloatActionType
    public let excludedByDefault: Bool

    public init(
        ref: NodeRef,
        name: String,
        displayPath: String,
        diskPath: String,
        allocatedSize: UInt64,
        category: BloatCategory,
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
        self.category = category
        self.ruleName = ruleName
        self.action = action
        self.excludedByDefault = excludedByDefault
    }
}

public struct CLICleanupResult: Sendable {
    public let exitCode: Int32
    public let output: String
    public let statfsDeltaBytes: Int64?
    public let localSnapshotCount: Int
    public let advisoryMessage: String
}

/// Scans `ArenaOverlay` for reclaimable developer & local AI artifacts using outermost-only matching,
/// `.Trash`/`SF_DATALESS` exclusion, sibling project verification, and explicit tool path resolution.
public enum DevBloatScanner {
    public static func scan(overlay: ArenaOverlay, minimumBytes: UInt64 = 1_000_000) -> [DevBloatFinding] {
        var findings: [DevBloatFinding] = []
        var stack: [NodeRef] = [overlay.baseSnapshot.rootRef]
        stack.reserveCapacity(1024)

        while let dirRef = stack.popLast() {
            let children = overlay.children(of: dirRef, sortedByEffectiveSize: false)
            guard !children.isEmpty else { continue }

            // Collect sibling names once for O(childCount) sibling checks (`package.json`, `Cargo.toml`, etc.).
            var siblingNames = Set<String>()
            siblingNames.reserveCapacity(children.count)
            for c in children {
                siblingNames.insert(overlay.name(of: c))
            }

            for childRef in children {
                guard let node = overlay.node(at: childRef),
                      node.isDirectory,
                      !node.isVirtual,
                      !node.isDataless,
                      !node.isDatalessDir,
                      !node.isInaccessible else {
                    continue
                }

                let name = overlay.name(of: childRef)
                if name == ".Trash" { continue }

                let size = overlay.effectiveAllocatedSize(of: childRef)
                let displayPath = overlay.displayPath(for: childRef)
                let diskPath = overlay.fullDiskPath(for: childRef)

                if displayPath.contains("/.Trash/") || displayPath.hasSuffix("/.Trash") {
                    continue
                }

                if let matched = matchDirectoryRule(
                    ref: childRef,
                    name: name,
                    displayPath: displayPath,
                    diskPath: diskPath,
                    size: size,
                    siblingNames: siblingNames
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

        findings.sort { lhs, rhs in
            if lhs.allocatedSize != rhs.allocatedSize {
                return lhs.allocatedSize > rhs.allocatedSize
            }
            return lhs.displayPath < rhs.displayPath
        }
        return findings
    }

    private static func matchDirectoryRule(
        ref: NodeRef,
        name: String,
        displayPath: String,
        diskPath: String,
        size: UInt64,
        siblingNames: Set<String>
    ) -> DevBloatFinding? {
        // 1. Sibling-verified project build/dependency folders
        if name == "node_modules" && siblingNames.contains("package.json") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .dependencies, ruleName: "Node.js node_modules",
                action: .trash
            )
        }
        if (name == ".next" || name == ".turbo") && siblingNames.contains("package.json") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .dependencies, ruleName: "JS Build Cache (\(name))",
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
                allocatedSize: size, category: .dependencies, ruleName: "Python VirtualEnv",
                action: .trash
            )
        }
        if name == "target" && siblingNames.contains("Cargo.toml") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .dependencies, ruleName: "Rust Cargo target",
                action: .trash
            )
        }

        // 2. Xcode & CoreSimulator
        if displayPath.hasSuffix("/Library/Developer/Xcode/DerivedData") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .xcodeAndSimulators, ruleName: "Xcode DerivedData",
                action: .trash
            )
        }
        if displayPath.hasSuffix("/Library/Developer/Xcode/Archives") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .xcodeAndSimulators, ruleName: "Xcode Archives",
                action: .revealOnly(warningNote: "Excluded by default: holds dSYMs required for crash symbolication."),
                excludedByDefault: true
            )
        }
        if displayPath.hasSuffix("/Library/Developer/CoreSimulator") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .xcodeAndSimulators, ruleName: "iOS/tvOS/watchOS Simulators",
                action: .cliCommand(
                    executablePath: "/usr/bin/xcrun",
                    arguments: ["simctl", "delete", "unavailable"],
                    displayCommand: "xcrun simctl delete unavailable (also check: xcrun simctl runtime list)",
                    warningNote: "Multi-GB simulator runtimes can be pruned with `xcrun simctl runtime delete`."
                )
            )
        }

        // 3. Package Manager Caches
        if displayPath.hasSuffix("/Library/Caches/Homebrew") {
            let brewPath = resolveToolPath(candidates: ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"])
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .packageManagers, ruleName: "Homebrew Cache",
                action: .cliCommand(
                    executablePath: brewPath,
                    arguments: ["cleanup", "--prune=all"],
                    displayCommand: "brew cleanup --prune=all",
                    warningNote: "Uses Homebrew's own cleanup command instead of deleting cache internals directly."
                )
            )
        }

        // 4. Docker Desktop
        if displayPath.hasSuffix("/Library/Containers/com.docker.docker/Data") {
            let dockerPath = resolveToolPath(candidates: [
                "/usr/local/bin/docker",
                "/opt/homebrew/bin/docker",
                "/Applications/Docker.app/Contents/Resources/bin/docker"
            ])
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .containers, ruleName: "Docker Desktop Disk Image",
                action: .cliCommand(
                    executablePath: dockerPath,
                    arguments: ["system", "prune", "-f"],
                    displayCommand: "docker system prune -f",
                    warningNote: "Requires Docker Desktop running; trashing Data destroys all images/volumes, and disk image shrinking may lag."
                )
            )
        }

        // 5. Local AI / LLM Models
        if displayPath.hasSuffix("/.ollama/models") {
            let ollamaPath = resolveToolPath(candidates: [
                "/usr/local/bin/ollama",
                "/opt/homebrew/bin/ollama",
                "/Applications/Ollama.app/Contents/Resources/ollama"
            ])
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .localAI, ruleName: "Ollama Local Models",
                action: .cliCommand(
                    executablePath: ollamaPath,
                    arguments: ["list"],
                    displayCommand: "ollama list && ollama rm <model>",
                    warningNote: "Blobs are shared across models; delete specific models with `ollama rm` rather than deleting files."
                )
            )
        }
        if displayPath.hasSuffix("/.cache/huggingface/hub") || displayPath.hasSuffix("/.lmstudio/models") {
            return DevBloatFinding(
                ref: ref, name: name, displayPath: displayPath, diskPath: diskPath,
                allocatedSize: size, category: .localAI, ruleName: "Local LLM Weights (\(name))",
                action: .revealOnly(warningNote: "Review and delete individual model folders selectively in Finder.")
            )
        }

        return nil
    }

    /// Resolves CLI binaries explicitly since GUI macOS apps inherit a minimal `PATH`.
    public static func resolveToolPath(candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a safe CLI cleanup command and reports actual `statfs` delta + local snapshot advisory.
    public static func runCLICleanup(executablePath: String, arguments: [String]) async -> CLICleanupResult {
        await Task.detached(priority: .userInitiated) {
            let beforeCap = VolumeTelemetry.statfsCapacity(path: "/")
            let snapshots = VolumeTelemetry.localSnapshotNames(mountPoint: "/")

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            // Ensure GUI subprocesses can locate Homebrew/Docker helpers.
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
