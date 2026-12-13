import Foundation
import Security
import LocalAuthentication

/// Only a non-secret state reaches the preferences view. Keychain I/O and
/// local configuration reads run on the Jev actor, outside the typing path.
struct JevKeyStore {
    enum Source: Equatable {
        case none, disconnected, keychain, environment, configuration, locked
        var available: Bool { self == .keychain || self == .environment || self == .configuration }
        var title: String {
            switch self {
            case .keychain: return "Saved in Keychain"
            case .environment: return "Using environment key"
            case .configuration: return "Using TypeSafe config"
            case .none: return "Local search only"
            case .disconnected: return "Key disconnected"
            case .locked: return "Unlock your login Keychain"
            }
        }
    }
    enum Change { case refresh, save(String), disconnect, reconnect }
    let service: String
    let defaults: UserDefaults
    let environment: () -> String?
    let file: URL?

    init(service: String = "com.mhadifilms.onebar.jev", defaults: UserDefaults = .standard,
         environment: @escaping () -> String? = { ProcessInfo.processInfo.environment["TYPESAFE_API_KEY"] },
         file: URL? = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/typesafe/env")) {
        self.service=service
        self.defaults=defaults
        self.environment=environment
        self.file=file
    }
    private var lookup: [CFString:Any] {
        [kSecClass:kSecClassGenericPassword, kSecAttrService:service,
         kSecAttrAccount:"typesafe-api-key", kSecAttrSynchronizable:false]
    }
    private var disconnected: String { service + ".disconnected" }

    static func validated(_ input: String?) -> String? {
        guard let text=input?.clean, (8...2048).contains(text.utf8.count),
              text.utf8.allSatisfy({ (33...126).contains($0) }),
              !text.contains("://"), !text.hasPrefix("TYPESAFE_API_KEY=") else { return nil }
        return text
    }

    /// The environment and the user's TypeSafe config are read-only. Forgetting
    /// a saved key must never silently switch billing to another credential.
    func read() -> (source: Source, key: String?) {
        if defaults.bool(forKey:disconnected) {return (.disconnected,nil)}
        var query=lookup
        let auth=LAContext()
        auth.interactionNotAllowed=true
        query[kSecUseAuthenticationContext]=auth
        query[kSecReturnData]=true
        var item:CFTypeRef?
        let status=SecItemCopyMatching(query as CFDictionary,&item)
        if status==errSecSuccess, let data=item as? Data,
           let key=Self.validated(String(data:data,encoding:.utf8)) {return (.keychain,key)}
        guard status==errSecItemNotFound else {return (.locked,nil)}
        if let key=Self.validated(environment()) {return (.environment,key)}
        if let file, let attributes=try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey]),
           attributes.isRegularFile == true, (attributes.fileSize ?? Int.max) <= 128_000,
           let raw=try? String(contentsOf:file,encoding:.utf8) {
            for line in raw.components(separatedBy:.newlines) {
                if let match=line.captures(#"^\s*(?:export\s+)?TYPESAFE_API_KEY\s*=\s*['"]?([^'"\s]+)['"]?\s*$"#),
                   let key=Self.validated(match[1]) {return (.configuration,key)}
            }
        }
        return (.none,nil)
    }

    @discardableResult
    func apply(_ change: Change) throws -> Source {
        switch change {
        case .refresh: break
        case .reconnect: defaults.removeObject(forKey:disconnected)
        case .disconnect:
            let status=SecItemDelete(lookup as CFDictionary)
            guard status==errSecSuccess || status==errSecItemNotFound else {
                throw OnebarError("Couldn’t remove the key. Check Keychain access.")
            }
            defaults.set(true,forKey:disconnected)
        case .save(let value):
            guard let key=Self.validated(value) else {throw OnebarError("Paste just the TypeSafe API key.")}
            let data=Data(key.utf8)
            var status=SecItemUpdate(lookup as CFDictionary,[kSecValueData:data] as CFDictionary)
            if status==errSecItemNotFound {
                var add=lookup
                add[kSecValueData]=data
                add[kSecAttrLabel]="onebar · Jev"
                add[kSecAttrAccessible]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status=SecItemAdd(add as CFDictionary,nil)
            }
            guard status==errSecSuccess else {throw OnebarError("Couldn’t save the key. Check Keychain access.")}
            defaults.removeObject(forKey:disconnected)
        }
        return read().source
    }
}
