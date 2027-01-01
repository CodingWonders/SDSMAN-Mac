// SPDX-License-Identifier: GPL-3.0-or-later
// NTLMv2 client messages ([MS-NLMP]), for a Windows account when there is no Kerberos. Ported from the Qt client.
import CryptoKit
import Foundation

struct NTLM: Sendable {
    private static let signature = Data("NTLMSSP\0".utf8)
    /// Unicode, target, NTLM, always sign, extended session security, target info, 128 and 56 bit keys.
    private static let wanted: UInt32 = 0x0000_0001 | 0x0000_0004 | 0x0000_0200 | 0x0000_8000 | 0x0008_0000 | 0x0080_0000 | 0x2000_0000 | 0x8000_0000

    private let user: String, domain: String, key: Data

    /// The user name is DOMAIN\user, user@domain or a bare name of an account of the server.
    init(userName: String, password: String) {
        let parts = userName.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\\", maxSplits: 1, omittingEmptySubsequences: false)
        user = String(parts.last ?? "")
        // ".\user" is a local account of the server.
        domain = parts.count == 2 && parts[0] != "." ? String(parts[0]) : ""
        key = Self.responseKey(user: user, domain: domain, password: password)
    }

    /// NTOWFv2: the key made from the account and its password.
    static func responseKey(user: String, domain: String, password: String) -> Data {
        hmac(MD4.hash(utf16(password)), utf16(user.uppercased() + domain))
    }

    /// The first message: no domain, no workstation.
    static let negotiate = signature + little(UInt32(1)) + little(wanted) + Data(count: 16)

    /// The answer to the challenge of the server; nil when the challenge makes no sense.
    func authenticate(_ message: Data, clientChallenge: Data = Data((0..<8).map { _ in UInt8.random(in: 0...255) }), now: Date = .now) -> Data? {
        let challenge = Data(message) // counts from 0
        guard challenge.count >= 48, challenge.starts(with: Self.signature), Self.number(challenge, 8, 4) == 2 else { return nil }
        let flags = UInt32(Self.number(challenge, 20, 4)) & Self.wanted
        let serverChallenge = challenge[24..<32]
        let start = Int(Self.number(challenge, 44, 4)), size = Int(Self.number(challenge, 40, 2))
        guard start + size <= challenge.count else { return nil }
        let info = Data(challenge[start..<start + size])

        // Copy what the server says about itself, saying that a message integrity code follows.
        var targetInfo = Data(), timestamp: UInt64 = 0, avFlags: UInt32 = 0, at = 0
        while at + 4 <= info.count {
            let id = Self.number(info, at, 2), length = Int(Self.number(info, at + 2, 2))
            if id == 0 || at + 4 + length > info.count { break }
            if id == 7 { timestamp = Self.number(info, at + 4, 8) }
            if id == 6 { avFlags = UInt32(Self.number(info, at + 4, 4)) } else { targetInfo += info[at..<at + 4 + length] }
            at += 4 + length
        }
        let hasCode = timestamp != 0
        if hasCode { avFlags |= 2 }
        if avFlags != 0 { targetInfo += Self.little(UInt16(6)) + Self.little(UInt16(4)) + Self.little(avFlags) }
        targetInfo += Data(count: 4)

        // Tenths of microseconds since 1601.
        let time = hasCode ? timestamp : UInt64((now.timeIntervalSince1970 + 11_644_473_600) * 10_000_000)
        let blob = Self.little(UInt32(0x101)) + Data(count: 4) + Self.little(time) + clientChallenge + Data(count: 4) + targetInfo + Data(count: 4)
        let proof = Self.hmac(key, serverChallenge + blob)
        let lm = hasCode ? Data(count: 24) : Self.hmac(key, serverChallenge + clientChallenge) + clientChallenge

        let codeAt = 72, headerSize = codeAt + 16
        var result = Self.signature + Self.little(UInt32(3)), payload = Data()
        // The last two: no workstation, and no session key, as no key is exchanged.
        for field in [lm, proof + blob, Self.utf16(domain), Self.utf16(user), Data(), Data()] {
            guard field.count <= UInt16.max else { return nil }
            result += Self.little(UInt16(field.count)) + Self.little(UInt16(field.count)) + Self.little(UInt32(headerSize + payload.count))
            payload += field
        }
        result += Self.little(flags) + Data(count: 8 + 16) + payload // version and integrity code
        if hasCode {
            let code = Self.hmac(Self.hmac(key, proof), Self.negotiate + challenge + result)
            result.replaceSubrange(codeAt..<headerSize, with: code)
        }
        return result
    }

    private static func number(_ data: Data, _ at: Int, _ size: Int) -> UInt64 {
        guard at + size <= data.count else { return 0 }
        return (0..<size).reduce(0) { $0 | UInt64(data[at + $1]) << (8 * UInt64($1)) }
    }
    private static func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func utf16(_ text: String) -> Data { text.utf16.reduce(into: Data()) { $0 += little($1) } }
    private static func hmac(_ key: Data, _ message: Data) -> Data {
        Data(HMAC<Insecure.MD5>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }
}

/// CryptoKit does not have it any more, and Windows still makes the key of an account with it.
enum MD4 {
    static func hash(_ message: Data) -> Data {
        var data = message
        data.append(0x80)
        while data.count % 64 != 56 { data.append(0) }
        data += withUnsafeBytes(of: UInt64(message.count * 8).littleEndian) { Data($0) }
        let rounds: [(f: (UInt32, UInt32, UInt32) -> UInt32, add: UInt32, order: [Int], shifts: [UInt32])] = [
            ({ $0 & $1 | ~$0 & $2 }, 0, Array(0..<16), [3, 7, 11, 19]),
            ({ $0 & $1 | $0 & $2 | $1 & $2 }, 0x5A82_7999, [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15], [3, 5, 9, 13]),
            ({ $0 ^ $1 ^ $2 }, 0x6ED9_EBA1, [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15], [3, 9, 11, 15])]
        var state: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476]
        let bytes = [UInt8](data)
        for block in stride(from: 0, to: bytes.count, by: 64) {
            let words = (0..<16).map { word in (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[block + word * 4 + $1]) << UInt32(8 * $1) } }
            var (a, b, c, d) = (state[0], state[1], state[2], state[3])
            for round in rounds {
                for (index, word) in round.order.enumerated() {
                    let sum = a &+ round.f(b, c, d) &+ words[word] &+ round.add, shift = round.shifts[index % 4]
                    (a, b, c, d) = (d, sum << shift | sum >> (32 - shift), b, c)
                }
            }
            state = zip(state, [a, b, c, d]).map { $0 &+ $1 }
        }
        return state.reduce(into: Data()) { result, word in withUnsafeBytes(of: word.littleEndian) { result += Data($0) } }
    }
}
