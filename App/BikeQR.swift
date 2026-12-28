// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Security

/// Credentials from the QR code on the bike's display, for example
/// http://www.carbit.com.cn/…?modelid=…&action=9&ssid=CFMOTO-xxxx&pwd=…&auth=wpa2-psk
struct BikeQR: Codable, Equatable {
    var ssid: String
    var password: String
    var modelId: String?
    var action: String?

    init?(_ text: String) {
        // "+" stays a plus sign, unencoded spaces are tolerated.
        let safe = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "%20")
        guard let items = URLComponents(string: safe)?.queryItems else { return nil }
        func value(_ name: String) -> String? {
            items.first { $0.name.lowercased() == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let ssid = value("ssid") else { return nil }
        self.ssid = ssid
        password = value("pwd") ?? ""
        modelId = value("modelid")
        action = value("action")
    }

    var isWifiDirect: Bool { ssid.hasPrefix("DIRECT-") }
}

/// Stores the Wi-Fi credentials only in this iPhone's keychain.
enum BikeStore {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "cfdash.bike",
        kSecAttrAccount as String: "wifi",
    ]

    static func load() -> BikeQR? {
        var query = base
        query[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(BikeQR.self, from: data)
    }

    @discardableResult
    static func save(_ bike: BikeQR) -> Bool {
        guard let data = try? JSONEncoder().encode(bike) else { return false }
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(base as CFDictionary) }
}
