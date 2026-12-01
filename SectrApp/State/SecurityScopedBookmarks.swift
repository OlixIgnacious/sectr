import Foundation
import Observation

public struct GrantedBookmark: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let displayName: String

    public init(url: URL) {
        self.id = url.path
        self.url = url
        self.displayName = FileManager.default.displayName(atPath: url.path)
    }
}

/// Manages macOS App Sandbox security-scoped bookmarks so user-selected folders/volumes stay accessible across launches.
@Observable
@MainActor
public final class SecurityScopedBookmarkManager {
    public private(set) var grantedLocations: [GrantedBookmark] = []
    private var activeURLs: [String: URL] = [:]
    private let defaultsKey = "sectr.appStore.securityBookmarks"

    public init() {}

    public func restoreSavedBookmarks() {
        guard let stored = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data] else {
            grantedLocations = []
            return
        }

        var refreshed: [String: Data] = [:]
        var restored: [GrantedBookmark] = []

        for (path, data) in stored.sorted(by: { $0.key < $1.key }) {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                continue
            }
            if url.startAccessingSecurityScopedResource() {
                activeURLs[url.path] = url
                if isStale, let updated = try? url.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    refreshed[url.path] = updated
                } else {
                    refreshed[path] = data
                }
                restored.append(GrantedBookmark(url: url))
            }
        }

        UserDefaults.standard.set(refreshed, forKey: defaultsKey)
        grantedLocations = restored
    }

    @discardableResult
    public func saveAndActivate(url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        if let bookmarkData = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            var stored = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data]) ?? [:]
            stored[url.path] = bookmarkData
            UserDefaults.standard.set(stored, forKey: defaultsKey)
        }
        activeURLs[url.path] = url
        if !grantedLocations.contains(where: { $0.id == url.path }) {
            grantedLocations.append(GrantedBookmark(url: url))
            grantedLocations.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
        return accessed || FileManager.default.isReadableFile(atPath: url.path)
    }

    public func ensureAccess(for url: URL) {
        if activeURLs[url.path] != nil { return }
        // Check if an ancestor URL already holds an active security-scoped token.
        let path = url.path
        if activeURLs.keys.contains(where: { prefix in
            prefix == "/" || path == prefix || path.hasPrefix(prefix + "/")
        }) {
            return
        }
        if url.startAccessingSecurityScopedResource() {
            activeURLs[url.path] = url
        }
    }

    public func removeBookmark(path: String) {
        if let active = activeURLs.removeValue(forKey: path) {
            active.stopAccessingSecurityScopedResource()
        }
        var stored = (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data]) ?? [:]
        stored.removeValue(forKey: path)
        UserDefaults.standard.set(stored, forKey: defaultsKey)
        grantedLocations.removeAll { $0.id == path }
    }
}
