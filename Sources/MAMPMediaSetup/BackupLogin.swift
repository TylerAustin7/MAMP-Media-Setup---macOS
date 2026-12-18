import CommonCrypto
import CryptoKit
import Foundation
import Security

struct BackupLogin: Codable, Equatable, Sendable {
    let username: String
    let password: String

    struct Envelope: Codable, Hashable, Sendable {
        let version: Int
        let salt: Data
        let ciphertext: Data
    }

    // Version 1 uses a fresh salt and AES-GCM nonce for each database.
    private static func key(passphrase: String, salt: Data) throws -> SymmetricKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { bytes.resetBytes(in: bytes.indices) }
        let utf8 = Array(passphrase.precomposedStringWithCanonicalMapping.utf8CString)
        let result = utf8.withUnsafeBufferPointer { password in
            salt.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password.baseAddress, password.count - 1,
                                      raw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
            }
        }
        guard result == kCCSuccess else {
            throw BackupError(String(localized: "Unable to protect the database login."))
        }
        return SymmetricKey(data: bytes)
    }

    private static func context(id: UUID, name: String, digest: String) -> Data {
        Data("MAMP-login-v1|\(id.uuidString)|\(digest)|\(name)".utf8)
    }

    func seal(passphrase: String, id: UUID, name: String, digest: String) throws -> Envelope {
        guard passphrase.count >= 12, passphrase != password else {
            throw BackupError(String(localized: "Use at least 12 characters and a different password from your MySQL login."))
        }
        var random = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, 16, &random) == errSecSuccess else {
            throw BackupError(String(localized: "Unable to generate a secure salt."))
        }
        let salt = Data(random)
        let key = try Self.key(passphrase: passphrase, salt: salt)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(self), using: key,
                                      authenticating: Self.context(id: id, name: name, digest: digest))
        guard let ciphertext = sealed.combined else {
            throw BackupError(String(localized: "Unable to protect the database login."))
        }
        return Envelope(version: 1, salt: salt, ciphertext: ciphertext)
    }

    static func unlock(_ item: BackupItem, passphrase: String) throws -> BackupLogin {
        guard item.kind == .database, let envelope = item.login, envelope.version == 1,
              envelope.salt.count == 16, envelope.ciphertext.count <= 65_536,
              let digest = item.entries.first?.sha256 else {
            throw BackupError(String(localized: "This backup has no supported database login."))
        }
        do {
            let key = try key(passphrase: passphrase, salt: envelope.salt)
            let data = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.ciphertext), using: key,
                                        authenticating: context(id: item.id, name: item.name, digest: digest))
            return try JSONDecoder().decode(BackupLogin.self, from: data)
        } catch {
            throw BackupError(String(localized: "The backup password is incorrect or the saved login was modified."))
        }
    }
}
