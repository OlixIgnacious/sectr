import Foundation

/// An invented Mac for screenshots and demos: user "alex", about 340 GB in use, with the apps, photos,
/// projects and developer and AI caches a real disk has, so Sectr's own rules (Dev & AI Bloat, What Is This?)
/// find things the normal way. Built in memory, nothing on disk is read.
///
/// `week` runs from 0 (four weeks ago) to 4 (today). Some folders grow or shrink between weeks, so five
/// recorded demo scans give Growth Diff a believable history.
public enum DemoDisk {
    public static let home = "/Users/alex"
    /// The demo's startup disk: 494 GB, a little over three quarters full.
    public static let capacity = VolumeCapacity(totalBytes: 494_380_000_000, freeBytes: 108_600_000_000, availableBytes: 108_600_000_000)
    /// What `ollama list` would say on the demo Mac.
    public static let ollamaModels = [
        OllamaModelEntry(name: "llama3.1:8b", sizeLabel: "4.9 GB"),
        OllamaModelEntry(name: "mistral:7b", sizeLabel: "4.1 GB"),
        OllamaModelEntry(name: "qwen3:4b", sizeLabel: "2.6 GB"),
    ]

    /// The demo disk as scanned `week` weeks into the four-week story (4 = today).
    public static func snapshot(week: Int = 4, now: Date = Date()) -> DiskSnapshot {
        let w = Double(min(4, max(0, week)))
        /// A size that moves from `from` (four weeks ago) to `to` (today), in GB.
        func grow(_ from: Double, _ to: Double) -> Double { from + (to - from) * w / 4 }

        let tree: [Item] = [
            .folder("Applications", days: 6, [
                .app("Xcode.app", 12.6, days: 9), .app("Final Cut Pro.app", 6.1, days: 20), .app("Logic Pro.app", 3.2, days: 41),
                .app("Adobe Photoshop 2026.app", 4.4, days: 33), .app("Microsoft Word.app", 2.6, days: 60), .app("Docker.app", 2.1, days: 12),
                .app("Google Chrome.app", 1.4, days: 2), .app("Blender.app", 1.2, days: 75), .app("Visual Studio Code.app", 0.6, days: 4),
                .app("Slack.app", 0.5, days: 3), .app("Figma.app", 0.4, days: 8), .app("Spotify.app", 0.35, days: 1),
                .app("Ollama.app", 0.3, days: 14), .app("UTM.app", 0.25, days: 90), .app("Things 3.app", 0.08, days: 5),
            ]),
            .folder("Users", days: 1, [
                .folder("alex", days: 1, [
                    .folder("Library", days: 1, [
                        .folder("Developer", days: 2, [
                            .folder("Xcode", days: 2, [
                                .folder("DerivedData", days: 1, [
                                    .folder("Orbit-akzqwefhtrbdmw", days: 1, [.many("build", "o", 900, grow(2.2, 3.4), days: 1)]),
                                    .folder("Weatherly-bmxpoejrlkqzta", days: 6, [.many("build", "o", 600, 2.1, days: 6)]),
                                    .folder("Notely-cfrtyuvbnmasdq", days: 3, [.many("build", "o", 300, grow(0.4, 1.3), days: 3)]),
                                    .folder("ModuleCache.noindex", days: 1, [.many("module", "pcm", 400, 0.9, days: 1)]),
                                ]),
                                .folder("iOS DeviceSupport", days: 30, [
                                    .folder("iPhone16,1 18.6 (22G86)", days: 120, [.file("Symbols.bin", 3.1, days: 120)]),
                                    .folder("iPhone16,1 26.1 (23B85)", days: 9, [.file("Symbols.bin", grow(0, 2.9), days: 9)]),
                                    .folder("iPhone14,2 17.5 (21F79)", days: 220, [.file("Symbols.bin", grow(2.8, 0), days: 220)]),
                                ]),
                                .folder("Archives", days: 10, [
                                    .folder("2026-11-02", days: 39, [.file("Weatherly 2.3.xcarchive", 0.8, days: 39)]),
                                    .folder("2026-12-01", days: 10, [.file("Weatherly 2.4.xcarchive", 1.1, days: 10)]),
                                ]),
                            ]),
                            .folder("CoreSimulator", days: 5, [
                                .folder("Devices", days: 5, [.many("device", "img", 40, 11.6, days: 5)]),
                                .folder("Caches", days: 5, [.many("dyld", "cache", 20, 2.4, days: 5)]),
                            ]),
                        ]),
                        .folder("Caches", days: 1, [
                            .folder("Homebrew", days: 4, [.many("download", "tar.gz", 60, grow(0.6, 1.9), days: 4)]),
                            .folder("com.spotify.client", days: 1, [.many("storage", "file", 200, grow(4.2, 2.4), days: 1)]),
                            .folder("Google", days: 2, [.many("cache", "data", 300, 1.1, days: 2)]),
                            .folder("pip", days: 18, [.many("wheel", "whl", 80, 0.9, days: 18)]),
                            .folder("ms-playwright", days: 25, [.many("browser", "bin", 6, 1.1, days: 25)]),
                            .folder("com.apple.Safari", days: 1, [.many("cache", "db", 40, 0.4, days: 1)]),
                            .folder("com.tinyspeck.slackmacgap", days: 3, [.many("cache", "bin", 90, 0.9, days: 3)]),
                            .folder("com.figma.Desktop", days: 8, [.many("cache", "bin", 40, 0.3, days: 8)]),
                            .folder("com.microsoft.VSCode", days: 4, [.many("cache", "bin", 70, 0.7, days: 4)]),
                            .folder("org.blenderfoundation.blender", days: 75, [.many("cache", "bin", 20, 0.4, days: 75)]),
                        ]),
                        .folder("Containers", days: 1, [
                            .folder("com.docker.docker", days: 1, [.folder("Data", days: 1, [
                                .folder("vms", days: 1, [.folder("0", days: 1, [.folder("data", days: 1, [.file("Docker.raw", grow(22, 28), days: 1)])])]),
                            ])]),
                            .folder("com.utmapp.UTM", days: 90, [.folder("Data", days: 90, [.folder("Documents", days: 90, [
                                .folder("Ubuntu 24.04.utm", days: 90, [.folder("Data", days: 90, [.file("disk-0.qcow2", 16.0, days: 90)]), .file("config.plist", 0.0001, days: 90)]),
                            ])])]),
                            .folder("com.apple.mail", days: 1, [.many("mail", "emlx", 500, 2.1, days: 1)]),
                            .folder("com.apple.Notes", days: 1, [.many("note", "db", 20, 0.3, days: 1)]),
                        ]),
                        .folder("Application Support", days: 1, [
                            .folder("Google", days: 1, [.folder("Chrome", days: 1, [.many("profile", "db", 300, 3.4, days: 1)])]),
                            .folder("Slack", days: 1, [.many("cache", "db", 120, 1.2, days: 1)]),
                            .folder("Code", days: 2, [.many("state", "db", 80, 0.8, days: 2)]),
                            .folder("Blender", days: 75, [.many("asset", "blend", 40, 0.6, days: 75)]),
                            .folder("Figma", days: 8, [.many("cache", "db", 60, 0.35, days: 8)]),
                            .folder("Spotify", days: 1, [.many("persistent", "file", 80, 0.5, days: 1)]),
                            .folder("com.tinyspeck.slackmacgap", days: 3, [.many("state", "db", 30, 0.2, days: 3)]),
                        ]),
                        .folder("Preferences", days: 1, [
                            .file("com.tinyspeck.slackmacgap.plist", 0.00002, days: 3), .file("com.figma.Desktop.plist", 0.00001, days: 8),
                            .file("com.microsoft.VSCode.plist", 0.00001, days: 4), .file("org.blenderfoundation.blender.plist", 0.00001, days: 75),
                        ]),
                        .folder("Mobile Documents", days: 3, [.folder("com~apple~CloudDocs", days: 3, [.many("document", "pages", 300, 6.2, days: 3)])]),
                        .folder("Mail", days: 1, [.many("mailbox", "mbox", 60, 4.4, days: 1)]),
                        .folder("Messages", days: 1, [.folder("Attachments", days: 1, [.many("IMG", "heic", 800, 3.6, days: 1)])]),
                    ]),
                    .folder(".ollama", days: 14, [.folder("models", days: 14, [
                        .folder("blobs", days: 14, [
                            .file("sha256-8eeb52dfb3bb", 4.9, days: 60), .file("sha256-ff82381e2bea", 4.1, days: 45),
                            .file("sha256-3e4cb1417446", grow(0, 2.6), days: 14),
                        ]),
                        .folder("manifests", days: 14, [.many("manifest", "json", 3, 0.0001, days: 14)]),
                    ])]),
                    .folder(".cache", days: 21, [.folder("huggingface", days: 21, [.folder("hub", days: 21, [
                        .folder("models--meta-llama--Llama-3.2-3B-Instruct", days: 21, [.file("model.safetensors", 6.4, days: 21)]),
                        .folder("models--openai--whisper-large-v3", days: 63, [.file("model.safetensors", 3.1, days: 63)]),
                        .folder("models--BAAI--bge-m3", days: 34, [.file("model.safetensors", 2.3, days: 34)]),
                    ])])]),
                    .folder(".lmstudio", days: 50, [.folder("models", days: 50, [.many("model", "gguf", 4, 7.8, days: 50)])]),
                    .folder(".npm", days: 3, [.many("cache", "tgz", 900, 2.3, days: 3)]),
                    .folder(".gradle", days: 30, [.folder("caches", days: 30, [.many("jar", "jar", 300, 3.4, days: 30)])]),
                    .folder(".cargo", days: 15, [.folder("registry", days: 15, [.folder("cache", days: 15, [.many("crate", "crate", 200, 0.8, days: 15)])])]),
                    .folder("Pictures", days: 1, [
                        .folder("Photos Library.photoslibrary", days: 1, [.folder("originals", days: 1, [.many("IMG", "heic", 2400, grow(41.0, 48.2), days: 1)])]),
                        .folder("Screenshots", days: 2, [.many("Screenshot", "png", 300, 1.2, days: 2)]),
                    ]),
                    .folder("Movies", days: 2, [
                        .folder("Iceland 2026.fcpbundle", days: 2, [.many("clip", "mov", 180, grow(0, 22.4), days: 2)]),
                        .folder("Screen Recordings", days: 7, [.many("Recording", "mov", 30, 3.1, days: 7)]),
                    ]),
                    .folder("Music", days: 5, [
                        .folder("Music", days: 30, [.many("track", "m4a", 900, 4.2, days: 30)]),
                        .folder("Logic", days: 5, [.many("project", "logicx", 24, 6.3, days: 5)]),
                    ]),
                    .folder("Documents", days: 1, [
                        .folder("Projects", days: 1, [
                            .folder("orbit-web", days: 1, [
                                .folder("node_modules", days: 40, [.many("module", "js", 1800, 0.9, days: 40)]),
                                .file("package.json", 0.000002, days: 1), .folder("src", days: 1, [.many("component", "tsx", 120, 0.004, days: 1)]),
                            ]),
                            .folder("ml-notebooks", days: 9, [
                                .folder(".venv", days: 75, [.many("site", "so", 700, 2.1, days: 75)]),
                                .file("pyproject.toml", 0.000001, days: 9), .folder("data", days: 9, [.many("sample", "parquet", 40, 1.8, days: 9)]),
                            ]),
                            .folder("weatherly-ios", days: 3, [
                                .folder("Weatherly.xcodeproj", days: 3, [.file("project.pbxproj", 0.0002, days: 3)]),
                                .folder("Sources", days: 3, [.many("View", "swift", 90, 0.002, days: 3)]),
                            ]),
                            .folder("ledger-cli", days: 15, [
                                .folder("target", days: 15, [.many("artifact", "rlib", 300, 1.3, days: 15)]),
                                .file("Cargo.toml", 0.000001, days: 15), .folder("src", days: 15, [.many("module", "rs", 30, 0.001, days: 15)]),
                            ]),
                        ]),
                        .folder("Design", days: 6, [.many("mockup", "fig", 40, 2.4, days: 6)]),
                        .folder("Books", days: 90, [.many("book", "epub", 60, 1.2, days: 90)]),
                        .folder("Taxes", days: 200, [.many("statement", "pdf", 80, 0.3, days: 200)]),
                    ]),
                    .folder("Downloads", days: 1, [
                        .file("Xcode_26.2.xip", grow(0, 4.2), days: 9), .file("Ubuntu-24.04-arm64.iso", 2.9, days: 90),
                        .file("Blender-4.5-arm64.dmg", 0.42, days: 75), .file("Zoom.pkg", 0.1, days: 30),
                        .many("download", "pdf", 200, grow(1.2, 1.8), days: 4),
                    ]),
                    .folder("Desktop", days: 1, [.many("Screenshot", "png", 120, 1.4, days: 1)]),
                ]),
                .folder("Shared", days: 120, [.many("shared", "dat", 10, 0.2, days: 120)]),
            ]),
            .folder("Library", days: 9, [
                .folder("Application Support", days: 41, [.folder("Logic", days: 41, [.many("sound", "caf", 400, 9.8, days: 41)])]),
                .folder("Developer", days: 20, [.folder("CommandLineTools", days: 20, [.many("tool", "dylib", 300, 1.8, days: 20)])]),
                .folder("Fonts", days: 60, [.many("font", "otf", 200, 0.6, days: 60)]),
            ]),
            .folder("opt", days: 4, [.folder("homebrew", days: 4, [
                .folder("Cellar", days: 4, [.many("formula", "bottle", 300, 4.1, days: 4)]),
                .folder("Caskroom", days: 12, [.many("cask", "pkg", 20, 1.2, days: 12)]),
                .folder("Library", days: 4, [.many("tap", "rb", 400, 0.9, days: 4)]),
            ])]),
            .folder("private", days: 1, [.folder("var", days: 1, [
                .folder("vm", days: 1, [.file("sleepimage", 2.0, days: 1), .file("swapfile0", 2.0, days: 1)]),
                .folder("folders", days: 1, [.many("tmp", "dat", 300, 2.2, days: 1)]),
                .folder("db", days: 1, [.many("db", "db", 100, 0.6, days: 1)]),
            ])]),
            .folder("System", days: 30, [.folder("Library", days: 30, [.many("asset", "bin", 300, 9.1, days: 30)])]),
        ]

        let builder = FileTreeArenaBuilder(rootName: "Macintosh HD", initialNodeCapacity: 40_000)
        let nowSeconds = now.timeIntervalSince1970 - (4 - w) * 7 * 86_400
        var rng = SeededGenerator(seed: 0x5EC7)

        func modTime(_ days: Double) -> UInt32 { UInt32(max(0, nowSeconds - days * 86_400)) }

        /// Expands `.many` into individual files whose sizes vary but add up to the total.
        func expand(_ items: [Item]) -> [Item] {
            items.flatMap { item -> [Item] in
                guard case let .many(prefix, ext, count, gb, days) = item, gb > 0 else {
                    if case let .file(_, gb, _) = item, gb <= 0 { return [] }   // gone this week
                    return [item]
                }
                let weights = (0..<count).map { _ in Double.random(in: 0.2...1.8, using: &rng) }
                let sum = weights.reduce(0, +)
                return weights.enumerated().map { i, weight in
                    .file("\(prefix)-\(String(format: "%04d", i + 1)).\(ext)", gb * weight / sum, days: days + Double(i % 7))
                }
            }
        }

        func append(_ items: [Item], under parent: Int32) {
            let children = expand(items).filter { if case let .folder(_, _, sub) = $0 { return !expand(sub).isEmpty }; return true }
            guard !children.isEmpty else { return }
            var names: [UInt8] = []
            var entries: [PendingEntry] = []
            var folders: [[Item]] = []
            for child in children {
                let (name, bytes, days, isDir): (String, UInt64, Double, Bool) = switch child {
                case let .folder(name, days, sub): { folders.append(sub); return (name, 0, days, true) }()
                case let .file(name, gb, days): (name, UInt64(gb * 1e9), days, false)
                case let .app(name, gb, days): { folders.append([.folder("Contents", days: days, [.file("app.bin", gb, days: days)])]); return (name, 0, days, true) }()
                case .many: ("", 0, 0, false)
                }
                let nameBytes = Array(name.utf8)
                entries.append(PendingEntry(nameStartInBatch: names.count, nameLength: UInt16(nameBytes.count),
                                            allocatedSize: bytes, logicalSize: bytes, modTime: modTime(days),
                                            flags: isDir ? [.isDirectory] : []))
                names.append(contentsOf: nameBytes)
            }
            let (_, directories) = builder.appendDirectoryBatch(parentIdx: parent, entries: entries, batchNameBytes: names)
            for (index, sub) in zip(directories, folders) { append(sub, under: index) }
        }
        append(tree, under: 0)

        return builder.finalize(metadataBase: SnapshotMetadata(
            rootDisplayPath: "/", scanRootPath: "/System/Volumes/Data", stripDisplayPrefix: "/System/Volumes/Data",
            timestamp: Date(timeIntervalSince1970: nowSeconds), fdaGranted: true, isFullDataVolume: true,
            scanDurationSeconds: 28.6 + w * 0.7, localSnapshotCount: 0
        ), enableCloneAccounting: false).snapshot
    }

    /// Invented bundle identifiers for the demo apps (they have no real Info.plist), so the uninstaller can match
    /// their leftovers.
    public static func bundleID(forApp file: String) -> String? {
        [
            "Xcode.app": "com.apple.dt.Xcode", "Final Cut Pro.app": "com.apple.FinalCut", "Logic Pro.app": "com.apple.logic10",
            "Adobe Photoshop 2026.app": "com.adobe.Photoshop", "Microsoft Word.app": "com.microsoft.Word",
            "Docker.app": "com.docker.docker", "Google Chrome.app": "com.google.Chrome", "Blender.app": "org.blenderfoundation.blender",
            "Visual Studio Code.app": "com.microsoft.VSCode", "Slack.app": "com.tinyspeck.slackmacgap", "Figma.app": "com.figma.Desktop",
            "Spotify.app": "com.spotify.client", "Ollama.app": "com.electron.ollama", "UTM.app": "com.utmapp.UTM",
            "Things 3.app": "com.culturedcode.ThingsMac",
        ][file]
    }

    indirect enum Item {
        case folder(String, days: Double, [Item])
        case file(String, Double, days: Double)               // GB
        case app(String, Double, days: Double)                // an .app bundle of this many GB
        case many(String, String, Int, Double, days: Double)  // prefix, extension, count, total GB
    }
}

/// A small deterministic random number generator, so the demo disk is the same every time.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
