import CoreServices
import Foundation
import SectrCore
import UniformTypeIdentifiers

/// Metadata about one item, so "What is this?" rests on facts rather than a guess from the name.
/// `ContentsProfile` comes from the scan (no disk access); `DiskMetadata` reads the item itself.
struct ContentsProfile: Equatable, Sendable {
    struct Share: Equatable, Sendable {
        let label: String
        let fraction: Double
    }

    /// What the size is made of, by kind of file ("MPEG-4 movie", 62 %).
    var typeMix: [Share] = []
    /// What kind of project or package the folder looks like ("Node.js project").
    var projectHints: [String] = []
    var fileCount = 0
    var folderCount = 0
    /// The most recent change to anything inside.
    var newestChange: Date?
    /// The walk stops after this many entries; the profile then describes the part it saw.
    var isPartial = false

    static let walkLimit = 200_000

    /// Markers among a folder's direct children, and what they mean.
    static let markers: [(name: String, hint: String)] = [
        ("package.json", "a JavaScript or Node.js project"),
        ("Cargo.toml", "a Rust project"),
        ("Package.swift", "a Swift package"),
        ("go.mod", "a Go project"),
        ("pyproject.toml", "a Python project"),
        ("requirements.txt", "a Python project"),
        ("Gemfile", "a Ruby project"),
        ("pom.xml", "a Java project"),
        ("build.gradle", "a Java, Kotlin or Android project"),
        ("build.gradle.kts", "a Kotlin or Android project"),
        ("Podfile", "an iOS or macOS project using CocoaPods"),
        ("Dockerfile", "a project with a Docker image"),
        ("docker-compose.yml", "a project run with Docker Compose"),
        (".git", "a Git repository"),
    ]

    @MainActor
    static func build(_ ref: NodeRef, tree: FileTree) -> ContentsProfile {
        var profile = ContentsProfile()
        guard tree.node(at: ref)?.isDirectory == true else { return profile }

        // Project markers and bundle-like folders, from the direct children.
        var hints: [String] = []
        for child in tree.children(of: ref) {
            let name = tree.name(of: child)
            if let hit = markers.first(where: { $0.name == name }), !hints.contains(hit.hint) { hints.append(hit.hint) }
            let ext = (name as NSString).pathExtension.lowercased()
            if ext == "xcodeproj" || ext == "xcworkspace", !hints.contains("an Xcode project") { hints.append("an Xcode project") }
        }
        profile.projectHints = hints

        // A saved summary holds folders only (plus "smaller items" stand-ins), so it can't say what
        // the files are; and an app or other package is one thing, whatever is inside it.
        let ownExt = (tree.name(of: ref) as NSString).pathExtension.lowercased()
        let isPackage = !ownExt.isEmpty && UTType(filenameExtension: ownExt)?.conforms(to: .package) == true
        if tree.metadata.isSummary || isPackage { return profile }

        // Size by kind of file, breadth first, up to the walk limit.
        var bytesByExt: [String: UInt64] = [:]
        var total: UInt64 = 0
        var newest: UInt32 = 0
        var queue = [ref]
        var head = 0
        var visited = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for child in tree.children(of: current) {
                visited += 1
                if visited > walkLimit { profile.isPartial = true; break }
                guard let node = tree.node(at: child), !node.isVirtual else { continue }
                newest = max(newest, node.modTime)
                if node.isDirectory {
                    profile.folderCount += 1
                    // Packages (apps, libraries, VM bundles) count as one kind of thing.
                    let ext = (tree.name(of: child) as NSString).pathExtension.lowercased()
                    if !ext.isEmpty, UTType(filenameExtension: ext)?.conforms(to: .package) == true {
                        bytesByExt[ext, default: 0] &+= node.allocatedSize
                        total &+= node.allocatedSize
                    } else {
                        queue.append(child)
                    }
                } else {
                    profile.fileCount += 1
                    let ext = (tree.name(of: child) as NSString).pathExtension.lowercased()
                    bytesByExt[ext, default: 0] &+= node.allocatedSize
                    total &+= node.allocatedSize
                }
            }
            if profile.isPartial { break }
        }
        if newest > 0 { profile.newestChange = Date(timeIntervalSince1970: TimeInterval(newest)) }
        guard total > 0 else { return profile }
        profile.typeMix = bytesByExt
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map { Share(label: typeLabel(forExtension: $0.key), fraction: Double($0.value) / Double(total)) }
            .filter { $0.fraction >= 0.05 }
        return profile
    }

    /// "mp4" → "MPEG-4 movie (.mp4)"; files without an extension → "files without an extension".
    static func typeLabel(forExtension ext: String) -> String {
        guard !ext.isEmpty else { return "files without an extension" }
        if let description = UTType(filenameExtension: ext)?.localizedDescription, !description.isEmpty,
           !description.lowercased().hasPrefix("dyn") {
            return "\(description) (.\(ext))"
        }
        return ".\(ext) files"
    }
}

/// What the item says about itself: its Kind, an app's bundle details, and Spotlight's dates and source.
struct DiskMetadata: Equatable, Sendable {
    struct App: Equatable, Sendable {
        var name: String?
        var identifier: String?
        var version: String?
        var copyright: String?
        var category: String?
        var fromAppStore = false
    }

    var kind: String?
    var app: App?
    var created: Date?
    var lastOpened: Date?
    /// The site it was downloaded from (host only).
    var downloadedFrom: String?

    /// Reads off the main thread; Spotlight can be slow on a busy disk, so the caller can stop waiting.
    static func read(path: String) async -> DiskMetadata {
        await Task.detached(priority: .userInitiated) { readNow(path: path) }.value
    }

    private static func readNow(path: String) -> DiskMetadata {
        var meta = DiskMetadata()
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .creationDateKey, .isApplicationKey, .isPackageKey])
        meta.kind = values?.localizedTypeDescription
        meta.created = values?.creationDate

        if values?.isApplication == true || values?.isPackage == true, let info = Bundle(url: url)?.infoDictionary {
            var app = App()
            app.name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
            app.identifier = info["CFBundleIdentifier"] as? String
            app.version = info["CFBundleShortVersionString"] as? String
            app.copyright = (info["NSHumanReadableCopyright"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            app.category = (info["LSApplicationCategoryType"] as? String).map(categoryName)
            app.fromAppStore = FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt").path)
            if app.name != nil || app.identifier != nil { meta.app = app }
        }

        if let item = MDItemCreate(kCFAllocatorDefault, path as CFString) {
            meta.lastOpened = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
            if let sources = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] {
                meta.downloadedFrom = sources.lazy.compactMap { URL(string: $0)?.host() }.first
            }
            if meta.kind == nil { meta.kind = MDItemCopyAttribute(item, kMDItemKind) as? String }
        }
        return meta
    }

    /// "public.app-category.developer-tools" → "Developer Tools".
    static func categoryName(_ type: String) -> String {
        let last = type.split(separator: ".").last.map(String.init) ?? type
        return last.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}
