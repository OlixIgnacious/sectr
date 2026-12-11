// Probe the on-device model with Sectr-style facts before wiring a feature into the app.
//
//   cp .claude/skills/apple-intelligence-feature/scripts/probe.swift $SCRATCH/main.swift
//   (edit the facts, instructions and Generable type below)
//   swiftc -O $SCRATCH/main.swift -o $SCRATCH/probe && $SCRATCH/probe
//
// Compile it as main.swift (top-level await). It prints availability, the model variant and context size,
// each answer with timing, and whether every size or percentage in it was copied from the facts.
import Foundation
import FoundationModels

@Generable
struct Answer {
    @Guide(description: "What this item holds and why it exists, in one or two plain sentences. Do not state sizes.")
    var summary: String
    @Guide(description: "regenerates: rebuilt on demand. reviewFirst: may hold the person's own data. keep: macOS or an app needs it.")
    var removal: Removal
}

@Generable
enum Removal { case regenerates, reviewFirst, keep }

let instructions = """
You explain one item on a Mac's disk to its owner, inside a disk space app. Use the facts given. \
"Sectr knows" lines are reliable. Never invent sizes, dates, paths or app names.
"""

// One case per item you want to try. Include an ungrounded one: that's where models invent things.
let cases = [
    """
    Item: DerivedData (folder) at ~/Library/Developer/Xcode/DerivedData
    Sectr knows: Xcode's build products, indexes and logs for each project. Xcode rebuilds it when you next build.
    """,
    """
    Item: com.example.App (folder) at ~/Library/Containers/com.example.App
    Inside: 37 items. Largest: Data (folder)
    """,
]
// Figures the answers may use (sizes, percentages), exactly as written in the facts. Empty: any figure fails.
let allowedFigures: Set<String> = []

let model = SystemLanguageModel.default
print("availability:", model.availability)
if #available(macOS 27, *) { print("variant:", model.variant.displayName, "context:", model.contextSize) }
guard model.isAvailable else { exit(0) }

let figure = try! NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?\s*(?:%|percent\b|[KMGTP]B\b)"#, options: [.caseInsensitive])
func canonical(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "percent", with: "%") }

for facts in cases {
    let session = LanguageModelSession(instructions: instructions)
    let start = Date()
    let r = try await session.respond(to: facts, generating: Answer.self, options: GenerationOptions(temperature: 0.4))
    let text = r.content.summary
    let found = figure.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { canonical((text as NSString).substring(with: $0.range)) }
    let grounded = found.allSatisfy { allowedFigures.map(canonical).contains($0) }
    print("--- \(String(format: "%.1fs", Date().timeIntervalSince(start))) \(grounded ? "figures OK" : "INVENTED FIGURES \(found)")")
    print(" removal:", r.content.removal)
    print(" summary:", text)
}
