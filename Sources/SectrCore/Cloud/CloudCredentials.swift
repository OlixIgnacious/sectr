import CryptoKit
import Foundation
import Security

public struct S3Credentials: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(providerLabel)-\(endpoint)-\(bucket)" }
    public var providerLabel: String // e.g., "IDrive e2", "Cloudflare R2", "Amazon S3"
    public var endpoint: String      // e.g., "https://s3.us-west-1.idrivee2.com" or "https://<acct>.r2.cloudflarestorage.com"
    public var region: String        // e.g., "us-west-1", "auto" for R2
    public var bucket: String
    public var accessKeyID: String
    public var secretAccessKey: String
    public var usePathStyle: Bool

    public init(
        providerLabel: String,
        endpoint: String,
        region: String,
        bucket: String,
        accessKeyID: String,
        secretAccessKey: String,
        usePathStyle: Bool = false
    ) {
        self.providerLabel = providerLabel
        self.endpoint = endpoint
        self.region = region
        self.bucket = bucket
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.usePathStyle = usePathStyle
    }
}

public struct GoogleDriveTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var clientID: String

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, clientID: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.clientID = clientID
    }

    public var isExpired: Bool {
        Date().addingTimeInterval(60) >= expiresAt
    }
}

public enum KeychainStore {
    private static let service = "com.olixstudios.Sectr.cloud"

    public static func save<T: Encodable>(_ value: T, account: String) throws {
        let data = try JSONEncoder().encode(value)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    public static func load<T: Decodable>(_ type: T.Type, account: String) -> T? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    public static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public struct PKCEPair: Sendable {
    public let codeVerifier: String
    public let codeChallenge: String

    public static func generate() -> PKCEPair {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = base64URL(Data(bytes))
        let hash = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URL(Data(hash))
        return PKCEPair(codeVerifier: verifier, codeChallenge: challenge)
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
