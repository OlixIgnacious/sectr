import Foundation
import Testing
@testable import SectrCore

@Suite("Known locations: Sectr's own answers to \"What is this?\"")
struct KnownLocationsTests {
    let home = "/Users/demo"

    private func match(_ path: String, directory: Bool = true,
                       apps: [String: String] = [:]) -> KnownLocation? {
        KnownLocations.match(path: path, isDirectory: directory, homeDirectory: home, appName: { apps[$0] })
    }

    @Test("Rebuildable developer data regenerates")
    func developerCaches() {
        for path in [home + "/Library/Developer/Xcode/DerivedData", home + "/Library/Caches",
                     home + "/Projects/web/node_modules", home + "/.ollama/models", home + "/.npm"] {
            #expect(match(path)?.verdict == .regenerates, "\(path)")
        }
    }

    @Test("macOS and the person's own data are kept")
    func keeps() {
        for path in ["/System", "/System/Library/Frameworks", "/private/var/vm", "/Library", home,
                     home + "/Library", home + "/Documents", home + "/Library/Mobile Documents",
                     home + "/Pictures/Photos Library.photoslibrary", home + "/code/app/.git"] {
            #expect(match(path)?.verdict == .keep, "\(path): \(String(describing: match(path)))")
        }
    }

    @Test("Virtual machines and app data are never called rebuildable")
    func reviewFirst() {
        let vm = match(home + "/Library/Containers/com.utmapp.UTM/Data/Documents/Windows.utm")
        #expect(vm?.verdict == .reviewFirst)
        #expect(vm?.note.contains("virtual machine") == true)
        #expect(match(home + "/Library/Application Support/Slack")?.verdict == .reviewFirst)
    }

    @Test("A container names its installed app, or says it may be left over")
    func containers() {
        let installed = match(home + "/Library/Containers/com.utmapp.UTM", apps: ["com.utmapp.UTM": "UTM"])
        #expect(installed?.createdBy == "UTM")
        #expect(installed?.note.hasPrefix("UTM's sandboxed data") == true)
        let orphan = match(home + "/Library/Containers/com.example.Gone")
        #expect(orphan?.note.contains("left over") == true)
        #expect(orphan?.verdict == .reviewFirst)
    }

    @Test("Whole-disk paths through the Data volume match the same rules")
    func dataVolumeSpelling() {
        #expect(match("/System/Volumes/Data" + home + "/Library/Caches")?.verdict == .regenerates)
    }

    @Test("Ordinary folders have no built-in answer")
    func unknown() {
        #expect(match(home + "/Projects/holiday-photos") == nil)
        #expect(match("/Applications/Utilities") == nil)
    }

    @Test("Verdicts order from most to least permissive")
    func ordering() {
        #expect(KnownLocation.Verdict.keep < .reviewFirst)
        #expect(KnownLocation.Verdict.reviewFirst < .regenerates)
        #expect(min(KnownLocation.Verdict.regenerates, .keep) == .keep)
    }
}
