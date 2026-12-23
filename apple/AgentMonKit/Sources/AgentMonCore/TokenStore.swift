import Foundation
import Security
import Synchronization

public protocol TokenStore: Sendable {
    func load() -> String?
    func save(_ token: String?)
}

public final class MemoryTokenStore: TokenStore {
    private let token: Mutex<String?>

    public init(_ token: String? = nil) {
        self.token = Mutex(token)
    }

    public func load() -> String? { token.withLock { $0 } }
    public func save(_ token: String?) { self.token.withLock { $0 = token } }
}

public struct KeychainTokenStore: TokenStore {
    private let account: String

    public init(address: HubAddress) {
        account = address.url.absoluteString
    }

    private var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "agentmon-session",
            kSecAttrAccount: account,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public func load() -> String? {
        let query = item.merging([kSecReturnData: true]) { $1 }
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
            let data = found as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ token: String?) {
        SecItemDelete(item as CFDictionary)
        guard let token else { return }
        // Readable after the first unlock, so background refresh works while locked.
        let added = item.merging([
            kSecValueData: Data(token.utf8),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 }
        SecItemAdd(added as CFDictionary, nil)
    }
}
