import Foundation
import Security

enum KeychainError: LocalizedError {
    case access(OSStatus), invalidKey, environmentReadOnly
    var errorDescription: String? {
        switch self {
        case .access(let status): return "Keychain access failed (\(status)). Allow Voxa access to its saved API keys, then retry setup."
        case .invalidKey: return "Enter a non-empty API key without line breaks."
        case .environmentReadOnly: return "This key is configured through the environment and cannot be edited here."
        }
    }
}

/// Security can wait for user authorization. All calls run on this serial worker, never the UI.
final class Keychain: @unchecked Sendable {
    static let service = "com.voxa"
    static let account = TranscriptionProvider.openAI.environmentVariable
    private let worker = DispatchQueue(label: "com.voxa.keychain", qos: .userInitiated)
    private let read: () throws -> String?
    private let write: (String) throws -> Void
    private let environment: () -> String?

    init(service: String = Keychain.service, account: String = Keychain.account,
         read: (() throws -> String?)? = nil, write: ((String) throws -> Void)? = nil,
         environment: @escaping () -> String? = { ProcessInfo.processInfo.environment["OPENAI_API_KEY"] }) {
        self.read = read ?? { try Keychain.readNative(service: service, account: account) }
        self.write = write ?? { try Keychain.writeNative($0, service: service, account: account) }
        self.environment = environment
    }

    /// One key per provider, all kept in a single Keychain item (see `KeychainBundle`), so a new
    /// build asks for the Mac password once instead of once per key. The environment variable
    /// shares the provider's name.
    convenience init(provider: TranscriptionProvider, bundle: KeychainBundle = .shared) {
        let name = provider.environmentVariable
        self.init(read: { try bundle.value(for: name) }, write: { try bundle.set($0, for: name) },
                  environment: { ProcessInfo.processInfo.environment[name] })
    }

    func value(source: String) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            worker.async {
                continuation.resume(with: Result {
                    if source == "env" { return Self.nonempty(self.environment()) }
                    return try Self.nonempty(self.read()) ?? Self.nonempty(self.environment())
                })
            }
        }
    }

    func save(_ key: String, source: String) async throws {
        guard source != "env" else { throw KeychainError.environmentReadOnly }
        guard let key = Self.nonempty(key), !key.utf8.contains(13), !key.utf8.contains(10) else {
            throw KeychainError.invalidKey
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            worker.async { continuation.resume(with: Result { try self.write(key) }) }
        }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    static func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func readNative(service: String, account: String) throws -> String? {
        var request = query(service: service, account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.access(status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidKey
        }
        return key
    }

    static func writeNative(_ key: String, service: String, account: String) throws {
        let request = query(service: service, account: account)
        var lookup = request
        lookup[kSecReturnPersistentRef as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var reference: CFTypeRef?
        var status = SecItemCopyMatching(lookup as CFDictionary, &reference)
        let data = Data(key.utf8)
        if status == errSecItemNotFound {
            var item = request
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        } else if status == errSecSuccess, let reference {
            // Update the one item lookup selected, preserving its access control and avoiding
            // changes to any duplicate entries in other keychains in the user's search list.
            status = SecItemUpdate([kSecValuePersistentRef as String: reference] as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw KeychainError.access(status) }
    }
}

/// Every API key in one Keychain item, read once per launch and kept in memory.
///
/// macOS ties each Keychain item to the app that may read it. For a build signed without an Apple
/// team (the local development identity), that tie is the exact binary, so every new build asks
/// for the Mac password once per item. One item means one prompt per build, and none after it
/// for the rest of the launch. Keys saved by earlier versions, one item each, are copied in on
/// first use and left where they are.
final class KeychainBundle: @unchecked Sendable {
    static let shared = KeychainBundle()
    static let account = "API_KEYS"
    static let legacyAccounts = TranscriptionProvider.allCases.map(\.environmentVariable)

    private let lock = NSLock()
    private var cache: [String: String]?
    private let readItem: (String) throws -> String?
    private let writeItem: (String, String) throws -> Void

    init(service: String = Keychain.service,
         read: ((String) throws -> String?)? = nil, write: ((String, String) throws -> Void)? = nil) {
        readItem = read ?? { try Keychain.readNative(service: service, account: $0) }
        writeItem = write ?? { try Keychain.writeNative($1, service: service, account: $0) }
    }

    func value(for name: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return try load()[name]
    }

    func set(_ key: String, for name: String) throws {
        lock.lock(); defer { lock.unlock() }
        var keys = try load()
        keys[name] = key
        try save(keys)
        cache = keys
    }

    private func load() throws -> [String: String] {
        if let cache { return cache }
        if let stored = try readItem(Self.account) {
            guard let keys = try? JSONDecoder().decode([String: String].self, from: Data(stored.utf8)) else {
                throw KeychainError.invalidKey
            }
            cache = keys
            return keys
        }
        // First launch with the single item: copy each older item in. A failure leaves the
        // bundle unwritten, so the copy is tried again next launch instead of losing a key.
        var keys: [String: String] = [:]
        for name in Self.legacyAccounts {
            if let key = try readItem(name) { keys[name] = key }
        }
        if !keys.isEmpty { try save(keys) }
        cache = keys
        return keys
    }

    private func save(_ keys: [String: String]) throws {
        let data = try JSONEncoder().encode(keys)
        try writeItem(Self.account, String(decoding: data, as: UTF8.self))
    }
}

