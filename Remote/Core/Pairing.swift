import Foundation
import Security

/// A Mac this iPhone has paired with. The token lives in the Keychain, not here.
nonisolated struct PairedMac: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// Addresses to try, best first: LAN IPs, Tailscale IPs, Bonjour name.
    var hosts: [String]
    var port: Int
    /// The address that answered last time; tried first.
    var lastHost: String?
}

/// Content of the pairing QR code shown in Hostbar › Settings › iPhone:
/// `hostbar://pair?name=…&port=7777&hosts=192.168.1.20,100.101.102.103,My-Mac.local&token=…`
nonisolated struct PairingInfo: Sendable, Equatable {
    var name: String
    var hosts: [String]
    var port: Int
    var token: String

    init?(link: String) {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = URLComponents(string: text), c.scheme == "hostbar", c.host == "pair" else { return nil }
        var query: [String: String] = [:]
        for item in c.queryItems ?? [] { query[item.name] = item.value ?? "" }
        guard let token = query["token"], token.count >= 16,
              let port = Int(query["port"] ?? ""), (1...65535).contains(port) else { return nil }
        let hosts = (query["hosts"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !hosts.isEmpty else { return nil }
        let name = query["name"]?.trimmingCharacters(in: .whitespaces) ?? ""
        self.name = name.isEmpty ? "Mac" : name
        self.hosts = hosts
        self.port = port
        self.token = token
    }
}

/// Tokens per paired Mac, stored only on this device.
nonisolated enum Keychain {
    private static let service = "at.strics.HostbarRemote"

    static func set(_ value: String, for account: String) {
        delete(account)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
