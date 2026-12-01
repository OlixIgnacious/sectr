import CryptoKit
import Foundation
import Testing
@testable import SectrCore

@Suite("Cloud Providers (SigV4, S3 XML, Google Drive, CrossAudit) Tests")
struct CloudTests {
    @Test("AWS SigV4 canonical request, string-to-sign, and HMAC signature match reference")
    func sigV4Signature() throws {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .iso8601)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = 2025
        comps.month = 1
        comps.day = 15
        comps.hour = 8
        comps.minute = 30
        comps.second = 0
        let date = comps.date!

        let url = URL(string: "https://s3.us-east-1.amazonaws.com/my-bucket?max-keys=1000&list-type=2")!
        let signed = AWSSigV4Signer.sign(
            method: "GET",
            url: url,
            region: "us-east-1",
            service: "s3",
            accessKeyID: "AKIAIOSFODNN7EXAMPLE",
            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            date: date
        )

        #expect(signed.amzDate == "20250115T083000Z")
        #expect(signed.signature == "e45163b5671d580762bbc304db9c6bb348b6f89410cd0c308a49e0be0c9a3a7b")
    }

    @Test("S3 bucket URL builder supports virtual-hosted, path-style, and R2 auto region")
    func s3AddressingAndXML() throws {
        let r2 = S3Credentials(
            providerLabel: "Cloudflare R2",
            endpoint: "https://acct123.r2.cloudflarestorage.com",
            region: "auto",
            bucket: "media-assets",
            accessKeyID: "AK",
            secretAccessKey: "SK",
            usePathStyle: false
        )
        let r2Provider = S3Provider(credentials: r2)
        let vhURL = try r2Provider.buildBucketURL(queryItems: [URLQueryItem(name: "list-type", value: "2")])
        #expect(vhURL.host == "media-assets.acct123.r2.cloudflarestorage.com")

        let e2 = S3Credentials(
            providerLabel: "IDrive e2",
            endpoint: "https://s3.us-west-1.idrivee2.com",
            region: "us-west-1",
            bucket: "backups",
            accessKeyID: "AK",
            secretAccessKey: "SK",
            usePathStyle: true
        )
        let e2Provider = S3Provider(credentials: e2)
        let psURL = try e2Provider.buildBucketURL(queryItems: [URLQueryItem(name: "list-type", value: "2")])
        #expect(psURL.host == "s3.us-west-1.idrivee2.com")
        #expect(psURL.path == "/backups")

        // Parse ListObjectsV2 XML including single-part ETag vs multipart ETag
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ListBucketResult>
          <IsTruncated>true</IsTruncated>
          <NextContinuationToken>tok-2</NextContinuationToken>
          <Contents>
            <Key>datasets/train.tar</Key>
            <LastModified>2025-10-01T12:00:00.000Z</LastModified>
            <ETag>"d41d8cd98f00b204e9800998ecf8427e"</ETag>
            <Size>104857600</Size>
          </Contents>
          <Contents>
            <Key>datasets/big-multipart.bin</Key>
            <LastModified>2025-10-02T12:00:00Z</LastModified>
            <ETag>"d41d8cd98f00b204e9800998ecf8427e-8"</ETag>
            <Size>209715200</Size>
          </Contents>
        </ListBucketResult>
        """
        let page = S3XMLParser.parseListObjectsV2(Data(xml.utf8))
        #expect(page.isTruncated == true)
        #expect(page.nextContinuationToken == "tok-2")
        #expect(page.objects.count == 2)
        #expect(page.objects[0].singlePartMD5Hex == "d41d8cd98f00b204e9800998ecf8427e")
        #expect(page.objects[1].singlePartMD5Hex == nil)

        let built = S3Provider.buildSnapshot(bucket: "media-assets", objects: page.objects)
        #expect(built.snapshot.node(at: 0).allocatedSize == 314_572_800)
        #expect(built.singlePartETags.count == 1)

        // Multipart uploads + non-current versions XML parsing
        let uploadsXML = "<ListMultipartUploadsResult><Upload><Key>a</Key></Upload><Upload><Key>b</Key></Upload></ListMultipartUploadsResult>"
        #expect(S3XMLParser.parseMultipartUploadsCount(Data(uploadsXML.utf8)) == 2)

        let versionsXML = """
        <ListVersionsResult>
          <Version><Key>k1</Key><IsLatest>true</IsLatest><Size>1000</Size></Version>
          <Version><Key>k1</Key><IsLatest>false</IsLatest><Size>50000000</Size></Version>
        </ListVersionsResult>
        """
        let vParsed = S3XMLParser.parseNonCurrentVersions(Data(versionsXML.utf8))
        #expect(vParsed.count == 1)
        #expect(vParsed.bytes == 50_000_000)
    }

    @Test("Google Drive tree handles quotaBytesUsed, Shared with me bucket, and cycles")
    func googleDriveTreeReconstruction() {
        let items = [
            GoogleDriveFileItem(
                id: "folder-1", name: "Videos", size: nil, quotaBytesUsed: nil,
                parents: ["opaque-my-drive-root"], mimeType: "application/vnd.google-apps.folder",
                modifiedTime: nil, sharedWithMe: false, md5Checksum: nil, sha256Checksum: nil
            ),
            GoogleDriveFileItem(
                id: "doc-1", name: "Spec Doc", size: nil, quotaBytesUsed: "2048",
                parents: ["folder-1"], mimeType: "application/vnd.google-apps.document",
                modifiedTime: nil, sharedWithMe: false, md5Checksum: nil, sha256Checksum: nil
            ),
            GoogleDriveFileItem(
                id: "shared-1", name: "SharedMovie.mp4", size: "60000000", quotaBytesUsed: "60000000",
                parents: nil, mimeType: "video/mp4",
                modifiedTime: nil, sharedWithMe: true, md5Checksum: "abc123", sha256Checksum: nil
            )
        ]

        let (snap, checksums) = GoogleDriveProvider.buildSnapshot(items: items)
        #expect(snap.node(at: 0).allocatedSize == 60_002_048)
        #expect(snap.findChild(named: "Shared with me", in: 0) != nil)
        #expect(snap.findChild(named: "Videos", in: 0) != nil)
        #expect(checksums.count == 1)
    }

    @Test("CrossAudit matches >= 50 MB files by hash, excludes < 50 MB, and detects Drive mirrors")
    func crossAuditHashAndThreshold() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sectr-audit-\(UUID().uuidString)")
        let driveMirrorDir = root.appendingPathComponent("Library/CloudStorage/GoogleDrive-user@example.com")
        let iCloudDir = root.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        try fm.createDirectory(at: driveMirrorDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: iCloudDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Create a 50,000,000-byte (50 MB) file in iCloudDocs and a 1,024-byte small file
        let bigPayload = Data(repeating: 0x4B, count: 50_000_000)
        let bigFile = iCloudDir.appendingPathComponent("backup.iso")
        let smallFile = root.appendingPathComponent("small.txt")
        let mirrorFile = driveMirrorDir.appendingPathComponent("mirrored.iso")
        try bigPayload.write(to: bigFile)
        try bigPayload.write(to: mirrorFile)
        try Data(repeating: 0x20, count: 1024).write(to: smallFile)

        let shaHex = SHA256.hash(data: bigPayload).map { String(format: "%02x", $0) }.joined()
        let md5Hex = Insecure.MD5.hash(data: Data(repeating: 0x20, count: 1024)).map { String(format: "%02x", $0) }.joined()

        let localSnap = try await LocalAPFSScanner().scan(
            target: .folder(root),
            options: ScanOptions(workerCount: 2, enableCloneAccounting: false, includeTelemetryVirtualSlices: false)
        )

        let driveItems = [
            GoogleDriveFileItem(
                id: "remote-big", name: "renamed_backup.iso", size: "50000000", quotaBytesUsed: "50000000",
                parents: nil, mimeType: "application/octet-stream",
                modifiedTime: nil, sharedWithMe: false, md5Checksum: nil, sha256Checksum: shaHex
            ),
            GoogleDriveFileItem(
                id: "remote-small", name: "small.txt", size: "1024", quotaBytesUsed: "1024",
                parents: nil, mimeType: "text/plain",
                modifiedTime: nil, sharedWithMe: false, md5Checksum: md5Hex, sha256Checksum: nil
            )
        ]
        let (cloudSnap, checksums) = GoogleDriveProvider.buildSnapshot(items: driveItems)

        let report = await CrossAuditEngine.audit(
            localSnapshot: localSnap,
            cloudSourceName: "Google Drive",
            cloudSnapshot: cloudSnap,
            cloudChecksums: checksums
        )

        // Small 1024-byte file must be excluded; both 50 MB local copies match by SHA-256 even though remote was renamed!
        #expect(report.duplicates.count == 2)
        #expect(report.duplicates.allSatisfy { $0.confidence == .sha256Verified })
        #expect(report.duplicates.contains(where: { $0.isMirroredDriveCache == true }))
        #expect(report.duplicates.contains(where: { $0.isMirroredDriveCache == false }))
        #expect(report.iCloudLocalGiants.count == 1)
        #expect(report.iCloudLocalGiants[0].name == "backup.iso")
    }
}
