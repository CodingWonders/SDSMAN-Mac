// SPDX-License-Identifier: GPL-3.0-or-later
// What the program remembers between runs. Never a password: those go to the keychain.
import Foundation

public struct Preferences {
    public enum Key {
        public static let serverAddress = "serverAddress"
        public static let useHttps = "useHttps"
        public static let userName = "userName"
        public static let colorMode = "colorMode"
        public static let signInMethod = "signInMethod"
        public static let windowsUserName = "windowsUserName"
        public static let rememberPassword = "rememberPassword"
        public static let idleLockMinutes = "idleLockMinutes"
        public static let trustedCertificates = "trustedCertificates"
    }
    public enum ColorMode: String, CaseIterable, Sendable { case system = "System", light = "Light", dark = "Dark" }

    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var serverAddress: String {
        get { defaults.string(forKey: Key.serverAddress) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Key.serverAddress) }
    }
    public var useHttps: Bool {
        get { defaults.object(forKey: Key.useHttps) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.useHttps) }
    }
    public var userName: String {
        get { defaults.string(forKey: Key.userName) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Key.userName) }
    }
    public var signInMethod: SignInMethod {
        get { defaults.string(forKey: Key.signInMethod).flatMap(SignInMethod.init) ?? .password }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.signInMethod) }
    }
    /// The account for the sign-in as another Windows user.
    public var windowsUserName: String {
        get { defaults.string(forKey: Key.windowsUserName) ?? "" }
        nonmutating set { defaults.set(newValue, forKey: Key.windowsUserName) }
    }
    public var rememberPassword: Bool {
        get { defaults.bool(forKey: Key.rememberPassword) }
        nonmutating set { defaults.set(newValue, forKey: Key.rememberPassword) }
    }
    /// 0 for never.
    public static let standardIdleLockMinutes = 10
    public var idleLockMinutes: Int {
        get { defaults.object(forKey: Key.idleLockMinutes) as? Int ?? Self.standardIdleLockMinutes }
        nonmutating set { defaults.set(newValue, forKey: Key.idleLockMinutes) }
    }
    public var trust: CertificateTrust {
        get { CertificateTrust(defaults.stringArray(forKey: Key.trustedCertificates) ?? []) }
        nonmutating set { defaults.set(newValue.entries, forKey: Key.trustedCertificates) }
    }
    public var colorMode: ColorMode {
        get { defaults.string(forKey: Key.colorMode).flatMap(ColorMode.init) ?? .system }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Key.colorMode) }
    }
}
