import Foundation
import Security
import Synchronization

/// Where a bottle's Microsoft sign-in is kept between requests (issue #97): the login Keychain, one item per
/// bottle. Tests keep it in memory.
///
/// Only `harbor-signin` reads the Keychain item: the Keychain lets the program that made an item read it and
/// asks the user about any other, Harbor.app included.
public struct SignInStore: Sendable {
    public var load: @Sendable (_ key: String) -> MicrosoftSignIn.Session?
    public var save: @Sendable (_ key: String, MicrosoftSignIn.Session) throws -> Void
    public var remove: @Sendable (_ key: String) -> Void

    public init(load: @escaping @Sendable (String) -> MicrosoftSignIn.Session?,
                save: @escaping @Sendable (String, MicrosoftSignIn.Session) throws -> Void,
                remove: @escaping @Sendable (String) -> Void) {
        self.load = load
        self.save = save
        self.remove = remove
    }

    /// A bottle's key: the path of its Wine prefix, which is what a program in the bottle knows of it
    /// (`WINEPREFIX`).
    public static func key(prefix: URL) -> String {
        prefix.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
    }

    static let service = "io.github.maxweilbuchner.harbor.microsoft-account"

    public struct KeychainError: Error {
        public let status: OSStatus
    }

    public static let keychain = SignInStore(
        load: { key in
            var query = item(key)
            query[kSecReturnData] = true
            query[kSecMatchLimit] = kSecMatchLimitOne
            var found: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
            return try? JSONDecoder().decode(MicrosoftSignIn.Session.self, from: data)
        },
        save: { key, session in
            let data = try JSONEncoder().encode(session)
            var status = SecItemUpdate(item(key) as CFDictionary, [kSecValueData: data] as CFDictionary)
            if status == errSecItemNotFound {
                var new = item(key)
                new[kSecValueData] = data
                new[kSecAttrLabel] = "Harbor: Microsoft account"
                status = SecItemAdd(new as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw KeychainError(status: status) }
        },
        remove: { key in SecItemDelete(item(key) as CFDictionary) })

    private static func item(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
    }

    /// A store that is gone with the process.
    public static func memory() -> SignInStore {
        let sessions = Sessions()
        return SignInStore(load: { key in sessions.all.withLock { $0[key] } },
                           save: { key, session in sessions.all.withLock { $0[key] = session } },
                           remove: { key in sessions.all.withLock { $0[key] = nil } })
    }

    private final class Sessions: Sendable {
        let all = Mutex<[String: MicrosoftSignIn.Session]>([:])
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        count > suffix.count && hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
