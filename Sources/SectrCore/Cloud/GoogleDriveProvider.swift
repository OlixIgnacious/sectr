import AuthenticationServices
import Foundation

public struct CloudChecksum: Sendable, Equatable {
    public let md5Hex: String?
    public let sha256Hex: String?
    public let remoteID: String

    public init(md5Hex: String? = nil, sha256Hex: String? = nil, remoteID: String) {
        self.md5Hex = md5Hex?.lowercased()
        self.sha256Hex = sha256Hex?.lowercased()
        self.remoteID = remoteID
    }
}

public struct GoogleDriveFileItem: Decodable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let size: String?
    public let quotaBytesUsed: String?
    public let parents: [String]?
    public let mimeType: String
    public let modifiedTime: String?
    public let sharedWithMe: Bool?
    public let md5Checksum: String?
    public let sha256Checksum: String?

    public var isFolder: Bool {
        mimeType == "application/vnd.google-apps.folder"
    }

    public var effectiveBytes: UInt64 {
        if isFolder { return 0 }
        if let q = quotaBytesUsed, let val = UInt64(q), val > 0 { return val }
        if let s = size, let val = UInt64(s) { return val }
        return 0
    }
}

public struct GoogleDriveListResponse: Decodable, Sendable {
    public let nextPageToken: String?
    public let files: [GoogleDriveFileItem]
}

public struct GoogleDriveScanResult: Sendable {
    public let snapshot: DiskSnapshot
    public let checksums: [NodeRef: CloudChecksum]
    public let driveForDesktopDetected: Bool
    public let requestCount: Int
}

public enum GoogleDriveAuthError: Error, LocalizedError, Sendable {
    case missingClientID
    case cancelled
    case missingAuthCode
    case tokenExchangeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "Enter a Google OAuth Desktop/macOS Client ID to sign in."
        case .cancelled:
            return "Google sign-in was cancelled."
        case .missingAuthCode:
            return "Authorization response did not include an auth code."
        case .tokenExchangeFailed(let msg):
            return "Token exchange failed: \(msg)"
        }
    }
}

/// Google Drive REST API v3 provider using OAuth 2.0 PKCE (`ASWebAuthenticationSession`)
/// and Keychain token persistence.
/// Note: `drive.metadata.readonly` is a Google restricted scope (unverified apps are capped at 100 test users).
public final class GoogleDriveProvider: StorageProvider, @unchecked Sendable {
    public static let scope = "https://www.googleapis.com/auth/drive.metadata.readonly"
    public static let keychainAccount = "google-drive-oauth-tokens"

    public let id = "google-drive"
    public let displayName = "Google Drive"
    public let capabilities: ProviderCapabilities = []

    private var tokens: GoogleDriveTokens
    private let session: URLSession

    public init(tokens: GoogleDriveTokens, session: URLSession = .shared) {
        self.tokens = tokens
        self.session = session
    }

    public static func detectDriveForDesktopDirectories(homeDirectory: String = NSHomeDirectory()) -> [String] {
        let cloudStorage = homeDirectory + "/Library/CloudStorage"
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: cloudStorage) else {
            return []
        }
        return items
            .filter { $0.hasPrefix("GoogleDrive-") }
            .map { cloudStorage + "/" + $0 }
    }

    public func scan(
        target: ScanTarget,
        options: ScanOptions = ScanOptions(),
        cancellation: ScanCancellationToken = ScanCancellationToken(),
        progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> DiskSnapshot {
        try await scanWithHashes(cancellation: cancellation, progress: progress).snapshot
    }

    public func scanWithHashes(
        cancellation: ScanCancellationToken = ScanCancellationToken(),
        progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> GoogleDriveScanResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        try await refreshTokenIfNeeded()

        var allFiles: [GoogleDriveFileItem] = []
        var pageToken: String?
        var requests = 0

        repeat {
            if cancellation.isCancelled { throw StorageProviderError.cancelled }

            var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var queryItems = [
                URLQueryItem(name: "pageSize", value: "1000"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
                URLQueryItem(name: "q", value: "trashed = false"),
                URLQueryItem(
                    name: "fields",
                    value: "nextPageToken,files(id,name,size,quotaBytesUsed,parents,mimeType,modifiedTime,sharedWithMe,md5Checksum,sha256Checksum)"
                )
            ]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            comps.queryItems = queryItems

            let (data, _) = try await performAuthorizedGETWithBackoff(url: comps.url!, cancellation: cancellation)
            requests += 1
            let page = try JSONDecoder().decode(GoogleDriveListResponse.self, from: data)
            allFiles.append(contentsOf: page.files)
            pageToken = page.nextPageToken

            let totalBytes = allFiles.reduce(0 as UInt64) { $0 &+ $1.effectiveBytes }
            progress(
                ScanProgress(
                    filesScanned: allFiles.count,
                    directoriesScanned: requests,
                    bytesScanned: totalBytes,
                    currentPath: "Google Drive (\(requests) pages, \(allFiles.count) items)",
                    isBackgroundThrottled: false
                )
            )
        } while pageToken != nil

        let built = Self.buildSnapshot(
            items: allFiles,
            duration: CFAbsoluteTimeGetCurrent() - startTime
        )
        let desktopDetected = !Self.detectDriveForDesktopDirectories().isEmpty

        return GoogleDriveScanResult(
            snapshot: built.snapshot,
            checksums: built.checksums,
            driveForDesktopDetected: desktopDetected,
            requestCount: requests
        )
    }

    private func performAuthorizedGETWithBackoff(
        url: URL,
        cancellation: ScanCancellationToken
    ) async throws -> (Data, HTTPURLResponse) {
        var delaySeconds: Double = 1.0
        for attempt in 0 ..< 5 {
            if cancellation.isCancelled { throw StorageProviderError.cancelled }
            var req = URLRequest(url: url)
            req.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            if http.statusCode == 401 && attempt == 0 {
                try await refreshTokenIfNeeded(force: true)
                continue
            }
            if (http.statusCode == 429 || http.statusCode >= 500) && attempt < 4 {
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? delaySeconds
                try await Task.sleep(for: .seconds(min(retryAfter, 16.0)))
                delaySeconds *= 2.0
                continue
            }
            if http.statusCode >= 400 {
                let body = String(data: data, encoding: .utf8) ?? ""
                throw NSError(
                    domain: "Sectr.GoogleDrive",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Drive API HTTP \(http.statusCode): \(body.prefix(200))"]
                )
            }
            return (data, http)
        }
        throw URLError(.timedOut)
    }

    private func refreshTokenIfNeeded(force: Bool = false) async throws {
        guard force || tokens.isExpired, let refreshToken = tokens.refreshToken else { return }
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "client_id=\(AWSSigV4Signer.awsPercentEncode(tokens.clientID))",
            "refresh_token=\(AWSSigV4Signer.awsPercentEncode(refreshToken))",
            "grant_type=refresh_token"
        ].joined(separator: "&")
        req.httpBody = Data(body.utf8)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode < 400 else {
            throw GoogleDriveAuthError.tokenExchangeFailed("Refresh rejected")
        }
        struct RefreshPayload: Decodable {
            let access_token: String
            let expires_in: Int
        }
        let decoded = try JSONDecoder().decode(RefreshPayload.self, from: data)
        tokens.accessToken = decoded.access_token
        tokens.expiresAt = Date().addingTimeInterval(TimeInterval(decoded.expires_in))
        try? KeychainStore.save(tokens, account: Self.keychainAccount)
    }

    // MARK: - Interactive OAuth 2.0 PKCE

    @MainActor
    public static func authorizeInteractive(clientID: String, redirectScheme: String) async throws -> GoogleDriveTokens {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { throw GoogleDriveAuthError.missingClientID }

        let pkce = PKCEPair.generate()
        let redirectURI = "\(redirectScheme):/oauth2redirect"
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: pkce.codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let provider = PresentationProvider()
            let session = ASWebAuthenticationSession(url: comps.url!, callbackURLScheme: redirectScheme) { url, error in
                _ = provider
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: GoogleDriveAuthError.cancelled)
                } else if let error {
                    continuation.resume(throwing: error)
                } else if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: GoogleDriveAuthError.missingAuthCode)
                }
            }
            session.presentationContextProvider = provider
            session.prefersEphemeralWebBrowserSession = false
            session.start()
        }

        let callbackComps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)
        guard let code = callbackComps?.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw GoogleDriveAuthError.missingAuthCode
        }

        var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "client_id=\(AWSSigV4Signer.awsPercentEncode(trimmedID))",
            "code=\(AWSSigV4Signer.awsPercentEncode(code))",
            "code_verifier=\(AWSSigV4Signer.awsPercentEncode(pkce.codeVerifier))",
            "redirect_uri=\(AWSSigV4Signer.awsPercentEncode(redirectURI))",
            "grant_type=authorization_code"
        ].joined(separator: "&")
        tokenReq.httpBody = Data(body.utf8)

        let (data, resp) = try await URLSession.shared.data(for: tokenReq)
        guard let http = resp as? HTTPURLResponse, http.statusCode < 400 else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP error"
            throw GoogleDriveAuthError.tokenExchangeFailed(msg)
        }
        struct TokenResponse: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Int
        }
        let payload = try JSONDecoder().decode(TokenResponse.self, from: data)
        let tokens = GoogleDriveTokens(
            accessToken: payload.access_token,
            refreshToken: payload.refresh_token,
            expiresAt: Date().addingTimeInterval(TimeInterval(payload.expires_in)),
            clientID: trimmedID
        )
        try KeychainStore.save(tokens, account: keychainAccount)
        return tokens
    }

    // MARK: - Tree Reconstruction

    /// Reconstructs the Google Drive hierarchy into a `DiskSnapshot`, routing parentless
    /// or `sharedWithMe` items into a dedicated `"Shared with me"` folder and guarding against cycles.
    public static func buildSnapshot(
        items: [GoogleDriveFileItem],
        duration: Double = 0
    ) -> (snapshot: DiskSnapshot, checksums: [NodeRef: CloudChecksum]) {
        let arenaID = UUID()
        let builder = FileTreeArenaBuilder(rootName: "Google Drive", initialNodeCapacity: max(64, items.count + 16))

        var byID: [String: GoogleDriveFileItem] = [:]
        byID.reserveCapacity(items.count)
        for item in items {
            byID[item.id] = item
        }

        let sharedBucketID = "__sectr_shared_with_me__"
        let myDriveSyntheticRootID = "__sectr_my_drive_root__"

        var childrenByParent: [String: [GoogleDriveFileItem]] = [:]
        var sharedBucketItems: [GoogleDriveFileItem] = []

        for item in items {
            let parentID = item.parents?.first
            if item.sharedWithMe == true && (parentID == nil || byID[parentID!] == nil) {
                sharedBucketItems.append(item)
            } else if let p = parentID, byID[p] != nil {
                childrenByParent[p, default: []].append(item)
            } else {
                // Top-level My Drive items (parent is Google's opaque root ID not returned in files.list)
                // or orphaned items.
                if item.sharedWithMe == true {
                    sharedBucketItems.append(item)
                } else {
                    childrenByParent[myDriveSyntheticRootID, default: []].append(item)
                }
            }
        }

        var visitedIDs = Set<String>()
        var rawHashes: [(preIdx: Int32, checksum: CloudChecksum)] = []

        func appendBatch(parentNodeIdx: Int32, list: [GoogleDriveFileItem], includeSharedFolder: Bool) -> [(item: GoogleDriveFileItem, childDirIdx: Int32)] {
            var entries: [PendingEntry] = []
            var batchBytes: [UInt8] = []
            var dirPairs: [(Int, GoogleDriveFileItem)] = []
            var hashPairs: [(Int, CloudChecksum)] = []

            if includeSharedFolder {
                let utf8 = Array("Shared with me".utf8)
                batchBytes.append(contentsOf: utf8)
                entries.append(
                    PendingEntry(
                        nameStartInBatch: 0,
                        nameLength: UInt16(utf8.count),
                        allocatedSize: 0,
                        logicalSize: 0,
                        modTime: 0,
                        flags: [.isDirectory, .isDataless]
                    )
                )
            }

            for item in list {
                if item.isFolder && visitedIDs.contains(item.id) { continue }
                if item.isFolder { visitedIDs.insert(item.id) }

                let start = batchBytes.count
                let utf8 = Array(item.name.utf8)
                batchBytes.append(contentsOf: utf8)
                let batchIdx = entries.count
                let bytes = item.effectiveBytes
                let mod = parseISO8601(item.modifiedTime)

                entries.append(
                    PendingEntry(
                        nameStartInBatch: start,
                        nameLength: UInt16(clamping: utf8.count),
                        allocatedSize: bytes,
                        logicalSize: bytes,
                        modTime: mod,
                        flags: item.isFolder ? [.isDirectory, .isDataless] : [.isDataless]
                    )
                )
                if item.isFolder {
                    dirPairs.append((batchIdx, item))
                } else if item.md5Checksum != nil || item.sha256Checksum != nil {
                    hashPairs.append((batchIdx, CloudChecksum(md5Hex: item.md5Checksum, sha256Hex: item.sha256Checksum, remoteID: item.id)))
                }
            }

            guard !entries.isEmpty else { return [] }
            let (firstIdx, createdDirs) = builder.appendDirectoryBatch(
                parentIdx: parentNodeIdx,
                entries: entries,
                batchNameBytes: batchBytes
            )
            if firstIdx >= 0 {
                for (offset, cs) in hashPairs {
                    rawHashes.append((firstIdx + Int32(offset), cs))
                }
            }

            var out: [(GoogleDriveFileItem, Int32)] = []
            let dirOffset = includeSharedFolder ? 1 : 0
            for (i, pair) in dirPairs.enumerated() {
                if dirOffset + i < createdDirs.count {
                    out.append((pair.1, createdDirs[dirOffset + i]))
                }
            }
            if includeSharedFolder, let sharedIdx = createdDirs.first {
                // Return sentinel via queue handling below
                _ = sharedIdx
            }
            return out
        }

        let hasShared = !sharedBucketItems.isEmpty
        var queue: [(driveID: String, nodeIdx: Int32)] = []

        // Build root level
        let rootList = childrenByParent[myDriveSyntheticRootID, default: []]
        let rootDirs = appendBatch(parentNodeIdx: 0, list: rootList, includeSharedFolder: hasShared)
        if hasShared {
            // Shared with me is always the first child directory at index 1 under root 0.
            let sharedIdx: Int32 = 1
            childrenByParent[sharedBucketID] = sharedBucketItems
            queue.append((sharedBucketID, sharedIdx))
        }
        for (item, idx) in rootDirs {
            queue.append((item.id, idx))
        }

        var head = 0
        while head < queue.count {
            let (driveID, nodeIdx) = queue[head]
            head += 1
            let kids = childrenByParent[driveID, default: []]
            guard !kids.isEmpty else { continue }
            let nextDirs = appendBatch(parentNodeIdx: nodeIdx, list: kids, includeSharedFolder: false)
            for (item, idx) in nextDirs {
                queue.append((item.id, idx))
            }
        }

        let finalized = builder.finalize(
            arenaID: arenaID,
            metadataBase: SnapshotMetadata(
                rootDisplayPath: "gdrive://",
                scanRootPath: "gdrive://",
                fdaGranted: true,
                isFullDataVolume: false,
                scanDurationSeconds: duration
            ),
            enableCloneAccounting: false
        )

        var checksumMap: [NodeRef: CloudChecksum] = [:]
        for item in rawHashes {
            let newIdx = finalized.compactionRemap[Int(item.preIdx)]
            if newIdx >= 0 {
                checksumMap[NodeRef(arenaID: arenaID, index: newIdx)] = item.checksum
            }
        }

        return (finalized.snapshot, checksumMap)
    }

    private static func parseISO8601(_ str: String?) -> UInt32 {
        guard let str else { return 0 }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: str) { return UInt32(max(0, d.timeIntervalSince1970)) }
        fmt.formatOptions = [.withInternetDateTime]
        if let d = fmt.date(from: str) { return UInt32(max(0, d.timeIntervalSince1970)) }
        return 0
    }
}

@MainActor
private final class PresentationProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
    }
}
