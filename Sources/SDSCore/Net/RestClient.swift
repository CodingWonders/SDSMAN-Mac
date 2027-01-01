// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Synchronization

/// The REST interface of an SDS server. A cookie identifies the session after a sign-in with a password;
/// Windows sign-ins have connections of their own.
public final class RestClient: Sendable {
    public let endpoint: Endpoint
    private let session: URLSession
    private let gate: Gate
    private let negotiate: NegotiateClient?

    public convenience init(_ endpoint: Endpoint, trust: CertificateTrust = CertificateTrust()) {
        self.init(endpoint, trust: trust, account: nil)
    }

    init(_ endpoint: Endpoint, trust: CertificateTrust, account: NegotiateClient.Account?) {
        self.endpoint = endpoint
        let configuration = URLSessionConfiguration.ephemeral // cookies stay in memory
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["X-SDS-Request": "1"] // the server wants it, against requests from web pages
        let gate = Gate(endpoint: endpoint, trust: trust)
        self.gate = gate
        negotiate = account.map { NegotiateClient(endpoint, $0) { gate.accepts($0) } }
        session = URLSession(configuration: configuration, delegate: gate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    /// Ends a Windows sign-in, which lasts as long as its connections.
    func close() { negotiate?.close() }

    public enum Body: Sendable {
        case json(any Encodable & Sendable)
        case xml(String)
    }

    /// Sends a request and gives the body of the answer. Throws `SDSError`, or `CancellationError`.
    @discardableResult
    public func send(_ method: String, _ path: String, _ body: Body? = nil, timeout: TimeInterval = 30) async throws -> Data {
        guard let url = URL(string: endpoint.base + path) else {
            throw SDSError(tr("SdsServerEndpoint", "NotValidServerNameAddress.Message", endpoint.host))
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        switch body {
        case .json(let value):
            request.httpBody = try JSONEncoder().encode(value)
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        case .xml(let text):
            request.httpBody = Data(text.utf8)
            request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        case nil:
            break
        }

        if let negotiate {
            return try await wire(negotiate, WireRequest(method: method, path: path, headers: Self.headers(request), body: request.httpBody.map { .data($0) } ?? .none, timeout: timeout))
        }
        let (data, response) = try await answer { try await session.data(for: request) }
        guard (200..<300).contains(response.statusCode) else { throw Self.refusal(response.statusCode, data) }
        return data
    }

    /// Sends a file. The time limit is for a server that takes nothing any more, not for the whole file.
    func upload(_ file: URL, to path: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        guard let url = URL(string: endpoint.base + path), FileManager.default.isReadableFile(atPath: file.path) else {
            throw SDSError(tr("SourcePicker", "LocalFileDoesNotExist.Message", file.path))
        }
        var request = URLRequest(url: url, timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let negotiate {
            let size = try Int64(file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            return try await wire(negotiate, WireRequest(method: "POST", path: path, headers: Self.headers(request), body: .file(file, size: size), timeout: 600), sent: progress)
        }
        let watcher = Transfer(gate: gate, progress: progress)
        let (data, response) = try await answer { try await session.upload(for: request, fromFile: file, delegate: watcher) }
        guard (200..<300).contains(response.statusCode) else { throw Self.refusal(response.statusCode, data) }
        progress(1) // the last report can be late
        return data
    }

    /// Saves an answer as a file. One that is there already stays until all of the new one has come.
    func download(_ path: String, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let url = URL(string: endpoint.base + path) else { throw notAnSDSServer }
        let files = FileManager.default
        let file: URL
        if let negotiate {
            file = files.temporaryDirectory.appending(path: "sdsman-\(UUID().uuidString)")
            try await download(path, negotiate, to: file, progress)
        } else {
            let watcher = Transfer(gate: gate, progress: progress)
            let response: HTTPURLResponse
            (file, response) = try await answer { try await session.download(for: URLRequest(url: url, timeoutInterval: 600), delegate: watcher) }
            guard (200..<300).contains(response.statusCode) else {
                defer { try? files.removeItem(at: file) }
                throw Self.refusal(response.statusCode, (try? Data(contentsOf: file)) ?? Data())
            }
        }
        defer { try? files.removeItem(at: file) }
        // The folder is on the same disk as the destination, so that the last step cannot stop halfway.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: folder) }
        let complete = folder.appending(path: destination.lastPathComponent)
        try files.moveItem(at: file, to: complete)
        _ = try files.replaceItemAt(destination, withItemAt: complete)
    }

    // MARK: Windows sign-ins

    private static func headers(_ request: URLRequest) -> [(String, String)] {
        [("X-SDS-Request", "1")] + (request.value(forHTTPHeaderField: "Content-Type").map { [("Content-Type", $0)] } ?? [])
    }

    private func wire(_ client: NegotiateClient, _ request: WireRequest, sent: (Double) -> Void = { _ in }) async throws -> Data {
        var data = Data()
        let response = try await explained { try await client.send(request, sent: sent) { _, piece, _ in data += piece } }
        guard (200..<300).contains(response.status) else { throw Self.refusal(response.status, data) }
        return data
    }

    private func download(_ path: String, _ client: NegotiateClient, to file: URL, _ progress: (Double) -> Void) async throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var refusal = Data(), done: Int64 = 0
            let response = try await explained {
                try await client.send(WireRequest(method: "GET", path: path, headers: [("X-SDS-Request", "1")], timeout: 600)) { response, piece, size in
                    guard (200..<300).contains(response.status) else { return refusal += piece }
                    try handle.write(contentsOf: piece)
                    done += Int64(piece.count)
                    if let size, size > 0 { progress(Double(done) / Double(size)) }
                }
            }
            guard (200..<300).contains(response.status) else { throw Self.refusal(response.status, refusal) }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private func explained<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let failure as WireConnection.Failure {
            switch failure {
            case .timedOut: throw SDSError(tr("SdsRestClient", "ServerDidNotAnswerTime.Message", endpoint.host), kind: .connection)
            case .refusedCertificate:
                throw SDSError(tr("Mac", "CertificateNotTrusted.Message", endpoint.host), kind: .untrustedCertificate, certificate: gate.refused)
            case .broken(_, isLocalNetwork: true): throw SDSError(tr("Mac", "LocalNetwork.Message"), kind: .connection)
            case .broken(let reason, _): throw SDSError(tr("SdsRestClient", "CouldNotConnect.Label", endpoint.host, reason), kind: .connection)
            case .closed: throw SDSError(tr("SdsRestClient", "CouldNotConnect.Label", endpoint.host, URLError(.networkConnectionLost).localizedDescription), kind: .connection)
            }
        }
    }

    private func answer<T>(_ work: () async throws -> (T, URLResponse)) async throws -> (T, HTTPURLResponse) {
        do {
            let (body, response) = try await work()
            guard let response = response as? HTTPURLResponse else { throw notAnSDSServer }
            return (body, response)
        } catch let error as URLError {
            // Refusing a certificate looks like cancelling, too.
            if error.code == .cancelled {
                guard !Task.isCancelled, let certificate = gate.refused else { throw CancellationError() }
                throw SDSError(tr("Mac", "CertificateNotTrusted.Message", endpoint.host), kind: .untrustedCertificate, certificate: certificate)
            }
            throw describe(error)
        }
    }

    public func get<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try decode(await send("GET", path))
    }

    public func decode<T: Decodable>(_ data: Data, as type: T.Type = T.self) throws -> T {
        do {
            return try JSONDecoder.sds.decode(T.self, from: data)
        } catch {
            throw notAnSDSServer // something else answers at this address
        }
    }

    /// Encodes one segment of a path, or a value in a query.
    public static func segment(_ value: String) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }

    // MARK: Problems

    private var notAnSDSServer: SDSError {
        SDSError(tr("SdsRestClient", "ServerDoesNotKnowAddress.Message"), kind: .status(404))
    }

    private func describe(_ error: URLError) -> SDSError {
        switch error.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return SDSError(tr("Mac", "CertificateNotTrusted.Message", endpoint.host), kind: .untrustedCertificate)
        case .timedOut:
            return SDSError(tr("SdsRestClient", "ServerDidNotAnswerTime.Message", endpoint.host), kind: .connection)
        default:
            // The only place where macOS says that the user has not allowed the local network.
            if String(describing: error.userInfo["_NSURLErrorNWPathKey"] ?? "").contains("Local network prohibited") {
                return SDSError(tr("Mac", "LocalNetwork.Message"), kind: .connection)
            }
            return SDSError(tr("SdsRestClient", "CouldNotConnect.Label", endpoint.host, error.localizedDescription), kind: .connection)
        }
    }

    static func refusal(_ status: Int, _ body: Data) -> SDSError {
        struct Problem: Decodable { var title: String?, detail: String?, errors: [String: [String]]? }
        let problem = try? JSONDecoder().decode(Problem.self, from: body)
        let given = [problem?.detail, problem?.title].lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        let message = given ?? {
            switch status {
            case 401: tr("SdsRestClient", "ServerDidNotAcceptYour.Message")
            case 403: tr("SdsRestClient", "YourAccountNotAllowedDo.Message")
            case 404: tr("SdsRestClient", "ServerDoesNotKnowAddress.Message")
            case 429: tr("SdsRestClient", "TooManyAttemptsWaitFew.Message")
            default: tr("SdsRestClient", "ServerAnswered.Message", String(status), HTTPURLResponse.localizedString(forStatusCode: status))
            }
        }()
        let fields = (problem?.errors ?? [:]).sorted { $0.key < $1.key }
            .flatMap { field, messages in messages.map { field.isEmpty ? $0 : "\(field): \($0)" } }
        return SDSError(([message] + fields).joined(separator: "\n"), kind: .status(status), isExplained: given != nil)
    }
}

/// Reports how much of a file has gone or come. The gate still decides about servers and accounts.
private final class Transfer: NSObject, URLSessionTaskDelegate {
    private let gate: Gate
    private let progress: @Sendable (Double) -> Void
    private let observation = Mutex<NSKeyValueObservation?>(nil)

    init(gate: Gate, progress: @escaping @Sendable (Double) -> Void) {
        self.gate = gate
        self.progress = progress
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard task is URLSessionDownloadTask else { return }
        let progress = progress
        let new = task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
        observation.withLock { [new = UncheckedBox(new)] in $0 = new.value }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData sent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend total: Int64) {
        if total > 0 { progress(Double(totalBytesSent) / Double(total)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await gate.urlSession(session, task: task, didReceive: challenge)
    }
}

struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// Decides which servers and accounts the connection may be used with.
private final class Gate: NSObject, URLSessionTaskDelegate {
    private let endpoint: Endpoint
    private let trust: CertificateTrust
    private let last = Mutex<ServerCertificate?>(nil)

    var refused: ServerCertificate? { last.withLock { $0 } }

    init(endpoint: Endpoint, trust: CertificateTrust) {
        self.endpoint = endpoint
        self.trust = trust
    }

    /// An SDS server never redirects. Following one could take the password somewhere else, or off HTTPS.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // No other account than the typed one is ever offered.
        guard let server = challenge.protectionSpace.serverTrust else { return (.rejectProtectionSpace, nil) }
        return accepts(server) ? (.useCredential, URLCredential(trust: server)) : (.cancelAuthenticationChallenge, nil)
    }

    /// Whether macOS or the user trusts the certificate. One that is refused is kept, to be shown.
    func accepts(_ server: SecTrust) -> Bool {
        var error: CFError?
        if SecTrustEvaluateWithError(server, &error) { return true }
        guard let leaf = (SecTrustCopyCertificateChain(server) as? [SecCertificate])?.first else { return false }
        let certificate = ServerCertificate(leaf, problem: error.map { CFErrorCopyDescription($0) as String } ?? "")
        if trust.trusts(certificate, of: endpoint) { return true }
        last.withLock { $0 = certificate }
        return false
    }
}
