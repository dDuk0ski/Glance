//
//  APIKeyStore.swift
//  Glance
//
//  Keeps the OpenRouter API key in the user's Keychain.
//

import Foundation
import Security

enum APIKeyStore {
    private static let service = "edu.csi4130.Glance.openrouter"
    private static let account = "api-key"

    // The Keychain is read once per launch and the key kept in memory. Each read
    // of an item saved by a differently signed build can show a password prompt,
    // and ad-hoc debug builds get a new signature every time they're rebuilt.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: String??

    /// The saved key, or OPENROUTER_API_KEY from the environment (handy when running from Xcode).
    static func load() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let key = readKeychain()
        cached = .some(key)
        return key
    }

    private static func readKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let key = String(data: data, encoding: .utf8), !key.isEmpty {
            return key
        }
        let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"]
        return env?.isEmpty == false ? env : nil
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        delete()
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(key.utf8),
        ]
        let saved = SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        if saved {
            lock.lock()
            cached = .some(key)
            lock.unlock()
        }
        return saved
    }

    static func delete() {
        lock.lock()
        cached = .some(nil)
        lock.unlock()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
