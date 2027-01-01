// SPDX-License-Identifier: GPL-3.0-or-later
// The sign-in with a Windows account, and the HTTP client that it needs.
import Foundation
import Testing
@testable import SDSCore

/// A program of the tests in Python, on a port of its own.
final class Helper {
    let port: Int
    private let process = Process()
    private let output = Pipe()

    init(_ arguments: (Int) -> [String]) async throws {
        _ = english
        port = try MockServer.freePort()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = arguments(port)
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let end = ContinuousClock.now + .seconds(10)
        while !MockServer.answers(port), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
    }
    /// Ends the program and gives what it said.
    func finish() -> String {
        process.terminate()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
    deinit { process.terminate() }

    static func proxy(for server: MockServer, mic: Bool = false) async throws -> Helper {
        try await Helper { [project.appending(path: "Tests/mock/ntlm_proxy.py").path, "--port", String($0), "--upstream", String(server.port)] + (mic ? ["--mic"] : []) }
    }
}

@Suite struct NTLMTests {
    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    @Test func md4() {
        #expect(hex(MD4.hash(Data())) == "31d6cfe0d16ae931b73c59d7e0c089c0")
        #expect(hex(MD4.hash(Data("abc".utf8))) == "a448017aaf21d8525fc10ae87aa6729d")
        #expect(hex(MD4.hash(Data("12345678901234567890123456789012345678901234567890123456789012345678901234567890".utf8))) == "e33b4ddc9c38f2199c3e7b164fcc0536")
    }

    /// The example of [MS-NLMP] 4.2.4.
    @Test func example() throws {
        #expect(hex(NTLM.responseKey(user: "User", domain: "Domain", password: "Password")) == "0c868a403bfd7a93a3001ef22ef02e3f")
        func utf16(_ text: String) -> Data { text.utf16.reduce(into: Data()) { $0 += [UInt8($1 & 255), UInt8($1 >> 8)] } }
        var info = Data([2, 0, 12, 0]) + utf16("Domain")
        info += Data([1, 0, 12, 0]) + utf16("Server")
        info += Data(count: 4)
        var challenge = Data("NTLMSSP\0".utf8)
        challenge += [2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x33, 0x82, 0x8a, 0xe2] as [UInt8]
        challenge += [1, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef, 0, 0, 0, 0, 0, 0, 0, 0] as [UInt8]
        challenge += [UInt8(info.count), 0, UInt8(info.count), 0, 48, 0, 0, 0] as [UInt8]
        challenge += info
        let ntlm = NTLM(userName: "Domain\\User", password: "Password")
        let answer = try #require(ntlm.authenticate(challenge, clientChallenge: Data(repeating: 0xaa, count: 8), now: Date(timeIntervalSince1970: -11_644_473_600)))
        #expect(hex(answer[88..<112]) == "86c35097ac9cec102554764a57cccc19aaaaaaaaaaaaaaaa")
        #expect(hex(answer[112..<128]) == "68cd0ab851e51c96aabc927bebef6a1c")
    }

    @Test func refusesNonsense() {
        let ntlm = NTLM(userName: "a", password: "b")
        #expect(ntlm.authenticate(Data()) == nil && ntlm.authenticate(Data(repeating: 1, count: 60)) == nil)
        let head = Data("NTLMSSP\0".utf8) + Data([2, 0, 0, 0]) + Data(count: 28)
        var challenge = head + Data([255, 255, 255, 255, 48, 0, 0, 0])
        #expect(ntlm.authenticate(challenge) == nil, "the target info ends after the message")
        challenge = head + Data([4, 0, 4, 0, 48, 0, 0, 0, 1, 0, 255, 255])
        #expect(ntlm.authenticate(challenge) != nil, "a part that is too long is left out")
    }
}

@Suite struct WindowsSignInTests {
    private func signIn(_ port: Int, _ user: String = "SDS\\admin", _ password: String = "admin") async throws -> Session {
        try await Session.signIn(to: Endpoint("127.0.0.1:\(port)", https: false), method: .windows, userName: user, password: password)
    }
    private func problem(_ work: () async throws -> Void) async -> SDSError? {
        do { try await work() } catch { return error as? SDSError }
        return nil
    }

    @Test(arguments: [false, true]) func worksLikeTheOther(mic: Bool) async throws {
        let server = try await MockServer(), proxy = try await Helper.proxy(for: server, mic: mic)
        let session = try await signIn(proxy.port)
        #expect(session.account.isAdmin == true && session.method == .windows)
        #expect(try await session.computers().count == 40)
        try await session.createImageGroup("Tést 组", description: "")
        #expect(try await session.imageGroups().contains { $0.name == "Tést 组" })
        #expect(await problem { try await session.createImageGroup("Tést 组", description: "") }?.kind == .status(409))
        // At the same time: each has a connection of its own.
        async let a = session.jobs(), b = session.allImages(), c = session.computers()
        #expect(try await (a.count, b.isEmpty, c.count) == (0, false, 40))

        let file = server.folder.appending(path: "big.wim")
        try Data(repeating: 7, count: 3_000_000).write(to: file)
        let progress = AsyncStream<Double>.makeStream()
        let id = try await session.upload(file) { progress.continuation.yield($0) }
        progress.continuation.finish()
        #expect(await progress.stream.reduce(0) { max($0, $1) } == 1)
        #expect(try await session.inspect(.upload(id)).count == 3)
        #expect(server.log.split(separator: "\n").count { $0.hasPrefix("POST /api/uploads") } == 1)

        let job = try await session.export(try #require(try await session.allImages().first), to: nil, appends: false, name: "", description: "")
        let target = server.folder.appending(path: "out.wim")
        try Data("old".utf8).write(to: target)
        try await session.downloadFile(of: job, to: target) { _ in }
        #expect(try Data(contentsOf: target).starts(with: Data("MSWIM".utf8)))
        await session.signOut()
        let signIns = proxy.finish().split(separator: "\n")
        #expect(signIns.count < 6 && signIns.allSatisfy { $0 == "sign-in admin" }, "connections are used again: \(signIns)")
    }

    @Test func refusals() async throws {
        let server = try await MockServer(), proxy = try await Helper.proxy(for: server)
        let refused = await problem { _ = try await signIn(proxy.port, "SDS\\admin", "wrong") }
        #expect(refused?.kind == .status(401) && refused?.message == tr("LinuxSignIn", "AccountRejected.Message"))
        #expect(await problem { _ = try await signIn(proxy.port, "OTHER\\admin") }?.kind == .status(401))
        #expect(try await signIn(proxy.port, ".\\reader", "reader").account.isAdmin == false)
        #expect(await problem { _ = try await signIn(MockServer.freePort()) }?.kind == .connection)
    }

    @Test func liveUpdates() async throws {
        let server = try await MockServer(), proxy = try await Helper.proxy(for: server)
        let session = try await signIn(proxy.port)
        let token = try await session.client.get("api/changes?wait=0", as: [String: JSONValue].self)["token"]?.text ?? ""
        async let answer = session.client.get("api/changes?wait=10&since=\(token)", as: [String: JSONValue].self)
        try await Task.sleep(for: .milliseconds(300))
        try await session.createImageGroup("Now", description: "")
        #expect(try await answer["changed"] == .array([.string("imageGroups")]))
        // One that is given up ends at once.
        let start = ContinuousClock.now
        let long = Task { try await session.client.send("GET", "api/changes?wait=10&since=999") }
        let poll = Task { try await session.client.send("GET", "api/changes?wait=10&since=\(try await session.client.get("api/changes?wait=0", as: [String: JSONValue].self)["token"]?.text ?? "")") }
        try await Task.sleep(for: .milliseconds(300))
        long.cancel()
        poll.cancel()
        await #expect(throws: CancellationError.self) { try await poll.value }
        #expect(ContinuousClock.now - start < .seconds(3))
    }

    /// The certificate is checked before an account is offered.
    @Test func certificates() async throws {
        let server = try await MockServer(tls: true)
        let endpoint = try Endpoint("127.0.0.1:\(server.port)", https: true)
        func attempt(_ trust: CertificateTrust) async -> SDSError? {
            await problem { _ = try await Session.signIn(to: endpoint, method: .windows, userName: "a", password: "b", trust: trust) }
        }
        let refused = await attempt(CertificateTrust())
        #expect(refused?.kind == .untrustedCertificate)
        #expect(server.log.isEmpty)
        var trust = CertificateTrust()
        trust.trust(try #require(refused?.certificate), of: endpoint)
        #expect(await attempt(trust)?.kind == .status(401), "it gets as far as the account")
        #expect(server.log.contains("GET /api/auth/me"))
    }

    @Test func noTicket() async throws {
        // Whoever runs the tests may have one.
        guard (try? await NegotiateClient.ticketOwner()) == nil else { return }
        _ = english
        let error = await problem { _ = try await Session.signIn(to: Endpoint("sds.example.com", https: true), method: .kerberos) }
        #expect(error?.kind == .status(401) && error?.message.contains("kinit") == true)
    }

    @Test func formsOfAnswers() async throws {
        let script = """
        import socket, sys
        s = socket.create_server(("127.0.0.1", int(sys.argv[1])))
        body = {b"/chunked": b"HTTP/1.1 200 OK\\r\\nTransfer-Encoding: chunked\\r\\n\\r\\n5;x=y\\r\\nhello\\r\\n6\\r\\n world\\r\\n0\\r\\nA: b\\r\\n\\r\\n",
                b"/early": b"HTTP/1.1 100 Continue\\r\\n\\r\\nHTTP/1.1 200 OK\\r\\ncontent-length: 2\\r\\n\\r\\nok",
                b"/open": b"HTTP/1.1 200 OK\\r\\n\\r\\nuntil the end", b"/none": b"HTTP/1.1 204 No Content\\r\\n\\r\\n",
                b"/short": b"HTTP/1.1 200 OK\\r\\nContent-Length: 99\\r\\n\\r\\nshort", b"/junk": b"what?\\r\\n\\r\\n"}
        while True:
            c, _ = s.accept()
            while data := c.recv(9999):
                path = data.split(b" ")[1]
                for byte in body.get(path, b""): c.sendall(bytes([byte]))
                if path in (b"/open", b"/short", b"/junk"): break
            c.close()
        """
        let helper = try await Helper { ["-c", script, String($0)] }
        let endpoint = try Endpoint("127.0.0.1:\(helper.port)", https: false)
        func get(_ path: String, timeout: TimeInterval = 5) async throws -> (Int, String) {
            let connection = WireConnection(endpoint) { _ in true }
            defer { connection.close() }
            try await connection.open(timeout: 5)
            var text = Data()
            let response = try await connection.send(WireRequest(method: "GET", path: path, timeout: timeout)) { text += $1; _ = ($0, $2) }
            return (response.status, String(decoding: text, as: UTF8.self))
        }
        #expect(try await get("chunked") == (200, "hello world"))
        #expect(try await get("early") == (200, "ok"))
        #expect(try await get("open") == (200, "until the end"))
        #expect(try await get("none") == (204, ""))
        await #expect(throws: WireConnection.Failure.self) { try await get("short") }
        await #expect(throws: WireConnection.Failure.self) { try await get("junk") }
        let start = ContinuousClock.now
        await #expect(throws: WireConnection.Failure.self) { try await get("silent", timeout: 0.5) }
        #expect(ContinuousClock.now - start < .seconds(3))
        await #expect(throws: WireConnection.Failure.self) { try await get("x HTTP/1.1\r\nEvil: 1") }
    }

    /// In the login keychain, under a name that nothing else has. Removed at the end.
    @Test func keychain() async throws {
        let store = Keychain(service: "SDSMAN test \(UUID().uuidString)"), endpoint = try Endpoint("sds", https: true)
        #expect(await store.has("Me", on: endpoint) == false)
        #expect(try await store.read("Me", on: endpoint) == nil)
        try await store.save("öne", "Me", on: endpoint)
        try await store.save("two 组", " me ", on: endpoint)
        #expect(try await store.read("ME", on: endpoint) == "two 组")
        #expect(try await store.has("me", on: Endpoint("sds:1", https: true)) == false)
        await store.forget("Me", on: endpoint)
        #expect(await store.has("Me", on: endpoint) == false)
    }
}
