// SPDX-License-Identifier: GPL-3.0-or-later
// HTTP/1.1 for the sign-ins that belong to a connection and not to a request. URLSession does not tell which connection
// a request goes over, and macOS fails an NTLM handshake inside "Negotiate". macOS still checks the certificates.
import Foundation
import Network
import Synchronization

struct WireRequest: Sendable {
    enum Body: Sendable { case none, data(Data), file(URL, size: Int64) }
    var method: String, path: String
    var headers: [(String, String)] = []
    var body = Body.none
    /// How long the server may be silent.
    var timeout: TimeInterval = 30
}

struct WireResponse: Sendable {
    var status = 0
    var headers: [(name: String, value: String)] = []
    func values(_ name: String) -> [String] { headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value) }
    /// What comes after "Negotiate" in the challenge: empty at the start of a handshake, nil without such a challenge.
    var challenge: Data? {
        for part in values("WWW-Authenticate").flatMap({ $0.split(separator: ",") }) {
            let words = part.split(separator: " ")
            if words.first?.lowercased() == "negotiate" { return words.count > 1 ? Data(base64Encoded: String(words[1])) : Data() }
        }
        return nil
    }
}

/// One connection. It carries one request at a time.
final class WireConnection: Sendable {
    enum Failure: Error { case timedOut, refusedCertificate, broken(String, isLocalNetwork: Bool), closed }

    private struct State {
        var refused = false, isTimedOut = false, isUsable = true, operation = 0, lastUse = ContinuousClock.now
        var isSignedIn = false
    }

    private let connection: NWConnection
    private let hostHeader: String
    private let queue = DispatchQueue(label: "net.codingwonders.SdsManager.wire")
    private let state = Mutex(State())
    private let buffer = Mutex(Data())

    /// NTLM has signed this connection in.
    var isSignedIn: Bool {
        get { state.withLock { $0.isSignedIn } }
        set { state.withLock { $0.isSignedIn = newValue } }
    }
    /// Servers close a connection that is idle for long, so an old one is not used again.
    var isFresh: Bool { state.withLock { $0.isUsable && $0.lastUse.duration(to: .now) < .seconds(45) } && connection.state == .ready }

    init(_ endpoint: Endpoint, trusts: @escaping @Sendable (SecTrust) -> Bool) {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 20
        tcp.noDelay = true
        tcp.enableKeepalive = true
        var tls: NWProtocolTLS.Options?
        let refused = Flag()
        if endpoint.https {
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trust, done in
                let trust = sec_trust_copy_ref(trust).takeRetainedValue()
                SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, endpoint.host as CFString)) // the name has to fit, too
                let isGood = trusts(trust)
                if !isGood { refused.set() }
                done(isGood)
            }, DispatchQueue.global())
            tls = options
        }
        connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: UInt16(endpoint.port))!, using: NWParameters(tls: tls, tcp: tcp))
        hostHeader = String(endpoint.base.split(separator: "/")[1])
        self.refused = refused
    }

    private final class Flag: Sendable { // a flag that the check of the certificate can set
        private let value = Mutex(false)
        func set() { value.withLock { $0 = true } }
        var isSet: Bool { value.withLock { $0 } }
    }
    private let refused: Flag

    func close() {
        state.withLock { $0.isUsable = false }
        connection.cancel()
    }
    deinit { connection.cancel() }

    // MARK: Requests

    func open(timeout: TimeInterval) async throws {
        try await wait(timeout) { [connection, queue, refused] (done: Once<Void>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: done(.success(()))
                case .waiting(let error), .failed(let error):
                    let isLocalNetwork = connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                    done(.failure(refused.isSet ? Failure.refusedCertificate : Failure.broken(error.localizedDescription, isLocalNetwork: isLocalNetwork)))
                case .cancelled: done(.failure(Failure.closed))
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    /// - Parameter receive: Gets the body in pieces, and the size of all of it when the server tells.
    func send(_ request: WireRequest, sent: (Double) -> Void = { _ in }, receive: (WireResponse, Data, Int64?) throws -> Void) async throws -> WireResponse {
        state.withLock { $0.lastUse = .now }
        var size: Int64 = 0
        switch request.body {
        case .none: break
        case .data(let data): size = Int64(data.count)
        case .file(_, let length): size = length
        }
        var lines = ["\(request.method) /\(request.path) HTTP/1.1", "Host: \(hostHeader)", "Accept: application/json, application/problem+json"]
        lines += request.headers.map { "\($0.0): \($0.1)" }
        if size > 0 || request.method != "GET" { lines.append("Content-Length: \(size)") }
        // Nothing that was typed may start a line of its own.
        guard lines.allSatisfy({ !$0.contains(where: \.isNewline) }) else { throw Failure.closed }
        var head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)

        do {
            if case .file(let file, _) = request.body {
                try await write(head, request.timeout)
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                var done: Int64 = 0
                while done < size, let piece = try handle.read(upToCount: Int(min(256 * 1024, size - done))), !piece.isEmpty {
                    try await write(piece, request.timeout)
                    done += Int64(piece.count)
                    sent(Double(done) / Double(size))
                }
                guard done == size else { throw Failure.closed } // the file became shorter meanwhile
            } else {
                if case .data(let data) = request.body { head += data }
                try await write(head, request.timeout)
            }
            var response = WireResponse()
            repeat { response = try await readHead(request.timeout) } while (100..<200).contains(response.status)
            try await readBody(response, request.timeout, receive)
            state.withLock { $0.lastUse = .now }
            if response.values("Connection").contains(where: { $0.lowercased() == "close" }) { close() }
            return response
        } catch {
            close() // half an answer may still be on its way
            throw error
        }
    }

    private func readHead(_ timeout: TimeInterval) async throws -> WireResponse {
        let end = Data("\r\n\r\n".utf8)
        while true {
            if let head = buffer.withLock({ data -> Data? in
                guard let range = data.range(of: end) else { return nil }
                defer { data = Data(data[range.upperBound...]) }
                return Data(data[..<range.lowerBound])
            }) {
                var lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
                let first = lines.removeFirst().split(separator: " ")
                guard first.count >= 2, first[0].hasPrefix("HTTP/1."), let status = Int(first[1]) else { throw Failure.closed }
                return WireResponse(status: status, headers: lines.compactMap { line in
                    line.firstIndex(of: ":").map { (String(line[..<$0]), line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces)) }
                })
            }
            guard buffer.withLock({ $0.count }) < 256 * 1024, try await fill(timeout) else { throw Failure.closed }
        }
    }

    private func readBody(_ response: WireResponse, _ timeout: TimeInterval, _ receive: (WireResponse, Data, Int64?) throws -> Void) async throws {
        if response.status == 204 || response.status == 304 { return }
        if response.values("Transfer-Encoding").contains(where: { $0.lowercased().contains("chunked") }) {
            while true {
                let line = try await readLine(timeout)
                guard let size = Int64(line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else { throw Failure.closed }
                if size == 0 { break }
                try await read(size, timeout) { try receive(response, $0, nil) }
                guard try await readLine(timeout).isEmpty else { throw Failure.closed }
            }
            while try await !readLine(timeout).isEmpty {}
        } else if let text = response.values("Content-Length").first {
            guard let size = Int64(text), size >= 0 else { throw Failure.closed }
            try await read(size, timeout) { try receive(response, $0, size) }
        } else { // until the server closes
            while true {
                let piece = take(.max)
                if !piece.isEmpty { try receive(response, piece, nil) }
                if try await !fill(timeout) { break }
            }
            close()
        }
    }

    private func take(_ most: Int64) -> Data {
        buffer.withLock { data in
            let piece = Data(data.prefix(Int(min(most, Int64(data.count)))))
            data = Data(data.dropFirst(piece.count))
            return piece
        }
    }
    private func read(_ size: Int64, _ timeout: TimeInterval, _ receive: (Data) throws -> Void) async throws {
        var left = size
        while left > 0 {
            let piece = take(left)
            if piece.isEmpty {
                guard try await fill(timeout) else { throw Failure.closed }
            } else {
                left -= Int64(piece.count)
                try receive(piece)
            }
        }
    }
    private func readLine(_ timeout: TimeInterval) async throws -> String {
        while true {
            if let line = buffer.withLock({ data -> Data? in
                guard let range = data.range(of: Data("\r\n".utf8)) else { return nil }
                defer { data = Data(data[range.upperBound...]) }
                return Data(data[..<range.lowerBound])
            }) { return String(decoding: line, as: UTF8.self) }
            guard buffer.withLock({ $0.count }) < 64 * 1024, try await fill(timeout) else { throw Failure.closed }
        }
    }

    // MARK: Bytes

    /// False at the end of the connection.
    private func fill(_ timeout: TimeInterval) async throws -> Bool {
        let data: Data? = try await wait(timeout) { [connection] done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { data, _, isComplete, error in
                // "No message" is how it can say that the server is done.
                if let data, !data.isEmpty { done(.success(data)) } else if let error, error != .posix(.ENODATA) { done(.failure(Failure.broken(error.localizedDescription, isLocalNetwork: false))) } else { done(.success(nil)) }
            }
        }
        guard let data else { return false }
        buffer.withLock { $0 += data }
        return true
    }
    private func write(_ data: Data, _ timeout: TimeInterval) async throws {
        try await wait(timeout) { [connection] (done: Once<Void>) in
            connection.send(content: data, completion: .contentProcessed { error in
                done(error.map { .failure(Failure.broken($0.localizedDescription, isLocalNetwork: false)) } ?? .success(()))
            })
        }
    }

    /// Continues once, whoever comes first: the network, the time limit or a cancelled task.
    private final class Once<T: Sendable>: @unchecked Sendable { // the lock guards what changes
        private let lock = NSLock()
        private var waiting: CheckedContinuation<T, any Error>?
        init(_ waiting: CheckedContinuation<T, any Error>) { self.waiting = waiting }
        func callAsFunction(_ result: Result<T, any Error>) {
            lock.withLock { waiting.take() }?.resume(with: result)
        }
    }

    private func wait<T: Sendable>(_ timeout: TimeInterval, _ start: (Once<T>) -> Void) async throws -> T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let current = Mutex<Task<Void, Never>?>(nil)
            defer { current.withLock { $0?.cancel() } }
            do {
                return try await withCheckedThrowingContinuation { waiting in
                    let once = Once(waiting)
                    let limit = Task { [connection] in
                        guard (try? await Task.sleep(for: .seconds(timeout))) != nil else { return }
                        once(.failure(Failure.timedOut))
                        connection.cancel()
                    }
                    current.withLock { $0 = limit }
                    start(once)
                }
            } catch {
                try Task.checkCancellation()
                throw error
            }
        } onCancel: { connection.cancel() } // this ends what is waiting
    }
}
