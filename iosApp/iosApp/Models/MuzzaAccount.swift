import Foundation
import Security
import SwiftUI

private struct MuzzaAccountSession: Codable {
    let cookie: String
    let visitorData: String?
    var cacheScope: String?
    var profile: MuzzaAccountProfile?
}

private enum MuzzaKeychainError: LocalizedError {
    case status(OSStatus)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .status(let status):
            return String.localizedStringWithFormat(NSLocalizedString("Could not access the iPhone Keychain (error %d).", comment: ""), status)
        case .invalidData: return NSLocalizedString("The saved account data could not be read.", comment: "")
        }
    }
}

enum MuzzaSecretStore {
    private static func query(_ service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.maloy.muzza") + "." + service,
            kSecAttrAccount as String: "current",
            kSecAttrSynchronizable as String: false
        ]
    }

    static func load(service: String) throws -> Data? {
        var request = query(service)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw MuzzaKeychainError.status(status) }
        guard let data = result as? Data else { throw MuzzaKeychainError.invalidData }
        return data
    }

    static func save(_ data: Data, service: String) throws {
        let query = query(service)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var request = query
            request[kSecValueData as String] = data
            request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(request as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw MuzzaKeychainError.status(addStatus) }
        } else if status != errSecSuccess {
            throw MuzzaKeychainError.status(status)
        }
    }

    static func delete(service: String) throws {
        let status = SecItemDelete(query(service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MuzzaKeychainError.status(status)
        }
    }
}

private enum MuzzaKeychain {
    static func load() throws -> MuzzaAccountSession? {
        guard let data = try MuzzaSecretStore.load(service: "youtube-session") else { return nil }
        return try JSONDecoder().decode(MuzzaAccountSession.self, from: data)
    }

    static func save(_ session: MuzzaAccountSession) throws {
        try MuzzaSecretStore.save(JSONEncoder().encode(session), service: "youtube-session")
    }

    static func delete() throws {
        try MuzzaSecretStore.delete(service: "youtube-session")
    }
}

@MainActor
final class MuzzaAccount: ObservableObject {
    @Published private(set) var profile: MuzzaAccountProfile?
    @Published private(set) var isBusy = false
    @Published private(set) var hasStoredSession = false
    @Published private(set) var cacheScope: String?
    @Published private(set) var hasRestoredSession = false
    @Published private(set) var revision = 0
    @Published var error: String?

    init() {
        Task { await restore() }
    }

    func restore() async {
        guard !isBusy else { return }
        isBusy = true
        error = nil
        defer { isBusy = false; hasRestoredSession = true }
        do {
            guard var session = try MuzzaKeychain.load() else {
                hasStoredSession = false
                return
            }
            hasStoredSession = true
            if session.cacheScope == nil {
                session.cacheScope = UUID().uuidString
                try MuzzaKeychain.save(session)
            }
            guard let scope = session.cacheScope else { throw MuzzaKeychainError.invalidData }
            try await MuzzaAPI.activateAccount(cookie: session.cookie, visitorData: session.visitorData, cacheScope: scope)
            cacheScope = scope
            if let storedProfile = session.profile {
                profile = storedProfile
            } else {
                hasRestoredSession = true
                let account = try await MuzzaAPI.validateAccount(cookie: session.cookie, visitorData: session.visitorData)
                session.profile = account
                try MuzzaKeychain.save(session)
                profile = account
            }
            revision += 1
        } catch {
            if cacheScope != nil && profile == nil { revision += 1 }
            self.error = error.localizedDescription
        }
    }

    func signIn(cookie: String, visitorData: String? = nil) async -> Bool {
        guard !isBusy else {
            error = "An account operation is already in progress."
            return false
        }
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            let previous = try MuzzaKeychain.load()
            let account = try await MuzzaAPI.validateAccount(cookie: cookie, visitorData: visitorData)
            let scope = UUID().uuidString
            let session = MuzzaAccountSession(cookie: cookie, visitorData: visitorData, cacheScope: scope, profile: account)
            try MuzzaKeychain.save(session)
            do {
                try await MuzzaAPI.activateAccount(cookie: cookie, visitorData: visitorData, cacheScope: scope)
            } catch {
                if let previous { try MuzzaKeychain.save(previous) } else { try MuzzaKeychain.delete() }
                throw error
            }
            cacheScope = scope
            profile = account
            hasStoredSession = true
            revision += 1
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func signOut() async -> Bool {
        guard !isBusy else {
            error = "An account operation is already in progress."
            return false
        }
        isBusy = true
        error = nil
        defer { isBusy = false }
        do {
            try await MuzzaAPI.clearAccount()
            profile = nil
            cacheScope = nil
            revision += 1
            try MuzzaKeychain.delete()
            hasStoredSession = false
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
