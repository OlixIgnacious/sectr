import Foundation

/// What Sectr itself knows about a disk location, without any language model.
///
/// It grounds "What is this?": the note goes into the model's prompt as a reliable fact, and its
/// verdict caps the model's. With no model (macOS 15, Apple Intelligence off), it is the answer.
public struct KnownLocation: Sendable, Equatable {
    /// How safe removing the item is, from most to least permissive.
    public enum Verdict: Int, Sendable, Comparable, CaseIterable {
        /// macOS or an app rebuilds or re-downloads it when needed.
        case regenerates = 2
        /// It may hold the person's own data or settings: look before removing.
        case reviewFirst = 1
        /// macOS or an app needs it, or removing it here is the wrong way to do it.
        case keep = 0

        public static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }
    }

    /// A plain sentence or two about what the item is and what removing it does.
    public let note: String
    public let verdict: Verdict
    /// Who makes it, when Sectr knows ("Xcode", "macOS").
    public let createdBy: String?

    public init(note: String, verdict: Verdict, createdBy: String? = nil) {
        self.note = note
        self.verdict = verdict
        self.createdBy = createdBy
    }
}

public enum KnownLocations {
    /// An installed app found for a bundle identifier (from Launch Services, in the app).
    public typealias AppLookup = @Sendable (_ bundleID: String) -> String?

    /// Sectr's own knowledge of `path` (a POSIX path as scanned), or `nil` when it has none.
    /// `appName` turns a bundle identifier into an installed app's name, so a container can say whose it is.
    public static func match(
        path rawPath: String,
        isDirectory: Bool,
        homeDirectory: String = Permissions.realHomeDirectory(),
        appName: AppLookup = { _ in nil }
    ) -> KnownLocation? {
        let path = DeletionGuard.normalize(rawPath)
        let home = DeletionGuard.normalize(homeDirectory)
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()

        // Relative to a home folder ("Library/Caches/…"), or nil outside any. It is this account's home, or
        // another account's (/Users/<name>), or one on another disk (a backup or an external drive).
        let (inHome, isOtherHome): (String?, Bool) = {
            if path == home { return ("", false) }
            if path.hasPrefix(home + "/") { return (String(path.dropFirst(home.count + 1)), false) }
            if let other = accountHomeRoot(of: path) {
                return (path == other ? "" : String(path.dropFirst(other.count + 1)), true)
            }
            return (nil, false)
        }()
        let homeParts = inHome.map { $0.split(separator: "/").map(String.init) } ?? []

        // 1. Well-known places in the home folder (before kinds: "com.utmapp.UTM" is a container, not a .utm VM).
        if let rel = inHome, let found = matchInHome(rel: rel, parts: homeParts, appName: appName, otherAccount: isOtherHome) {
            return isOtherHome ? inAnotherAccount(found) : found
        }

        // 2. Kinds of item, wherever they are.
        if let byKind = matchByKind(name: name, ext: ext, isDirectory: isDirectory) { return byKind }

        // 3. The rest of the disk.
        return matchSystem(path: path)
    }

    // MARK: - Rules

    private static func matchByKind(name: String, ext: String, isDirectory: Bool) -> KnownLocation? {
        switch (name, ext) {
        case ("node_modules", _) where isDirectory:
            return KnownLocation(note: "Packages installed for a JavaScript project. Running npm install (or the project's package manager) restores them.",
                                 verdict: .regenerates, createdBy: "npm, pnpm or Yarn")
        case (".git", _) where isDirectory:
            return KnownLocation(note: "The project's complete version history. Removing it loses every commit that isn't pushed somewhere else.",
                                 verdict: .keep, createdBy: "Git")
        case (_, "utm"):
            return KnownLocation(note: "A UTM virtual machine: its virtual disk and settings. Removing it deletes the virtual machine and everything inside it.",
                                 verdict: .reviewFirst, createdBy: "UTM")
        case (_, "pvm"):
            return KnownLocation(note: "A Parallels Desktop virtual machine. Removing it deletes the virtual machine and everything inside it.",
                                 verdict: .reviewFirst, createdBy: "Parallels Desktop")
        case (_, "vmwarevm"):
            return KnownLocation(note: "A VMware Fusion virtual machine. Removing it deletes the virtual machine and everything inside it.",
                                 verdict: .reviewFirst, createdBy: "VMware Fusion")
        case ("Docker.raw", _):
            return KnownLocation(note: "Docker's virtual disk, holding all images, containers and volumes. Clean it up from Docker (docker system prune) rather than deleting the file.",
                                 verdict: .keep, createdBy: "Docker Desktop")
        case (_, "photoslibrary"):
            return KnownLocation(note: "A Photos library. Never remove or change it in the Finder: manage photos in the Photos app.",
                                 verdict: .keep, createdBy: "Photos")
        case (_, "xcarchive"):
            return KnownLocation(note: "An archived app build, kept so crash reports from that version can be read. Old archives you no longer support can go.",
                                 verdict: .reviewFirst, createdBy: "Xcode")
        case (_, "dmg") where !isDirectory, (_, "pkg") where !isDirectory:
            return KnownLocation(note: "A disk image or installer package. Once the app is installed it is usually no longer needed, and it can be downloaded again.",
                                 verdict: .reviewFirst)
        case (_, "ipsw"):
            return KnownLocation(note: "A downloaded iPhone, iPad or Mac firmware file, used to restore a device. It can be downloaded again.",
                                 verdict: .regenerates, createdBy: "Finder or Apple Configurator")
        default:
            return nil
        }
    }

    /// The home folder at the start of `path` when it belongs to another account: /Users/<name>, or the same
    /// shape on another disk (/Volumes/<disk>/Users/<name>). The shared folder and the folder macOS keeps deleted
    /// accounts in are not homes.
    static func accountHomeRoot(of path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var depth = 0
        if parts.first == "Users" { depth = 1 } else if parts.count >= 3, parts[0] == "Volumes", parts[2] == "Users" { depth = 3 }
        guard depth > 0, parts.count > depth, parts[depth] != "Shared", parts[depth] != "Deleted Users", !parts[depth].hasPrefix(".") else { return nil }
        return "/" + parts[0...depth].joined(separator: "/")
    }

    /// What a note about a home-folder place becomes when that home belongs to someone else: it is never "safe to
    /// clear" from here (the Review List refuses another account's files), and it must not speak to the reader as
    /// if it were their own.
    private static func inAnotherAccount(_ found: KnownLocation) -> KnownLocation {
        var note = found.note
        for (from, to) in [("Your ", "That account's "), ("Files you downloaded", "Files that account downloaded")]
        where note.hasPrefix(from) { note = to + note.dropFirst(from.count) }
        return KnownLocation(note: "This is in another account's folder, so it isn't yours to clean up from here. " + note,
                             verdict: min(found.verdict, .reviewFirst), createdBy: found.createdBy)
    }

    private static func matchInHome(rel: String, parts: [String], appName: AppLookup, otherAccount: Bool = false) -> KnownLocation? {
        if rel.isEmpty {
            return KnownLocation(note: otherAccount
                                 ? "Another account's home folder: its documents, settings and app data. It isn't yours to clean up from here."
                                 : "Your home folder: your documents, settings and app data.",
                                 verdict: .keep)
        }
        // Exact locations first.
        switch rel {
        case ".Trash":
            return KnownLocation(note: "Your Trash. Emptying it frees this space for good.", verdict: .regenerates, createdBy: "Finder")
        case "Downloads":
            return KnownLocation(note: "Files you downloaded: often installers and archives you no longer need, but check before removing.", verdict: .reviewFirst)
        case "Desktop", "Documents", "Movies", "Music", "Pictures":
            return KnownLocation(note: "One of your own folders. What's inside is yours to keep or remove; the folder itself should stay.", verdict: .keep)
        case "Library":
            return KnownLocation(note: "Your apps' settings, data and caches. Never remove it as a whole.", verdict: .keep, createdBy: "macOS and your apps")
        case "Library/Caches":
            return KnownLocation(note: "Caches apps keep to work faster. They're rebuilt when needed, though apps may be slower the first time.", verdict: .regenerates, createdBy: "your apps")
        case "Library/Logs":
            return KnownLocation(note: "Diagnostic logs. Safe to remove, though they help when troubleshooting a problem.", verdict: .regenerates, createdBy: "macOS and your apps")
        case "Library/Containers":
            return KnownLocation(note: "The data of sandboxed apps, one folder per app: their documents, settings and caches.", verdict: .keep, createdBy: "macOS")
        case "Library/Group Containers":
            return KnownLocation(note: "Data that apps from the same developer share with each other.", verdict: .keep, createdBy: "macOS")
        case "Library/Application Support":
            return KnownLocation(note: "Data apps keep for themselves, one folder per app. It can include libraries, documents and settings.", verdict: .keep, createdBy: "your apps")
        case "Library/Mobile Documents":
            return KnownLocation(note: "iCloud Drive. Removing something here removes it from all your devices.", verdict: .keep, createdBy: "iCloud")
        case "Library/CloudStorage":
            return KnownLocation(note: "Folders synced by cloud storage apps (Google Drive, Dropbox, OneDrive and others). Removing something here removes it from the cloud too.", verdict: .keep)
        case "Library/Mail":
            return KnownLocation(note: "Mail's local copy of your mailboxes and attachments. Delete mail in the Mail app, not here.", verdict: .keep, createdBy: "Mail")
        case "Library/Messages":
            return KnownLocation(note: "Your Messages history and attachments. To save space, use Messages ▸ Settings to keep messages for less time.", verdict: .keep, createdBy: "Messages")
        case "Library/Developer/Xcode/DerivedData":
            return KnownLocation(note: "Xcode's build products, indexes and logs for each project. Xcode rebuilds them the next time you build.", verdict: .regenerates, createdBy: "Xcode")
        case "Library/Developer/Xcode/DerivedData/ModuleCache.noindex":
            return KnownLocation(note: "Xcode's cache of compiled system modules. Xcode rebuilds it on the next build, so that first build is a little slower.",
                                 verdict: .regenerates, createdBy: "Xcode")
        case "Library/Developer/Xcode/iOS Device Logs":
            return KnownLocation(note: "Logs Xcode copied from connected iPhones and iPads. Safe to remove, though they help when troubleshooting a crash on a device.",
                                 verdict: .regenerates, createdBy: "Xcode")
        case "Library/Developer/Xcode/watchOS DeviceSupport", "Library/Developer/Xcode/tvOS DeviceSupport", "Library/Developer/Xcode/visionOS DeviceSupport":
            return KnownLocation(note: "Debugging symbols Xcode copied from connected devices. Xcode copies them again when a device next connects.",
                                 verdict: .regenerates, createdBy: "Xcode")
        case "Library/Developer/Xcode/Archives":
            return KnownLocation(note: "App builds you archived for distribution. Keep the ones for versions you still support: they're needed to read crash reports.", verdict: .reviewFirst, createdBy: "Xcode")
        case "Library/Developer/Xcode/iOS DeviceSupport":
            return KnownLocation(note: "Debugging symbols Xcode copied from connected iPhones and iPads. Xcode copies them again when a device next connects.", verdict: .regenerates, createdBy: "Xcode")
        case "Library/Developer/CoreSimulator":
            return KnownLocation(note: "Simulators and the apps and data inside them. Remove old ones in Xcode, or with xcrun simctl delete unavailable.", verdict: .reviewFirst, createdBy: "Xcode")
        case ".ollama/models":
            return KnownLocation(note: "Ollama's downloaded local AI models. Removing one means downloading it again to use it; ollama rm removes a model cleanly.", verdict: .regenerates, createdBy: "Ollama")
        case ".cache/huggingface", ".cache/huggingface/hub":
            return KnownLocation(note: "Models and datasets downloaded by Hugging Face tools. They download again when a project next needs them.", verdict: .regenerates, createdBy: "Hugging Face libraries")
        case "Library/Application Support/MobileSync", "Library/Application Support/MobileSync/Backup":
            return KnownLocation(note: "Backups of iPhones and iPads made from this Mac. If a backup is the only copy of a device's data, deleting it can't be undone; to remove one, use Finder ▸ Manage Backups.",
                                 verdict: .keep, createdBy: "Finder")
        case ".cache/go-build", "Library/Caches/go-build":
            return KnownLocation(note: "Go's build cache. It is rebuilt on the next build.", verdict: .regenerates, createdBy: "Go")
        case "go/pkg/mod":
            return KnownLocation(note: "Go modules downloaded for your projects. They're fetched again when needed.", verdict: .regenerates, createdBy: "Go")
        case ".yarn/berry/cache", "Library/Caches/Yarn":
            return KnownLocation(note: "Yarn's download cache. Packages are fetched again when needed.", verdict: .regenerates, createdBy: "Yarn")
        case ".bun/install/cache":
            return KnownLocation(note: "Bun's download cache. Packages are fetched again when needed.", verdict: .regenerates, createdBy: "Bun")
        case ".pub-cache":
            return KnownLocation(note: "Dart and Flutter packages downloaded for your projects. They're fetched again when needed.", verdict: .regenerates, createdBy: "Dart and Flutter")
        case ".nuget/packages":
            return KnownLocation(note: "NuGet packages downloaded for .NET projects. They're restored when you next build.", verdict: .regenerates, createdBy: "NuGet")
        case ".conda/pkgs", "miniconda3/pkgs", "anaconda3/pkgs", "miniforge3/pkgs":
            return KnownLocation(note: "Conda's package cache. Packages are downloaded again when an environment needs them.", verdict: .regenerates, createdBy: "Conda")
        case "Library/Caches/JetBrains":
            return KnownLocation(note: "Indexes and caches of JetBrains IDEs. They're rebuilt the next time you open a project.", verdict: .regenerates, createdBy: "JetBrains")
        case ".m2/repository":
            return KnownLocation(note: "Maven's local repository: downloaded libraries, and anything you built with mvn install, which may exist nowhere else. Check before removing.",
                                 verdict: .reviewFirst, createdBy: "Maven")
        case ".npm", ".pnpm-store":
            return KnownLocation(note: "The package manager's download cache. Packages are fetched again when needed.", verdict: .regenerates, createdBy: rel == ".npm" ? "npm" : "pnpm")
        case ".gradle/caches":
            return KnownLocation(note: "Gradle's download and build cache. It is rebuilt on the next build.", verdict: .regenerates, createdBy: "Gradle")
        case ".cargo/registry":
            return KnownLocation(note: "Rust crates downloaded by Cargo. They're fetched again when needed.", verdict: .regenerates, createdBy: "Cargo")
        default:
            break
        }

        // One backup per device inside MobileSync/Backup (a long device-identifier name): the multi-GB items.
        if parts.count == 5, parts[0] == "Library", parts[1] == "Application Support", parts[2] == "MobileSync", parts[3] == "Backup" {
            return KnownLocation(note: "One iPhone or iPad backup. If it's the only copy of that device's data, deleting it can't be undone; to remove one, use Finder ▸ Manage Backups.",
                                 verdict: .keep, createdBy: "Finder")
        }

        // Then one level inside the well-known folders.
        if parts.count == 3, parts[0] == "Library" {
            let child = parts[2]
            switch parts[1] {
            case "Caches":
                return KnownLocation(note: "The cache of \(displayName(child, appName: appName)). It is rebuilt when needed.", verdict: .regenerates,
                                     createdBy: displayName(child, appName: appName))
            case "Logs":
                return KnownLocation(note: "Logs written by \(displayName(child, appName: appName)). Safe to remove.", verdict: .regenerates,
                                     createdBy: displayName(child, appName: appName))
            case "Containers":
                let installed = appName(child)
                let whose = installed.map { "\($0)'s" } ?? "the app \(child)'s"
                let tail = installed == nil
                    ? " No installed app with this identifier was found, so it may be left over from an app you removed."
                    : " Removing it resets the app and deletes files you made in it."
                return KnownLocation(note: "\(whose.prefix(1).uppercased() + whose.dropFirst()) sandboxed data: its documents, settings and caches.\(tail)",
                                     verdict: .reviewFirst, createdBy: installed ?? child)
            case "Group Containers":
                return KnownLocation(note: "Data shared between apps from one developer (\(child)).", verdict: .reviewFirst)
            case "Application Support":
                return KnownLocation(note: "Data \(displayName(child, appName: appName)) keeps for itself. It can include libraries, documents and settings.",
                                     verdict: .reviewFirst, createdBy: displayName(child, appName: appName))
            default:
                break
            }
        }
        return nil
    }

    private static func matchSystem(path: String) -> KnownLocation? {
        func isInside(_ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }

        switch path {
        case "/":
            return KnownLocation(note: "The top of your startup disk.", verdict: .keep, createdBy: "macOS")
        case "/Applications":
            return KnownLocation(note: "Your installed apps. Remove an app by moving it to the Trash; its data in your Library stays behind.", verdict: .keep)
        case "/Users":
            return KnownLocation(note: "The home folders of the people who use this Mac.", verdict: .keep, createdBy: "macOS")
        case "/Library":
            return KnownLocation(note: "Settings, fonts, plug-ins and support files shared by everyone on this Mac.", verdict: .keep, createdBy: "macOS and installed apps")
        case "/Volumes":
            return KnownLocation(note: "Where other disks and disk images appear when connected.", verdict: .keep, createdBy: "macOS")
        case "/opt", "/opt/homebrew":
            return KnownLocation(note: "Optional command-line software, usually Homebrew on Apple silicon. Remove packages with brew uninstall, not the Finder.", verdict: .keep, createdBy: "Homebrew")
        case "/usr", "/usr/local":
            return KnownLocation(note: "Unix tools and libraries. /usr/local is where Homebrew lived on Intel Macs and where some installers put tools.", verdict: .keep)
        case "/Library/Caches":
            return KnownLocation(note: "Caches shared by everyone on this Mac. They're rebuilt when needed.", verdict: .regenerates, createdBy: "macOS and installed apps")
        case "/Library/Logs":
            return KnownLocation(note: "Diagnostic logs from macOS and installed apps. Sectr leaves the system Library alone: macOS rotates these itself.", verdict: .keep, createdBy: "macOS and installed apps")
        case "/Library/Updates":
            return KnownLocation(note: "Software updates macOS has downloaded. macOS removes them when they're no longer needed.", verdict: .keep, createdBy: "macOS")
        case "/Users/Deleted Users":
            return KnownLocation(note: "Home folders macOS kept, as disk images, when someone's account was deleted. They may be the only copy of that person's files, so look inside (double-click one in Finder) before deciding.",
                                 verdict: .reviewFirst, createdBy: "macOS")
        case "/Users/Shared":
            return KnownLocation(note: "A folder everyone who uses this Mac can reach. What's inside belongs to whoever put it there.", verdict: .reviewFirst, createdBy: "macOS")
        case "/private/var/vm", "/var/vm":
            return KnownLocation(note: "macOS swap and sleep image files. macOS manages their size itself.", verdict: .keep, createdBy: "macOS")
        case "/private/var/folders", "/var/folders":
            return KnownLocation(note: "Temporary files and caches macOS keeps for each user. macOS cleans them up itself.", verdict: .keep, createdBy: "macOS")
        case "/cores":
            return KnownLocation(note: "Memory dumps from processes that crashed, usually empty. macOS manages it.", verdict: .keep, createdBy: "macOS")
        case "/.Spotlight-V100", "/System/Volumes/Data/.Spotlight-V100":
            return KnownLocation(note: "Spotlight's search index. macOS manages it; to rebuild it, use Spotlight settings.", verdict: .keep, createdBy: "macOS")
        case "/.fseventsd", "/System/Volumes/Data/.fseventsd":
            return KnownLocation(note: "A log of file changes that Time Machine and Spotlight rely on. macOS manages it.", verdict: .keep, createdBy: "macOS")
        case "/.DocumentRevisions-V100", "/System/Volumes/Data/.DocumentRevisions-V100":
            return KnownLocation(note: "Earlier versions of documents that apps save automatically. macOS manages it.", verdict: .keep, createdBy: "macOS")
        case "/.PreviousSystemInformation":
            return KnownLocation(note: "Information kept from before the last macOS update. macOS manages it.", verdict: .keep, createdBy: "macOS")
        case "/.MobileBackups", "/MobileSoftwareUpdate", "/System/Volumes/Data/MobileSoftwareUpdate":
            return KnownLocation(note: "Files macOS uses for software updates. macOS removes them when they're no longer needed.", verdict: .keep, createdBy: "macOS")
        default:
            break
        }
        if isInside("/System") {
            return KnownLocation(note: "Part of macOS itself, on the sealed system volume. It can't and shouldn't be removed.", verdict: .keep, createdBy: "macOS")
        }
        if path.hasPrefix("/Users/Deleted Users/") {
            return KnownLocation(note: "The saved home folder of an account that was deleted, kept as a disk image. It may be the only copy of that person's files, so look inside before deciding.",
                                 verdict: .reviewFirst, createdBy: "macOS")
        }
        if path.hasPrefix("/Applications/Install macOS "), path.hasSuffix(".app"), !path.dropFirst("/Applications/".count).contains("/") {
            return KnownLocation(note: "A macOS installer you downloaded. Once you've installed (or no longer need) that version it can go, and it can be downloaded again from Apple.",
                                 verdict: .regenerates, createdBy: "macOS")
        }
        if path.hasPrefix("/Applications/"), path.hasSuffix(".app") {
            return KnownLocation(note: "An installed app. Move it to the Trash to remove it; its settings and data in your Library stay behind.", verdict: .reviewFirst)
        }
        // Path standardizing turns /private/var into /var, so both spellings are covered.
        if ["/private", "/var", "/etc", "/tmp", "/usr", "/bin", "/sbin"].contains(where: isInside) {
            return KnownLocation(note: "Part of the Unix system macOS is built on. macOS manages it.", verdict: .keep, createdBy: "macOS")
        }
        return nil
    }

    /// "com.apple.dt.Xcode" → "Xcode" when installed, otherwise the identifier as it is.
    private static func displayName(_ folder: String, appName: AppLookup) -> String {
        appName(folder) ?? folder
    }
}
