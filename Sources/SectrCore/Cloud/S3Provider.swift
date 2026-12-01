import CryptoKit
import Foundation

// MARK: - AWS Signature Version 4 Signer

public enum AWSSigV4Signer {
    public static let emptyPayloadSHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    public struct SignedOutput: Sendable {
        public let amzDate: String
        public let canonicalRequest: String
        public let stringToSign: String
        public let signature: String
        public let authorizationHeader: String
    }

    /// Signs a request using AWS Signature Version 4 with `CryptoKit` (`HMAC<SHA256>`).
    /// Supports standard S3 regions, IDrive e2, and Cloudflare R2 (`region = "auto"`).
    public static func sign(
        method: String,
        url: URL,
        region: String,
        service: String = "s3",
        accessKeyID: String,
        secretAccessKey: String,
        payloadSHA256: String = emptyPayloadSHA256,
        additionalHeaders: [String: String] = [:],
        date: Date = Date()
    ) -> SignedOutput {
        let amzDate = formatAMZDate(date)
        let dateStamp = String(amzDate.prefix(8))

        let host = url.port.map { "\(url.host ?? ""):\($0)" } ?? (url.host ?? "")
        var headersToSign: [String: String] = [
            "host": host,
            "x-amz-content-sha256": payloadSHA256,
            "x-amz-date": amzDate
        ]
        for (k, v) in additionalHeaders {
            headersToSign[k.lowercased()] = v.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let sortedHeaderKeys = headersToSign.keys.sorted()
        let canonicalHeaders = sortedHeaderKeys
            .map { "\($0):\(headersToSign[$0]!)\n" }
            .joined()
        let signedHeaders = sortedHeaderKeys.joined(separator: ";")

        let canonicalURI = awsEncodePath(url.path.isEmpty ? "/" : url.path)
        let canonicalQuery = buildCanonicalQuery(url: url)

        let canonicalRequest = [
            method.uppercased(),
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadSHA256
        ].joined(separator: "\n")

        let canonicalReqHash = SHA256.hash(data: Data(canonicalRequest.utf8))
            .map { String(format: "%02x", $0) }
            .joined()

        let scope = "\(dateStamp)/\(region)/\(service)/aws4_request"
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            scope,
            canonicalReqHash
        ].joined(separator: "\n")

        let kDate = hmac(key: Data(("AWS4" + secretAccessKey).utf8), data: Data(dateStamp.utf8))
        let kRegion = hmac(key: kDate, data: Data(region.utf8))
        let kService = hmac(key: kRegion, data: Data(service.utf8))
        let kSigning = hmac(key: kService, data: Data("aws4_request".utf8))
        let sigData = hmac(key: kSigning, data: Data(stringToSign.utf8))
        let signature = sigData.map { String(format: "%02x", $0) }.joined()

        let authHeader = "AWS4-HMAC-SHA256 Credential=\(accessKeyID)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        return SignedOutput(
            amzDate: amzDate,
            canonicalRequest: canonicalRequest,
            stringToSign: stringToSign,
            signature: signature,
            authorizationHeader: authHeader
        )
    }

    public static func buildURLRequest(
        method: String = "GET",
        url: URL,
        credentials: S3Credentials,
        date: Date = Date()
    ) -> URLRequest {
        let signed = sign(
            method: method,
            url: url,
            region: credentials.region,
            service: "s3",
            accessKeyID: credentials.accessKeyID,
            secretAccessKey: credentials.secretAccessKey,
            date: date
        )
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(signed.amzDate, forHTTPHeaderField: "x-amz-date")
        req.setValue(emptyPayloadSHA256, forHTTPHeaderField: "x-amz-content-sha256")
        req.setValue(signed.authorizationHeader, forHTTPHeaderField: "Authorization")
        return req
    }

    private static func hmac(key: Data, data: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: symKey)
        return Data(mac)
    }

    private static func formatAMZDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .iso8601)
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return fmt.string(from: date)
    }

    private static func buildCanonicalQuery(url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, !items.isEmpty else {
            return ""
        }
        let encoded: [(String, String)] = items.map { item in
            (awsPercentEncode(item.name), awsPercentEncode(item.value ?? ""))
        }
        return encoded
            .sorted { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                return lhs.1 < rhs.1
            }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
    }

    private static func awsEncodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map { awsPercentEncode(String($0)) }
            .joined(separator: "/")
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    public static func awsPercentEncode(_ input: String) -> String {
        input.addingPercentEncoding(withAllowedCharacters: unreserved) ?? input
    }
}

// MARK: - S3 / Cloudflare R2 / IDrive e2 Storage Provider

public struct S3HiddenBillingReport: Sendable, Equatable {
    public let incompleteMultipartCount: Int
    public let nonCurrentVersionCount: Int
    public let nonCurrentVersionBytes: UInt64

    public init(incompleteMultipartCount: Int, nonCurrentVersionCount: Int, nonCurrentVersionBytes: UInt64) {
        self.incompleteMultipartCount = incompleteMultipartCount
        self.nonCurrentVersionCount = nonCurrentVersionCount
        self.nonCurrentVersionBytes = nonCurrentVersionBytes
    }
}

public struct S3ScanResult: Sendable {
    public let snapshot: DiskSnapshot
    public let singlePartETags: [NodeRef: String] // MD5 hex ETag for non-multipart objects
    public let hiddenBilling: S3HiddenBillingReport
}

/// Native S3-compatible provider (IDrive e2, Cloudflare R2 `region=auto`, AWS S3)
/// using flat `ListObjectsV2` (no delimiter) reconstructed into a local `DiskSnapshot` tree.
public final class S3Provider: StorageProvider, @unchecked Sendable {
    public let id: String
    public let displayName: String
    public let capabilities: ProviderCapabilities = []

    private let credentials: S3Credentials
    private let session: URLSession

    public init(credentials: S3Credentials, session: URLSession = .shared) {
        self.credentials = credentials
        self.id = "s3-\(credentials.bucket)"
        self.displayName = "\(credentials.providerLabel): \(credentials.bucket)"
        self.session = session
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
    ) async throws -> S3ScanResult {
        let startTime = CFAbsoluteTimeGetCurrent()
        var allObjects: [S3Object] = []
        var continuationToken: String?
        var pageCount = 0

        repeat {
            if cancellation.isCancelled { throw StorageProviderError.cancelled }
            let url = try buildBucketURL(queryItems: buildListV2Query(continuationToken: continuationToken))
            let req = AWSSigV4Signer.buildURLRequest(url: url, credentials: credentials)
            let (data, response) = try await session.data(for: req)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                let body = String(data: data, encoding: .utf8) ?? ""
                throw NSError(
                    domain: "Sectr.S3Provider",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "S3 HTTP \(http.statusCode): \(body.prefix(200))"]
                )
            }

            let parsed = S3XMLParser.parseListObjectsV2(data)
            allObjects.append(contentsOf: parsed.objects)
            continuationToken = parsed.isTruncated ? parsed.nextContinuationToken : nil
            pageCount += 1

            let bytesSoFar = allObjects.reduce(0 as UInt64) { $0 &+ $1.size }
            progress(
                ScanProgress(
                    filesScanned: allObjects.count,
                    directoriesScanned: pageCount,
                    bytesScanned: bytesSoFar,
                    currentPath: "s3://\(credentials.bucket) (page \(pageCount))",
                    isBackgroundThrottled: false
                )
            )
        } while continuationToken != nil

        // Best-effort probe for hidden billed storage (incomplete multipart uploads & non-current versions).
        let hiddenReport = await probeHiddenBilledStorage(cancellation: cancellation)

        let built = Self.buildSnapshot(
            bucket: credentials.bucket,
            objects: allObjects,
            duration: CFAbsoluteTimeGetCurrent() - startTime
        )
        return S3ScanResult(
            snapshot: built.snapshot,
            singlePartETags: built.singlePartETags,
            hiddenBilling: hiddenReport
        )
    }

    public func buildBucketURL(queryItems: [URLQueryItem]) throws -> URL {
        var rawBase = credentials.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawBase.hasPrefix("http://") && !rawBase.hasPrefix("https://") {
            rawBase = "https://" + rawBase
        }
        guard var components = URLComponents(string: rawBase) else {
            throw NSError(domain: "Sectr.S3Provider", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid S3 endpoint URL"])
        }

        if credentials.usePathStyle {
            let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
            components.path = "\(basePath)/\(credentials.bucket)"
        } else {
            if let host = components.host, !host.hasPrefix(credentials.bucket + ".") {
                components.host = "\(credentials.bucket).\(host)"
            }
            if components.path.isEmpty {
                components.path = "/"
            }
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw NSError(domain: "Sectr.S3Provider", code: -1, userInfo: [NSLocalizedDescriptionKey: "Could not construct bucket URL"])
        }
        return url
    }

    private func buildListV2Query(continuationToken: String?) -> [URLQueryItem] {
        var items = [
            URLQueryItem(name: "list-type", value: "2"),
            URLQueryItem(name: "max-keys", value: "1000")
        ]
        if let token = continuationToken {
            items.append(URLQueryItem(name: "continuation-token", value: token))
        }
        return items
    }

    private func probeHiddenBilledStorage(cancellation: ScanCancellationToken) async -> S3HiddenBillingReport {
        if cancellation.isCancelled {
            return S3HiddenBillingReport(incompleteMultipartCount: 0, nonCurrentVersionCount: 0, nonCurrentVersionBytes: 0)
        }

        var multipartCount = 0
        if let uploadsURL = try? buildBucketURL(queryItems: [URLQueryItem(name: "uploads", value: "")]) {
            let req = AWSSigV4Signer.buildURLRequest(url: uploadsURL, credentials: credentials)
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                multipartCount = S3XMLParser.parseMultipartUploadsCount(data)
            }
        }

        var nonCurrentCount = 0
        var nonCurrentBytes: UInt64 = 0
        if let versionsURL = try? buildBucketURL(queryItems: [
            URLQueryItem(name: "versions", value: ""),
            URLQueryItem(name: "max-keys", value: "1000")
        ]) {
            let req = AWSSigV4Signer.buildURLRequest(url: versionsURL, credentials: credentials)
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                let parsed = S3XMLParser.parseNonCurrentVersions(data)
                nonCurrentCount = parsed.count
                nonCurrentBytes = parsed.bytes
            }
        }

        return S3HiddenBillingReport(
            incompleteMultipartCount: multipartCount,
            nonCurrentVersionCount: nonCurrentCount,
            nonCurrentVersionBytes: nonCurrentBytes
        )
    }

    /// Reconstructs a hierarchical `DiskSnapshot` from flat `ListObjectsV2` keys.
    public static func buildSnapshot(
        bucket: String,
        objects: [S3Object],
        duration: Double = 0
    ) -> (snapshot: DiskSnapshot, singlePartETags: [NodeRef: String]) {
        let arenaID = UUID()
        let builder = FileTreeArenaBuilder(rootName: bucket, initialNodeCapacity: max(64, objects.count + 32))

        // Group directory children & files by parent segment array so appendDirectoryBatch runs once per dir.
        var childDirsByParent: [[String]: Set<String>] = [:]
        var filesByParent: [[String]: [(name: String, obj: S3Object)]] = [:]

        for obj in objects {
            let parts = obj.key.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if obj.key.hasSuffix("/") {
                // Explicit empty directory marker
                for i in 0 ..< parts.count {
                    let parent = Array(parts[0 ..< i])
                    childDirsByParent[parent, default: []].insert(parts[i])
                }
            } else if let fileName = parts.last {
                let dirParts = Array(parts.dropLast())
                for i in 0 ..< dirParts.count {
                    let parent = Array(dirParts[0 ..< i])
                    childDirsByParent[parent, default: []].insert(dirParts[i])
                }
                filesByParent[dirParts, default: []].append((fileName, obj))
            }
        }

        var rawETagByPreIdx: [(preIdx: Int32, etag: String)] = []
        var queue: [(segments: [String], nodeIdx: Int32)] = [([], 0)]
        var head = 0

        while head < queue.count {
            let (segs, nodeIdx) = queue[head]
            head += 1

            let subDirs = Array(childDirsByParent[segs, default: []]).sorted()
            let files = filesByParent[segs, default: []]

            var entries: [PendingEntry] = []
            var batchBytes: [UInt8] = []
            entries.reserveCapacity(subDirs.count + files.count)

            for dirName in subDirs {
                let start = batchBytes.count
                let utf8 = Array(dirName.utf8)
                batchBytes.append(contentsOf: utf8)
                entries.append(
                    PendingEntry(
                        nameStartInBatch: start,
                        nameLength: UInt16(clamping: utf8.count),
                        allocatedSize: 0,
                        logicalSize: 0,
                        modTime: 0,
                        flags: [.isDirectory]
                    )
                )
            }

            var fileBatchOffsets: [(offsetInBatch: Int, etag: String)] = []
            for file in files {
                let start = batchBytes.count
                let utf8 = Array(file.name.utf8)
                batchBytes.append(contentsOf: utf8)
                let batchOffset = entries.count
                entries.append(
                    PendingEntry(
                        nameStartInBatch: start,
                        nameLength: UInt16(clamping: utf8.count),
                        allocatedSize: file.obj.size,
                        logicalSize: file.obj.size,
                        modTime: file.obj.modTime,
                        flags: [.isDataless]
                    )
                )
                if let cleanMD5 = file.obj.singlePartMD5Hex {
                    fileBatchOffsets.append((batchOffset, cleanMD5))
                }
            }

            if !entries.isEmpty {
                let (firstIdx, createdDirs) = builder.appendDirectoryBatch(
                    parentIdx: nodeIdx,
                    entries: entries,
                    batchNameBytes: batchBytes
                )
                for (i, dirName) in subDirs.enumerated() {
                    queue.append((segs + [dirName], createdDirs[i]))
                }
                if firstIdx >= 0 {
                    for item in fileBatchOffsets {
                        rawETagByPreIdx.append((firstIdx + Int32(item.offsetInBatch), item.etag))
                    }
                }
            }
        }

        let finalized = builder.finalize(
            arenaID: arenaID,
            metadataBase: SnapshotMetadata(
                rootDisplayPath: "s3://\(bucket)",
                scanRootPath: "s3://\(bucket)",
                fdaGranted: true,
                isFullDataVolume: false,
                scanDurationSeconds: duration
            ),
            enableCloneAccounting: false
        )

        var etagMap: [NodeRef: String] = [:]
        for item in rawETagByPreIdx {
            let newIdx = finalized.compactionRemap[Int(item.preIdx)]
            if newIdx >= 0 {
                etagMap[NodeRef(arenaID: arenaID, index: newIdx)] = item.etag
            }
        }

        return (finalized.snapshot, etagMap)
    }
}

// MARK: - S3 XML Response Models & Parser

public struct S3Object: Sendable, Equatable {
    public let key: String
    public let size: UInt64
    public let modTime: UInt32
    public let eTag: String?

    /// Returns a lowercase 32-char MD5 hex string ONLY if this is a single-part upload
    /// (multipart ETags contain a hyphen like `d41d8cd98f00b204e9800998ecf8427e-4` and are NOT file MD5s).
    public var singlePartMD5Hex: String? {
        guard let raw = eTag else { return nil }
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
        guard cleaned.count == 32, !cleaned.contains("-"),
              cleaned.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        return cleaned
    }
}

public enum S3XMLParser {
    public struct ListV2Page: Sendable {
        public let objects: [S3Object]
        public let isTruncated: Bool
        public let nextContinuationToken: String?
    }

    public static func parseListObjectsV2(_ data: Data) -> ListV2Page {
        let delegate = ListV2Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return ListV2Page(
            objects: delegate.objects,
            isTruncated: delegate.isTruncated,
            nextContinuationToken: delegate.nextToken
        )
    }

    public static func parseMultipartUploadsCount(_ data: Data) -> Int {
        let delegate = MultipartDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.uploadCount
    }

    public static func parseNonCurrentVersions(_ data: Data) -> (count: Int, bytes: UInt64) {
        let delegate = VersionsDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return (delegate.nonCurrentCount, delegate.nonCurrentBytes)
    }

    private final class ListV2Delegate: NSObject, XMLParserDelegate {
        var objects: [S3Object] = []
        var isTruncated = false
        var nextToken: String?

        private var inContents = false
        private var currentElement = ""
        private var textBuffer = ""

        private var key = ""
        private var size: UInt64 = 0
        private var modTime: UInt32 = 0
        private var eTag: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            currentElement = elementName
            textBuffer = ""
            if elementName == "Contents" {
                inContents = true
                key = ""
                size = 0
                modTime = 0
                eTag = nil
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            textBuffer += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if inContents {
                switch elementName {
                case "Key": key = textBuffer
                case "Size": size = UInt64(trimmed) ?? 0
                case "ETag": eTag = trimmed
                case "LastModified": modTime = parseISO8601Seconds(trimmed)
                case "Contents":
                    objects.append(S3Object(key: key, size: size, modTime: modTime, eTag: eTag))
                    inContents = false
                default: break
                }
            } else {
                switch elementName {
                case "IsTruncated": isTruncated = (trimmed.lowercased() == "true")
                case "NextContinuationToken": if !trimmed.isEmpty { nextToken = trimmed }
                default: break
                }
            }
            textBuffer = ""
        }
    }

    private final class MultipartDelegate: NSObject, XMLParserDelegate {
        var uploadCount = 0
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName == "Upload" { uploadCount += 1 }
        }
    }

    private final class VersionsDelegate: NSObject, XMLParserDelegate {
        var nonCurrentCount = 0
        var nonCurrentBytes: UInt64 = 0

        private var inVersion = false
        private var isLatest = false
        private var size: UInt64 = 0
        private var buffer = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            buffer = ""
            if elementName == "Version" {
                inVersion = true
                isLatest = false
                size = 0
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            buffer += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if inVersion {
                switch elementName {
                case "IsLatest": isLatest = (trimmed.lowercased() == "true")
                case "Size": size = UInt64(trimmed) ?? 0
                case "Version":
                    if !isLatest {
                        nonCurrentCount += 1
                        nonCurrentBytes &+= size
                    }
                    inVersion = false
                default: break
                }
            }
            buffer = ""
        }
    }

    private static func parseISO8601Seconds(_ str: String) -> UInt32 {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: str) {
            return UInt32(max(0, d.timeIntervalSince1970))
        }
        fmt.formatOptions = [.withInternetDateTime]
        if let d = fmt.date(from: str) {
            return UInt32(max(0, d.timeIntervalSince1970))
        }
        return 0
    }
}
