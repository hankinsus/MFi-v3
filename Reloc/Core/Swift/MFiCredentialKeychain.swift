import Foundation
import Security

/// Imported MFi material lives in the data-protection keychain and never leaves this device.
/// Callers must not log the certificate or private-key bytes.
public enum MFiImportedCredentialStore {
    public struct Material: Equatable, Sendable {
        public var certificate: Data
        public var privateKey: Data
    }

    public enum StoreError: Error {
        case failed
    }

    private static let service = "dev.reloc.ios.mfi"
    private static let certificateAccount = "certificate.p7b"
    private static let privateKeyAccount = "identity.pk8"

    public static func load() -> Material? {
        guard let certificate = read(account: certificateAccount),
              let privateKey = read(account: privateKeyAccount),
              !certificate.isEmpty,
              !privateKey.isEmpty else {
            return nil
        }
        return Material(certificate: certificate, privateKey: privateKey)
    }

    public static func save(certificate: Data, privateKey: Data) throws {
        do {
            try write(certificate, account: certificateAccount)
            try write(privateKey, account: privateKeyAccount)
        } catch {
            delete()
            throw StoreError.failed
        }
    }

    public static func delete() {
        remove(account: certificateAccount)
        remove(account: privateKeyAccount)
    }

    private static func query(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func write(_ data: Data, account: String) throws {
        remove(account: account)
        var item = query(account: account)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = data
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.failed }
    }

    private static func read(account: String) -> Data? {
        var item = query(account: account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return data
    }

    private static func remove(account: String) {
        SecItemDelete(query(account: account) as CFDictionary)
    }
}
