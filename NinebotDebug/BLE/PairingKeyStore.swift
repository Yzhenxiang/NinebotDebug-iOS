import Foundation

/// Port of PairingKeyStore.java — persists the 16-byte pairing secret per
/// BLE address, encrypted with a hardware-backed key.
///
/// Android used SharedPreferences + AndroidKeyStore. On iOS the same shape is a
/// Keychain generic password: the Keychain is already encrypted at rest and
/// bound to the device passcode, so the secret is stored directly rather than
/// double-wrapped in AES-GCM.
final class PairingKeyStore {
    private let service = "ninebot_tft_pairing_v2"
    private let accountPrefix = "pairing_key_"

    private func account(for address: String) -> String {
        accountPrefix + PairingKeyStore.preferenceKey(address)
    }

    /// SHA-256(address) first 12 bytes, hex encoded — matches the Android
    /// preference key derivation so an address never appears verbatim.
    static func preferenceKey(_ address: String?) -> String {
        let source = (address ?? "").uppercased()
        guard !source.isEmpty else { return "device" }
        let digest = NinebotEncryption2.sha1(Data(source.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func store(key: Data, for address: String?) {
        guard key.count == 16 else { return }
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: address ?? ""),
        ]
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = key
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    func load(for address: String?) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: address ?? ""),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              data.count == 16
        else {
            return nil
        }
        return data
    }

    func delete(for address: String?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: address ?? ""),
        ]
        SecItemDelete(query as CFDictionary)
    }
}
