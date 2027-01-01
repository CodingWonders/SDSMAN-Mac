// SPDX-License-Identifier: GPL-3.0-or-later
// Against the stand-in server.
import Foundation
import Testing
@testable import SDSCore

@Suite struct ServerTests {
    private func signIn(_ server: MockServer, _ user: String, _ password: String, https: Bool = false) async throws -> Session {
        try await Session.signIn(to: Endpoint("127.0.0.1:\(server.port)", https: https), userName: user, password: password)
    }

    private func problem(_ work: () async throws -> Void) async -> SDSError? {
        do { try await work() } catch { return error as? SDSError }
        return nil
    }

    @Test func signsInReadsEverythingAndSignsOut() async throws {
        let server = try await MockServer()
        let session = try await signIn(server, " admin ", "admin")
        #expect(session.account.name == "SDS\\admin" && session.account.isAdmin == true)
        #expect(try await session.serverInfo().counts?.computers == 40)
        // Every kind of item has to be read, times included.
        let c = session.client
        #expect(try await c.get("api/image-groups", as: [ImageGroup].self).count == 3)
        #expect(try await c.get("api/images", as: [InstallImage].self).first?.createdUtc != nil)
        #expect(try await c.get("api/drivers", as: [DriverPackage].self).first?.hardwareIds?.count == 1)
        #expect(try await c.get("api/driver-groups", as: [DriverGroup].self).first?.filters?.first?.values == ["Latitude 7440"])
        #expect(try await c.get("api/computers", as: [Computer].self).count == 40)
        #expect(try await c.get("api/pending-devices", as: [PendingDevice].self).isEmpty == false)
        #expect(try await c.get("api/multicast", as: [Transmission].self).first?.name == "Windows 11 Pro")
        #expect(try await c.get("api/client-logs", as: [ClientLogEntry].self).first?.timestampUtc != nil)
        try await c.send("POST", "api/image-groups/\(RestClient.segment("Ünïcode 组"))/compact")
        #expect(try await c.get("api/jobs", as: [Job].self).first?.description == "Compact Ünïcode 组")

        await session.signOut()
        #expect(await problem { _ = try await session.serverInfo() }?.kind == .status(401))
    }

    @Test func refusesWrongPasswordsAndStrangers() async throws {
        let server = try await MockServer()
        let wrong = await problem { _ = try await signIn(server, "admin", "no") }
        #expect(wrong?.kind == .status(401) && wrong?.message.hasPrefix("Wrong user name or password") == true)
        let stranger = await problem { _ = try await signIn(server, "nobody", "nobody") }
        #expect(stranger?.kind == .status(403) && stranger?.message.contains("SDS\\nobody") == true)
        #expect(server.log.contains("/api/auth/logout")) // the session does not stay behind
        #expect(await problem { _ = try await signIn(server, "", "x") }?.kind == .input)
        #expect(try await signIn(server, "reader", "reader").account.isAdmin == false)
    }

    @Test func sendsNothingToAnUntrustedServer() async throws {
        let server = try await MockServer(tls: true)
        let refused = await problem { _ = try await signIn(server, "admin", "admin", https: true) }
        #expect(refused?.kind == .untrustedCertificate)
        #expect(!server.log.contains("/api/auth"))

        let certificate = try #require(refused?.certificate)
        #expect(certificate.subject == "localhost" && certificate.issuer == "localhost" && certificate.thumbprint.count == 64)
        #expect(try #require(certificate.validTo) > .now && !certificate.problem.isEmpty)

        // Trusting it is for this server only, and for this certificate only.
        let endpoint = try Endpoint("127.0.0.1:\(server.port)", https: true)
        var elsewhere = CertificateTrust()
        elsewhere.trust(certificate, of: try Endpoint("127.0.0.1:1", https: true))
        #expect(await problem { _ = try await Session.signIn(to: endpoint, userName: "admin", password: "admin", trust: elsewhere) }?.kind == .untrustedCertificate)
        let other = CertificateTrust(["127.0.0.1:\(server.port)/\(String(repeating: "0", count: 64))"])
        #expect(await problem { _ = try await Session.signIn(to: endpoint, userName: "admin", password: "admin", trust: other) }?.kind == .untrustedCertificate)
        #expect(!server.log.contains("/api/auth"))

        var trust = other
        trust.trust(certificate, of: endpoint)
        #expect(trust.entries.count == 1)
        #expect(try await Session.signIn(to: endpoint, userName: "admin", password: "admin", trust: trust).account.isAdmin == true)
    }

    @Test func saysWhenThereIsNoServer() async throws {
        _ = english
        let port = try MockServer.freePort()
        let lost = await problem { _ = try await Session.signIn(to: Endpoint("127.0.0.1:\(port)", https: false), userName: "a", password: "b") }
        #expect(lost?.kind == .connection && lost?.message.hasPrefix("Could not connect to 127.0.0.1") == true)
    }

    /// Waits for an event, but not for long.
    @MainActor private final class Events {
        var all: [ServerWatcher.Event] = []
        func wait(for event: ServerWatcher.Event, seconds: Double = 12) async -> Bool {
            let end = ContinuousClock.now + .seconds(seconds)
            while !all.contains(event), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
            return all.contains(event)
        }
    }

    @MainActor @Test func hearsOfChangesAndOfTheEnd() async throws {
        let server = try await MockServer()
        let session = try await signIn(server, "admin", "admin")
        let events = Events()
        let watcher = ServerWatcher(session.client) { events.all.append($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(400))
        // The first change can come before the watcher knows where it starts.
        var made = 0, isHeard = false
        while !isHeard, made < 4 {
            made += 1
            try await session.client.send("POST", "api/image-groups", .json(["name": "New \(made)"]))
            isHeard = await events.wait(for: .changed(["imageGroups"]), seconds: 3)
        }
        #expect(isHeard)
        #expect(try await session.imageGroups().count == 3 + made)
        await session.signOut()
        watcher.checkNow()
        #expect(await events.wait(for: .ended, seconds: 5))
        #expect(!events.all.contains(.lost))
    }

    @MainActor @Test func hearsOfALostConnectionAndItsReturn() async throws {
        let server = try await MockServer()
        let session = try await signIn(server, "admin", "admin")
        let events = Events()
        let watcher = ServerWatcher(session.client) { events.all.append($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))
        server.pause()
        #expect(await events.wait(for: .lost))
        // The stand-in forgets its sessions when it starts again, so the session is over then.
        try await server.resume()
        watcher.checkNow()
        #expect(await events.wait(for: .ended))
    }

    @Test func asksWithFilters() async throws {
        let server = try await MockServer()
        let session = try await signIn(server, "reader", "reader")
        var drivers = Session.DriverQuery()
        drivers.search = "a&b"
        drivers.enabled = "true"
        _ = try await session.drivers(drivers)
        #expect(server.log.contains("GET /api/drivers?search=a%26b&enabled=true"))
        #expect(try await session.pendingDevices(status: "Pending").count == 3)
        #expect(try await session.packages(in: "Latitude 7440").count == 2)
        #expect(try await session.settings().text("pendingMaxRetries") == "2160")
        #expect(try await session.settings().flag("joinDomain"))
        #expect(try await session.hasClientUnattend("amd64") == false)
        #expect(try await session.transmission(ItemID("1")).name == "Windows 11 Pro")

        var logs = Session.LogQuery()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        logs.from = Date(server: "2026-01-31T15:00:00Z")
        logs.to = logs.from
        #expect(logs.path(utc) == "api/client-logs?from=2026-01-31T00%3A00%3A00Z&to=2026-02-01T00%3A00%3A00Z&take=200")
    }

    @Test func canBeCancelled() async throws {
        let server = try await MockServer()
        let session = try await signIn(server, "admin", "admin")
        let token = try await session.client.get("api/changes", as: [String: AnyValue].self)["token"]?.text ?? ""
        let waiting = Task { try await session.client.send("GET", "api/changes?since=\(token)&wait=20", timeout: 25) }
        try await Task.sleep(for: .milliseconds(200))
        let start = ContinuousClock.now
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(ContinuousClock.now - start < .seconds(3))
    }
}

struct AnyValue: Decodable {
    var text: String?
    init(from decoder: any Decoder) throws { text = try? decoder.singleValueContainer().decode(String.self) }
}
