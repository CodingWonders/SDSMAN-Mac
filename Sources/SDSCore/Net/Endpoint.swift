// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The address of an SDS server.
public struct Endpoint: Hashable, Sendable {
    public static let httpPort = 8350, httpsPort = 8352

    public let host: String
    public let https: Bool
    public let port: Int

    /// Reads what the user typed: a name, an address, "name:port" or a whole URL, of which only the host and
    /// the port count. Whether to use HTTPS is only up to the check box, so that a pasted address cannot turn it off.
    public init(_ text: String, https: Bool) throws(SDSError) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { throw SDSError(tr("SdsServerEndpoint", "EnterAddressSDSServer.Message")) }
        self.https = https
        let standard = https ? Self.httpsPort : Self.httpPort
        if Self.isIPv6(typed) {
            host = typed
            port = standard
            return
        }
        let url = URLComponents(string: typed.contains("://") ? typed : "sds://" + typed, encodingInvalidCharacters: false)
            ?? URLComponents(string: typed.contains("://") ? typed : "sds://" + typed)
        guard let url, var name = url.encodedHost, !name.isEmpty, !name.contains("%"), url.user == nil, url.password == nil,
              !typed.contains(where: \.isWhitespace), url.port.map({ (1...65535).contains($0) }) ?? true else {
            throw SDSError(tr("SdsServerEndpoint", "NotValidServerNameAddress.Message", typed))
        }
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        host = name
        port = url.port ?? standard
    }

    private static func isIPv6(_ text: String) -> Bool {
        var address = in6_addr()
        return inet_pton(AF_INET6, text, &address) == 1
    }

    /// "https://server:8352/", with the brackets that an IPv6 address needs.
    public var base: String {
        "\(https ? "https" : "http")://\(host.contains(":") ? "[\(host)]" : host):\(port)/"
    }
}
