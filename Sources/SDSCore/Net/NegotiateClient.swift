// SPDX-License-Identifier: GPL-3.0-or-later
// Requests of a Windows sign-in, over connections that are kept.
import Foundation
import Synchronization

final class NegotiateClient: Sendable {
    enum Account: Sendable { case ticket, ntlm(NTLM) }

    private let endpoint: Endpoint
    private let account: Account
    private let trusts: @Sendable (SecTrust) -> Bool
    private let idle = Mutex<(list: [WireConnection], isClosed: Bool)>(([], false))
    private static let tokens = DispatchQueue(label: "net.codingwonders.SdsManager.kerberos", attributes: .concurrent)

    init(_ endpoint: Endpoint, _ account: Account, trusts: @escaping @Sendable (SecTrust) -> Bool) {
        self.endpoint = endpoint
        self.account = account
        self.trusts = trusts
    }

    /// Forgets the connections, and with them the sign-in.
    func close() {
        idle.withLock { idle in
            idle.list.forEach { $0.close() }
            idle = ([], true)
        }
    }
    deinit { close() }

    func send(_ request: WireRequest, sent: (Double) -> Void = { _ in }, receive: (WireResponse, Data, Int64?) throws -> Void) async throws -> WireResponse {
        let kept = idle.withLock { idle -> WireConnection? in
            idle.list.removeAll { !$0.isFresh }
            return idle.list.popLast()
        }
        if let kept {
            var hasAnswer = false
            do {
                return try await exchange(request, kept, sent) { hasAnswer = true; try receive($0, $1, $2) }
            } catch where request.method == "GET" && !hasAnswer && Self.isLost(error) {
                // The server had closed it meanwhile. Only what changes nothing is sent again.
            }
        }
        let new = WireConnection(endpoint, trusts: trusts)
        do {
            try await new.open(timeout: min(request.timeout, 30))
            return try await exchange(request, new, sent, receive)
        } catch {
            new.close()
            throw error
        }
    }

    private static func isLost(_ error: any Error) -> Bool {
        switch error as? WireConnection.Failure { case .closed, .broken: true; default: false }
    }

    private func exchange(_ request: WireRequest, _ connection: WireConnection, _ sent: (Double) -> Void, _ receive: (WireResponse, Data, Int64?) throws -> Void) async throws -> WireResponse {
        var response: WireResponse
        switch account {
        case .ntlm(let ntlm):
            // First without the request, so that a file is not sent for nothing.
            if !connection.isSignedIn {
                if let refusal = try await signIn(connection, ntlm) { return refusal }
                connection.isSignedIn = true
            }
            response = try await connection.send(request, sent: sent, receive: receive)
        case .ticket:
            // Kerberos signs in each request.
            let shake = Handshake(host: endpoint.host)
            var token = try await shake.next(nil)
            var rounds = 0
            while true {
                var request = request
                if let token { request.headers.append(("Authorization", "Negotiate " + token.base64EncodedString())) }
                response = try await connection.send(request, sent: sent, receive: receive)
                rounds += 1
                guard response.status == 401, let challenge = response.challenge, !challenge.isEmpty, rounds < 4 else { break }
                token = try await shake.next(challenge)
                if token == nil { break }
            }
        }
        idle.withLock { idle in
            // After a refusal, the next request signs in anew.
            if response.status == 401 || idle.isClosed || idle.list.count >= 4 || !connection.isFresh { connection.close() } else { idle.list.append(connection) }
        }
        return response
    }

    /// Nil when it worked, otherwise the refusal.
    private func signIn(_ connection: WireConnection, _ ntlm: NTLM) async throws -> WireResponse? {
        func ask(_ token: Data) async throws -> WireResponse {
            try await connection.send(WireRequest(method: "GET", path: "api/auth/me", headers: [("X-SDS-Request", "1"), ("Authorization", "Negotiate " + token.base64EncodedString())])) { _, _, _ in }
        }
        let first = try await ask(NTLM.negotiate)
        guard first.status == 401 else { return first.status == 404 ? first : nil }
        guard let challenge = first.challenge, let answer = ntlm.authenticate(challenge) else { return first }
        let second = try await ask(answer)
        return second.status == 401 ? second : nil
    }

    /// The Kerberos library waits for the network, so it stays off the threads of Swift tasks.
    private final class Handshake: @unchecked Sendable { // used by one request, one step after the other
        private let shake: KerberosHandshake
        init(host: String) { shake = KerberosHandshake(host: host) }
        func next(_ token: Data?) async throws -> Data? {
            try await withCheckedThrowingContinuation { waiting in
                NegotiateClient.tokens.async { waiting.resume(with: Result { try self.shake.next(token) }) }
            }
        }
    }

    static func ticketOwner() async throws -> String {
        try await withCheckedThrowingContinuation { waiting in tokens.async { waiting.resume(with: Result { try KerberosHandshake.ticketOwner() }) } }
    }
}
