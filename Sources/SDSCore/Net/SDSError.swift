// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A problem with a message for the user.
public struct SDSError: LocalizedError, Sendable {
    public enum Kind: Sendable, Equatable {
        case input
        /// No answer came: the server was not reached.
        case connection
        case untrustedCertificate
        /// The server refused, with this HTTP status.
        case status(Int)
    }

    public let kind: Kind
    public let message: String
    /// The server explained the problem itself, so it is an SDS server.
    public let isExplained: Bool
    /// What the server showed, when that is why the connection was not made.
    public let certificate: ServerCertificate?

    public init(_ message: String, kind: Kind = .input, isExplained: Bool = false, certificate: ServerCertificate? = nil) {
        self.kind = kind
        self.message = message
        self.isExplained = isExplained
        self.certificate = certificate
    }

    public var errorDescription: String? { message }
}
