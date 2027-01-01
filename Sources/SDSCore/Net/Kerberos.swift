// SPDX-License-Identifier: GPL-3.0-or-later
// Tokens for "Negotiate" from the Kerberos ticket of the Mac user. Everything here can wait for a domain controller.
import Foundation
import GSS

/// One handshake; each request gets a new one.
final class KerberosHandshake {
    private var context: gss_ctx_id_t?
    private let host: String

    init(host: String) { self.host = host }

    deinit {
        var minor: OM_uint32 = 0
        if context != nil { gss_delete_sec_context(&minor, &context, nil) }
    }

    /// The token to send, after what the server sent last; nil when there is nothing more to say.
    func next(_ token: Data?) throws -> Data? {
        var minor: OM_uint32 = 0, ignored: OM_uint32 = 0
        var target = try Self.name("HTTP@" + host)
        defer { gss_release_name(&ignored, &target) }
        var output = gss_buffer_desc()
        defer { gss_release_buffer(&ignored, &output) }
        var input = [UInt8](token ?? Data())
        let major = Self.withOID([0x2b, 0x06, 0x01, 0x05, 0x05, 0x02]) { spnego in // 1.3.6.1.5.5.2
            input.withUnsafeMutableBytes { bytes in
                var buffer = gss_buffer_desc(length: bytes.count, value: bytes.baseAddress)
                return gss_init_sec_context(&minor, nil, &context, target!, spnego, 0, 0, nil, &buffer, nil, &output, nil, nil)
            }
        }
        try Self.check(major, minor)
        return output.length == 0 ? nil : output.value.map { Data(bytes: $0, count: output.length) }
    }

    /// Who the ticket is for. Throws when there is none.
    static func ticketOwner() throws -> String {
        var minor: OM_uint32 = 0, ignored: OM_uint32 = 0
        var owner: gss_name_t?
        var lifetime: OM_uint32 = 0
        try check(gss_inquire_cred(&minor, nil, &owner, &lifetime, nil, nil), minor)
        guard owner != nil else { throw SDSError("") }
        defer { gss_release_name(&ignored, &owner) }
        if lifetime == 0 { throw SDSError(message(UInt32(11) << 16, 0)) } // expired
        var text = gss_buffer_desc()
        try check(gss_display_name(&minor, owner!, &text, nil), minor)
        defer { gss_release_buffer(&ignored, &text) }
        return String(decoding: UnsafeRawBufferPointer(start: text.value, count: text.length), as: UTF8.self)
    }

    private static func name(_ text: String) throws -> gss_name_t? {
        var minor: OM_uint32 = 0, name: gss_name_t?
        var bytes = Array(text.utf8)
        // A service on a host: 1.2.840.113554.1.2.1.4
        let major = withOID([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x12, 0x01, 0x02, 0x01, 0x04]) { type in
            bytes.withUnsafeMutableBytes { bytes in
                var buffer = gss_buffer_desc(length: bytes.count, value: bytes.baseAddress)
                return gss_import_name(&minor, &buffer, type, &name)
            }
        }
        try check(major, minor)
        return name
    }

    private static func withOID<T>(_ bytes: [UInt8], _ body: (UnsafeMutablePointer<gss_OID_desc>) throws -> T) rethrows -> T {
        var bytes = bytes
        return try bytes.withUnsafeMutableBytes { bytes in
            var oid = gss_OID_desc(length: OM_uint32(bytes.count), elements: bytes.baseAddress)
            return try body(&oid)
        }
    }

    private static func check(_ major: OM_uint32, _ minor: OM_uint32) throws {
        if major & 0xFFFF_0000 != 0 { throw SDSError(message(major, minor), kind: .status(401)) }
    }
    private static func message(_ major: OM_uint32, _ minor: OM_uint32) -> String {
        var parts: [String] = []
        for (code, type) in [(major, Int32(1)), (minor, Int32(2))] where code != 0 { // of GSS, of the mechanism
            var more: OM_uint32 = 0, ignored: OM_uint32 = 0
            repeat {
                var text = gss_buffer_desc()
                guard gss_display_status(&ignored, code, type, nil, &more, &text) == 0 else { break }
                if text.length > 0 { parts.append(String(decoding: UnsafeRawBufferPointer(start: text.value, count: text.length), as: UTF8.self)) }
                gss_release_buffer(&ignored, &text)
            } while more != 0
        }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " - ")
    }
}
