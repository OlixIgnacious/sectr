import AppKit
import Foundation
import Observation
import SectrCore
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Facts

/// What "What is this?" reasons from. Everything here comes from the scan and Sectr's own rules;
/// the model only turns it into sentences, and never supplies a number the panel shows.
struct ItemFacts: Equatable, Sendable {
    struct Child: Equatable, Sendable {
        let name: String
        let isDirectory: Bool
    }

    let ref: NodeRef
    let name: String
    /// The path as people read it, with the home folder as "~".
    let displayPath: String
    let diskPath: String
    let isDirectory: Bool
    let size: UInt64
    let itemCount: Int
    let modified: Date?
    let largest: [Child]
    /// Where most of the size sits, when one branch dominates ("Data/Documents/Windows.utm").
    let dominantPath: String?
    let known: KnownLocation?
    /// Sectr's note on the dominant branch, when it knows that and not the item itself.
    let dominantKnown: KnownLocation?
    let bloatRule: String?
    let bloatTier: BloatSafetyTier?
    let isCloud: Bool
    let protectionReason: String?
    let isSummary: Bool
    /// What the size is made of, from the scan.
    let contents: ContentsProfile
    /// What the item says about itself; read from disk after the panel opens.
    var disk: DiskMetadata?

    /// Sectr's own verdict, before any model: the strictest of its rules, and Keep for protected places.
    var builtInVerdict: KnownLocation.Verdict? {
        if protectionReason != nil { return .keep }
        let fromBloat: KnownLocation.Verdict? = bloatTier.map {
            switch $0 {
            case .safeCache, .projectArtifact: .regenerates
            case .caution: .reviewFirst
            }
        }
        switch (known?.verdict, fromBloat) {
        case let (a?, b?): return min(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    @MainActor
    static func gather(_ ref: NodeRef, tree: FileTree, model: AppModel) -> ItemFacts {
        let node = tree.node(at: ref)
        let isDirectory = node?.isDirectory ?? false
        let diskPath = tree.fullDiskPath(for: ref)
        let home = Permissions.realHomeDirectory()
        var display = DeletionGuard.normalize(diskPath)
        if display == home { display = "~" } else if display.hasPrefix(home + "/") { display = "~" + display.dropFirst(home.count) }

        // The biggest things inside, and the branch that holds most of the size.
        let kids = tree.children(of: ref).sorted { tree.allocatedSize(of: $0) > tree.allocatedSize(of: $1) }
        let largest = kids.prefix(4).map { Child(name: tree.name(of: $0), isDirectory: tree.node(at: $0)?.isDirectory ?? false) }
        var chain: [String] = []
        var cursor = ref
        for _ in 0..<4 {
            let total = max(1, tree.allocatedSize(of: cursor))
            guard let top = tree.children(of: cursor).max(by: { tree.allocatedSize(of: $0) < tree.allocatedSize(of: $1) }),
                  Double(tree.allocatedSize(of: top)) / Double(total) >= 0.6 else { break }
            chain.append(tree.name(of: top))
            cursor = top
        }

        let known = KnownLocations.match(path: diskPath, isDirectory: isDirectory, appName: Self.installedAppName)
        let dominantKnown = chain.isEmpty || known != nil ? nil
            : KnownLocations.match(path: tree.fullDiskPath(for: cursor), isDirectory: tree.node(at: cursor)?.isDirectory ?? false,
                                   appName: Self.installedAppName)
        let normalized = DeletionGuard.normalize(diskPath)
        let finding = model.devBloatFindings.first { DeletionGuard.normalize($0.diskPath) == normalized }
        let modTime = node?.modTime ?? 0

        return ItemFacts(
            ref: ref,
            name: tree.name(of: ref),
            displayPath: display,
            diskPath: diskPath,
            isDirectory: isDirectory,
            size: model.effectiveSize(of: ref),
            itemCount: Int(node?.descendantCount ?? 0),
            modified: modTime > 0 ? Date(timeIntervalSince1970: TimeInterval(modTime)) : nil,
            largest: largest,
            dominantPath: chain.isEmpty ? nil : chain.joined(separator: "/"),
            known: known,
            dominantKnown: dominantKnown,
            bloatRule: finding?.ruleName,
            bloatTier: finding?.safetyTier,
            isCloud: (node.map { $0.isDataless || $0.isDatalessDir } ?? false) || DeletionGuard.isCloudSynced(path: diskPath),
            protectionReason: DeletionGuard.protectionReason(forPath: diskPath, ownDataDirectories: AppModel.ownDataExclusionPaths),
            isSummary: tree.metadata.isSummary,
            contents: ContentsProfile.build(ref, tree: tree)
        )
    }

    /// "com.utmapp.UTM" → "UTM", for an app installed on this Mac.
    static let installedAppName: KnownLocations.AppLookup = { bundleID in
        guard bundleID.contains("."),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// "app", "folder" or "file": an app is a folder on disk but not to the person asking.
    var kindWord: String {
        if disk?.app != nil { return "app" }
        return isDirectory ? "folder" : "file"
    }

    static func percent(_ fraction: Double) -> String {
        fraction < 0.01 ? "under 1%" : "\(Int((fraction * 100).rounded()))%"
    }

    /// A plain description from the metadata alone, for when Sectr has no rule for the item.
    var metadataSummary: String? {
        var sentences: [String] = []
        if let app = disk?.app {
            var s = "\(app.name ?? name)\(app.version.map { " \($0)" } ?? ""), "
            s += app.category.map { "a \($0) app" } ?? "an app"
            s += app.fromAppStore ? " installed from the App Store." : "."
            sentences.append(s)
        } else if !contents.projectHints.isEmpty {
            sentences.append("It looks like " + contents.projectHints.prefix(2).joined(separator: ", and ") + ".")
        } else if let kind = disk?.kind, !isDirectory || kind.lowercased() != "folder" {
            sentences.append("A \(kind.lowercased()).")
        }
        if let first = contents.typeMix.first {
            var s = "Most of its size is \(first.label) (\(Self.percent(first.fraction)))"
            if contents.typeMix.count > 1 { s += ", then \(contents.typeMix[1].label) (\(Self.percent(contents.typeMix[1].fraction)))" }
            sentences.append(s + ".")
        }
        if let source = disk?.downloadedFrom { sentences.append("Downloaded from \(source).") }
        if let opened = disk?.lastOpened { sentences.append("Last opened \(opened.formatted(.relative(presentation: .named))).") }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// Metadata as short facts, for the prompt and for Sectr's own answer.
    var metadataLines: [String] {
        var lines: [String] = []
        if let kind = disk?.kind, kind.lowercased() != "folder" { lines.append("Kind: \(kind)") }
        if let app = disk?.app {
            var line = "App: \(app.name ?? app.identifier ?? name)"
            if let version = app.version { line += " \(version)" }
            if let category = app.category { line += ", category \(category)" }
            if app.fromAppStore { line += ", installed from the App Store" }
            lines.append(line)
            if let copyright = app.copyright { lines.append("Copyright: \(copyright)") }
            if let id = app.identifier { lines.append("Bundle identifier: \(id)") }
        }
        if !contents.projectHints.isEmpty {
            lines.append("Looks like: " + contents.projectHints.joined(separator: "; "))
        }
        if !contents.typeMix.isEmpty {
            lines.append("Its size is mostly: " + contents.typeMix.map { "\($0.label) \(Self.percent($0.fraction))" }.joined(separator: ", "))
        }
        if isDirectory && (contents.fileCount > 0 || contents.folderCount > 0) {
            lines.append("Contains \(contents.fileCount.formatted()) files in \(contents.folderCount.formatted()) folders\(contents.isPartial ? " (at least)" : "").")
        }
        if let newest = contents.newestChange { lines.append("Newest change inside: \(newest.formatted(.relative(presentation: .named)))") }
        if let opened = disk?.lastOpened { lines.append("Last opened: \(opened.formatted(.relative(presentation: .named)))") }
        if let created = disk?.created { lines.append("Created: \(created.formatted(date: .abbreviated, time: .omitted))") }
        if let source = disk?.downloadedFrom { lines.append("Downloaded from: \(source)") }
        return lines
    }

    /// The prompt: facts only, no sizes (the panel shows the real ones).
    var prompt: String {
        var lines = ["Item: \(name) (\(kindWord)) at \(displayPath)"]
        if isDirectory {
            var inside = itemCount > 0 ? "Inside: \(itemCount.formatted()) items." : "Inside:"
            if !largest.isEmpty {
                inside += " Largest: " + largest.map { "\($0.name) (\($0.isDirectory ? "folder" : "file"))" }.joined(separator: ", ")
            }
            lines.append(inside)
        }
        if let dominantPath { lines.append("Most of its size is in: \(dominantPath)") }
        lines.append(contentsOf: metadataLines)
        if let modified { lines.append("Last changed: \(modified.formatted(.relative(presentation: .named)))") }
        if isCloud { lines.append("It is synced with iCloud Drive or a cloud storage provider.") }
        if let known { lines.append("Sectr knows: \(known.note)") }
        if let dominantKnown, let dominantPath {
            lines.append("Sectr knows about \(dominantPath.split(separator: "/").last ?? ""): \(dominantKnown.note)")
        }
        if let bloatRule { lines.append("Sectr's developer-cache rules call it: \(bloatRule).") }
        if let protectionReason { lines.append("Sectr protects it from removal: it is \(protectionReason).") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Answers

struct ItemExplanation: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case appleIntelligence
        /// Sectr's rules; `hint` says how to get a fuller answer, when there is a way.
        case builtIn(hint: String?)
    }

    var summary: String
    var createdBy: String?
    /// nil when nothing is known about removing it.
    var verdict: KnownLocation.Verdict?
    var reason: String?
    var source: Source

    /// The model can make a verdict stricter, never looser: without a rule of Sectr's saying the item
    /// is rebuilt automatically, the most it can say is "check first". Protected places are always Keep.
    static func cap(_ modelVerdict: KnownLocation.Verdict, facts: ItemFacts) -> KnownLocation.Verdict {
        if facts.protectionReason != nil { return .keep }
        return min(modelVerdict, facts.builtInVerdict ?? .reviewFirst)
    }

    /// The answer from Sectr's rules alone.
    static func builtIn(_ facts: ItemFacts, hint: String?) -> ItemExplanation {
        let note = facts.known?.note
            ?? facts.dominantKnown.map { "Most of it is \(facts.dominantPath ?? "one item"): \($0.note)" }
            ?? facts.bloatRule.map { "Sectr recognises this as \($0)." }
        // Sectr's rule first, then what the metadata says (what it's made of, where it came from).
        let summary = [note, facts.metadataSummary].compactMap { $0 }.joined(separator: " ")
        return ItemExplanation(
            summary: summary.isEmpty ? "Sectr doesn't have a description for this item." : summary,
            createdBy: facts.known?.createdBy ?? facts.dominantKnown?.createdBy,
            verdict: facts.builtInVerdict,
            reason: facts.protectionReason.map { "Sectr protects it: it's \($0)." },
            source: .builtIn(hint: hint)
        )
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
@Generable
struct ModelExplanation {
    @Guide(description: "What this specific item holds and why it exists, in one or two plain sentences. Be concrete about the kind of data. Do not state sizes.")
    var summary: String
    @Guide(description: "The app, tool or part of macOS that creates it, in a few words. 'Unknown' if the facts don't say and you aren't sure.")
    var createdBy: String
    @Guide(description: "regenerates: rebuilt or re-downloaded on demand. reviewFirst: may hold the person's own data or settings. keep: macOS or an app needs it.")
    var removal: ModelRemoval
    @Guide(description: "What happens if it is removed, in under 25 words.")
    var reason: String
}

@available(macOS 26, *)
@Generable
enum ModelRemoval {
    case regenerates, reviewFirst, keep

    var verdict: KnownLocation.Verdict {
        switch self {
        case .regenerates: .regenerates
        case .reviewFirst: .reviewFirst
        case .keep: .keep
        }
    }
}
#endif

// MARK: - The explainer

/// Answers "What is this?" for one item at a time: with Apple Intelligence on this Mac when it's
/// available, otherwise from Sectr's own rules. Answers are kept for the session.
@MainActor
@Observable
final class ItemExplainer {
    enum Phase: Equatable {
        case idle
        case working
        case done(ItemExplanation)
    }

    private(set) var facts: ItemFacts?
    private(set) var phase: Phase = .idle
    /// The summary as it streams in.
    private(set) var partialSummary = ""

    @ObservationIgnored private var cache: [String: ItemExplanation] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    static let instructions = """
    You explain one item on a Mac's disk to its owner, inside a disk space app. \
    Use the facts given, plus general knowledge of macOS, apps and developer tools. \
    "Sectr knows" lines are reliable; build on them. Kind, App, Looks like, Its size is mostly, Downloaded from \
    and the dates are metadata read from the disk: base the description on them before guessing from names. \
    Be specific, plain and brief, with no marketing tone. \
    If the facts don't identify the item, say what its name and contents suggest and that you aren't certain. \
    Never invent sizes, dates, paths or app names you can't see in the facts. \
    Anything that may hold the person's own documents, photos, projects or virtual machines is reviewFirst.
    """

    var isOpen: Bool { facts != nil }

    func explain(_ facts: ItemFacts) {
        task?.cancel()
        self.facts = facts
        partialSummary = ""
        let key = "\(facts.diskPath)|\(facts.size / 50_000_000)"
        if let cached = cache[key] {
            phase = .done(cached)
            return
        }
        phase = .working
        task = Task { [weak self] in
            // The item's own metadata first; Spotlight can stall on a busy disk, so wait at most 1.5 s.
            let path = facts.diskPath
            let disk = await Self.firstOf({ await DiskMetadata.read(path: path) }, orAfter: .milliseconds(1500))
            guard let self, !Task.isCancelled, self.facts?.diskPath == facts.diskPath else { return }
            var enriched = facts
            enriched.disk = disk
            self.facts = enriched
            let (answer, keep) = await self.answer(enriched)
            guard !Task.isCancelled, self.facts?.diskPath == facts.diskPath else { return }
            if keep { self.cache[key] = answer }
            self.phase = .done(answer)
        }
    }

    /// The answer, and whether to keep it for the session (not when the model may be ready later).
    private func answer(_ facts: ItemFacts) async -> (ItemExplanation, Bool) {
        guard AppModel.Settings.isOn(AppModel.Settings.Key.appleIntelligence) else {
            return (.builtIn(facts, hint: nil), false)                 // turned off in Settings
        }
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return (await askModel(facts), true)
            case .unavailable(.appleIntelligenceNotEnabled):
                return (.builtIn(facts, hint: "Turn on Apple Intelligence in System Settings for a fuller answer."), true)
            case .unavailable(.modelNotReady):
                return (.builtIn(facts, hint: "Apple Intelligence is still getting ready. Try again in a little while."), false)
            default:
                break
            }
        }
        #endif
        return (.builtIn(facts, hint: nil), true)
    }

    /// The value of `work`, or nil once `limit` passes. A task group would wait for `work` regardless
    /// (Spotlight reads can't be cancelled), so this resumes on whichever finishes first.
    private static func firstOf<T: Sendable>(_ work: @escaping @Sendable () async -> T,
                                             orAfter limit: Duration) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = ResumeOnce(continuation)
            Task.detached { once.resume(await work()) }
            Task.detached { try? await Task.sleep(for: limit); once.resume(nil) }
        }
    }

    func close() {
        task?.cancel()
        task = nil
        facts = nil
        phase = .idle
        partialSummary = ""
    }

    #if canImport(FoundationModels)
    @available(macOS 26, *)
    private func askModel(_ facts: ItemFacts) async -> ItemExplanation {
        let session = LanguageModelSession(instructions: Self.instructions)
        do {
            var summary: String?, createdBy: String?, removal: ModelRemoval?, reason: String?
            for try await snapshot in session.streamResponse(to: facts.prompt, generating: ModelExplanation.self) {
                try Task.checkCancellation()
                summary = snapshot.content.summary ?? summary
                createdBy = snapshot.content.createdBy ?? createdBy
                removal = snapshot.content.removal ?? removal
                reason = snapshot.content.reason ?? reason
                if let summary { partialSummary = summary }
            }
            guard let summary, !summary.isEmpty else {
                return .builtIn(facts, hint: "Apple Intelligence couldn't describe this one.")
            }
            let wanted = removal?.verdict ?? .reviewFirst
            let verdict = ItemExplanation.cap(wanted, facts: facts)
            // If the verdict was made stricter, the model's reason no longer fits it.
            let finalReason: String? = verdict == wanted ? reason : {
                if let protection = facts.protectionReason { return "Sectr protects it: it's \(protection)." }
                if verdict == .reviewFirst, facts.bloatTier == .caution {
                    return "It can be downloaded or rebuilt again, but that can take a long time: check what's inside first."
                }
                return verdict == .reviewFirst
                    ? "Sectr can't confirm it's rebuilt automatically, so look inside before removing it."
                    : facts.known?.note
            }()
            let maker = createdBy.flatMap { $0.lowercased() == "unknown" || $0.isEmpty ? nil : $0 }
            return ItemExplanation(summary: summary, createdBy: maker ?? facts.known?.createdBy,
                                   verdict: verdict, reason: finalReason, source: .appleIntelligence)
        } catch is CancellationError {
            return .builtIn(facts, hint: nil)
        } catch {
            SectrLog.intelligence.error("What is this? failed: \(String(describing: error), privacy: .public)")
            return .builtIn(facts, hint: "Apple Intelligence couldn't answer this one.")
        }
    }
    #endif
}

/// Resumes a continuation exactly once, from whichever caller comes first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
