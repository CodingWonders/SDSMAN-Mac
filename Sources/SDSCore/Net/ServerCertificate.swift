// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Security
import Synchronization

/// The certificate of a server that this Mac does not trust.
public struct ServerCertificate: Hashable, Sendable, Identifiable {
    /// SHA-256 of the whole certificate, in upper case hex.
    public let thumbprint: String
    /// Windows shows this one, so it is here to compare.
    public let sha1: String
    public let subject: String
    public let issuer: String
    public let validFrom: Date?, validTo: Date?
    /// Why it is not trusted, in the words of macOS.
    public let problem: String

    public var id: String { thumbprint }

    init(_ certificate: SecCertificate, problem: String) {
        let data = SecCertificateCopyData(certificate) as Data
        thumbprint = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
        sha1 = Insecure.SHA1.hash(data: data).map { String(format: "%02X", $0) }.joined()
        subject = SecCertificateCopySubjectSummary(certificate) as String? ?? ""
        let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1IssuerName] as CFArray, nil) as? [String: [String: Any]]
        let names = values?[kSecOIDX509V1IssuerName as String]?[kSecPropertyKeyValue as String] as? [[String: Any]] ?? []
        let common = names.first { $0[kSecPropertyKeyLabel as String] as? String == kSecOIDCommonName as String } ?? names.last
        issuer = common?[kSecPropertyKeyValue as String] as? String ?? ""
        validFrom = SecCertificateCopyNotValidBeforeDate(certificate) as Date?
        validTo = SecCertificateCopyNotValidAfterDate(certificate) as Date?
        self.problem = problem
    }

    /// "AB:CD:EF" from "ABCDEF".
    public static func colons(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 2).map { String(hex.dropFirst($0).prefix(2)) }.joined(separator: ":")
    }

    /// The question whether to trust it: an introduction, what is in the certificate, and a remark.
    public func question(host: String) -> (intro: String, details: [(label: String, value: String)], remark: String) {
        let day = { (date: Date?) in date?.formatted(date: .numeric, time: .omitted) ?? "?" }
        // The original aligns the details with spaces; they are taken apart here to show them as rows.
        let text = tr("MainForm", "CertificateNotTrustedComputerIssued.Message", host, "\n", subject, issuer, day(validFrom), day(validTo),
                      "SHA-256 \(Self.colons(thumbprint)) · SHA-1 \(Self.colons(sha1))", problem)
        return Self.takeApart(text)
    }

    static func takeApart(_ text: String) -> (intro: String, details: [(label: String, value: String)], remark: String) {
        // The German text has a space in an empty line.
        let parts = text.replacing(/\n[ \t]+\n/, with: "\n\n").split(separator: "\n\n", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return (text, [], "") }
        let details = parts[1].split(separator: "\n").map { line in
            let pair = line.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == ":" || $0 == "：" }
            let value = pair.count == 2 ? pair[1].trimmingCharacters(in: .whitespaces) : ""
            return (label: pair[0].trimmingCharacters(in: .whitespaces), value: value)
        }
        return (parts[0], details, parts[2])
    }
}

/// The certificates that the user chose to trust although macOS does not: each for one server only.
public struct CertificateTrust: Equatable, Sendable {
    public private(set) var entries: [String]

    public init(_ entries: [String] = []) {
        self.entries = entries
    }

    private static func entry(_ endpoint: Endpoint, _ thumbprint: String) -> String {
        "\(endpoint.host.lowercased()):\(endpoint.port)/\(thumbprint)"
    }

    public func trusts(_ certificate: ServerCertificate, of endpoint: Endpoint) -> Bool {
        entries.contains(Self.entry(endpoint, certificate.thumbprint))
    }

    /// Takes the place of an older certificate of that server.
    public mutating func trust(_ certificate: ServerCertificate, of endpoint: Endpoint) {
        entries.removeAll { $0.hasPrefix(Self.entry(endpoint, "")) }
        entries.append(Self.entry(endpoint, certificate.thumbprint))
    }
}
