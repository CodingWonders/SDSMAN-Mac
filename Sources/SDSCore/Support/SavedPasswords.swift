// SPDX-License-Identifier: GPL-3.0-or-later
// Passwords that the user wants to be remembered, one for each server and account.
import Foundation
import LocalAuthentication
import Security

public protocol PasswordStore: Sendable {
    func has(_ user: String, on endpoint: Endpoint) async -> Bool
    func read(_ user: String, on endpoint: Endpoint) async throws -> String?
    func save(_ password: String, _ user: String, on endpoint: Endpoint) async throws
    func forget(_ user: String, on endpoint: Endpoint) async
}

/// The login keychain. Only this program can read the items without asking; macOS asks again when the program was built anew.
/// The keychain that Touch ID guards by itself is only for programs that are signed with a developer account.
public struct Keychain: PasswordStore {
    private static let queue = DispatchQueue(label: "net.codingwonders.SdsManager.keychain")
    private let service: String

    public init(service: String = "SDS Manager") { self.service = service }

    private func item(_ user: String, _ endpoint: Endpoint) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "\(service) (\(endpoint.host.lowercased()):\(endpoint.port))",
         kSecAttrAccount: user.trimmingCharacters(in: .whitespaces).lowercased()]
    }
    /// The keychain can ask the user something, so it may take long.
    private func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { waiting in Self.queue.async { waiting.resume(returning: work()) } }
    }
    private static func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw SDSError(SecCopyErrorMessageString(status, nil) as String? ?? "Keychain \(status)") }
    }

    public func has(_ user: String, on endpoint: Endpoint) async -> Bool {
        await run { SecItemCopyMatching(item(user, endpoint) as CFDictionary, nil) == errSecSuccess } // reads no password
    }
    public func read(_ user: String, on endpoint: Endpoint) async throws -> String? {
        let (status, data) = await run { () -> (OSStatus, Data?) in
            var found: CFTypeRef?
            let status = SecItemCopyMatching(item(user, endpoint).merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
            return (status, found as? Data)
        }
        if status == errSecItemNotFound { return nil }
        if status == errSecUserCanceled || status == errSecAuthFailed { throw CancellationError() }
        try Self.check(status)
        return data.map { String(decoding: $0, as: UTF8.self) }
    }
    public func save(_ password: String, _ user: String, on endpoint: Endpoint) async throws {
        try Self.check(await run {
            let data = [kSecValueData: Data(password.utf8)]
            let status = SecItemUpdate(item(user, endpoint) as CFDictionary, data as CFDictionary)
            return status == errSecItemNotFound ? SecItemAdd(item(user, endpoint).merging(data) { $1 } as CFDictionary, nil) : status
        })
    }
    public func forget(_ user: String, on endpoint: Endpoint) async {
        _ = await run { SecItemDelete(item(user, endpoint) as CFDictionary) }
    }
}

public enum DeviceOwner {
    /// Touch ID, an Apple Watch or the password of the Mac. Throws `CancellationError` when the user does not want to.
    /// - Parameter reason: Goes on after "SDS Manager is trying to".
    public static func confirm(_ reason: String) async throws {
        do {
            guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { throw CancellationError() }
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            throw CancellationError()
        }
    }
}
