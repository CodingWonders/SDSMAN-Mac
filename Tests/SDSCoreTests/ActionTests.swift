// SPDX-License-Identifier: GPL-3.0-or-later
// Everything that changes something, against the stand-in server.
import Foundation
import Testing
@testable import SDSCore

@Suite struct InputTests {
    @Test func addresses() {
        #expect(Input.mac("00:11:22:aa:bb:cc") == "00-11-22-AA-BB-CC" && Input.mac("001122aabbcc") == "00-11-22-AA-BB-CC")
        #expect(Input.mac("00-11-22-33-44") == nil && Input.mac("00-11-22-33-44-GG") == nil && Input.mac("") == nil)
        #expect(Input.guid("{4c4c4544-0051-3510-8052-b4c04f4a3132}") == "4C4C4544-0051-3510-8052-B4C04F4A3132" && Input.guid("4C4C") == nil)
    }
    @Test func names() {
        _ = english
        #expect(Input.isFileName("Windows 11") && !Input.isFileName("a/b") && !Input.isFileName("..") && !Input.isFileName("a\"b"))
        #expect(Input.problem(withComputerName: "PC-01") == nil)
        for name in ["", "12345", "PC 1", "PC_1", "ÄPC", "ABCDEFGHIJKLMNOP"] { #expect(Input.problem(withComputerName: name) != nil, "\(name)") }
        #expect(Input.wholeNumber(" 12 ") == 12 && Input.wholeNumber("1.5") == nil && Input.wholeNumber("99999999999") == nil)
    }
    @Test func questions() {
        _ = english
        #expect(askAbout("Image.Delete", ["A"]).title == "Delete the image A?")
        #expect(askAbout("Image.Delete", (1...11).map(String.init)).text.split(separator: "\n").count == 11)
        #expect(askAbout("Image.Delete", (1...12).map(String.init)).text.hasSuffix("10\nand 2 more"))
        #expect(countText(1, "Image.Deleted") == "Image deleted." && countText(3, "Image.Deleted") == "3 images deleted.")
    }
    @Test func unattend() throws {
        _ = english
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: file) }
        try "\u{FEFF}<?xml version=\"1.0\" encoding=\"utf-8\"?><unattend/>\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(try Input.unattend(at: file).hasPrefix("<?xml"))
        try "<unattend>".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: SDSError.self) { try Input.unattend(at: file) }
    }
    @Test func eachItemOnItsOwn() async {
        let result = await forEach([1, 2, 3], name: { "Item \($0)" }) { if $0 == 2 { throw SDSError("no") } }
        #expect(result.left == [2] && result.problem == "Item 2: no")
        #expect(throws: CancellationError.self) { try Outcome(left: [1]).check() }
    }
}

@Suite struct ActionTests {
    private func signIn(_ server: MockServer, _ user: String = "admin") async throws -> Session {
        try await Session.signIn(to: Endpoint("127.0.0.1:\(server.port)", https: false), userName: user, password: user)
    }
    private func problem(_ work: () async throws -> Void) async -> SDSError? {
        do { try await work() } catch { return error as? SDSError }
        return nil
    }
    private func finish(_ job: Job, _ session: Session) async throws -> Job {
        var job = job
        let end = ContinuousClock.now + .seconds(15)
        while !job.isFinished, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            job = try await session.job(job.id)
        }
        #expect(job.status == "Succeeded", "\(job.error ?? "")")
        return job
    }

    @Test func imageGroups() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        try await session.createImageGroup("Tést & 组", description: " ")
        #expect(server.log.contains("\"description\":null"))
        #expect(await problem { try await session.createImageGroup("tést & 组", description: "") }?.kind == .status(409))
        var group = try #require(try await session.imageGroups().last)
        try await session.edit(group, name: group.name, description: "Same name")
        #expect(server.log.contains("\"name\":null"))
        try await session.edit(group, name: "New", description: "")
        group = try #require(try await session.imageGroups().last)
        #expect(group.name == "New")
        var list = try await session.accessList(of: group)
        list.inheritFromParent = false
        list.entries?.append(.init(identity: "SDS\\Someone", access: "Modify", allow: false))
        list.entries?.append(.init()) // left empty by the user
        try await session.set(list, of: group)
        let now = try await session.accessList(of: group)
        #expect(now.inheritFromParent == false && now.entries?.filter { $0.inherited == false }.map(\.identity) == ["SDS\\Technicians", "SDS\\Someone"])
        #expect(try await finish(session.compact(group), session).resultText.contains("bytesReclaimed: 123456789"))
        let full = try #require(try await session.imageGroups().first)
        #expect(await problem { try await session.delete(full, withImages: false) }?.kind == .status(409))
        try await session.delete(full, withImages: true)
        #expect(try await session.imageGroups().contains { $0.name == full.name } == false)
    }

    @Test func addsImagesFromAFile() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        let file = server.folder.appending(path: "Ïnstall & more.wim")
        try Data(repeating: 7, count: 3_000_000).write(to: file)
        let progress = AsyncStream<Double>.makeStream()
        let id = try await session.upload(file) { progress.continuation.yield($0) }
        progress.continuation.finish()
        var last = 0.0
        for await value in progress.stream { last = value }
        #expect(last == 1)
        let found = try await session.inspect(.upload(id))
        #expect(found.map(\.index) == [1, 2, 3] && found[1].languages == ["en-US", "de-DE"])
        var images = Session.NewImages()
        (images.indexes, images.name, images.isEnabled, images.unattend) = ([2], "Mine", false, "<unattend/>")
        _ = try await finish(session.add(images, from: .upload(id), to: "Windows 11"), session)
        let added = try #require(try await session.images(in: "Windows 11").last)
        #expect(added.name == "Mine" && added.enabled == false && added.hasUnattend == true)
        await session.discardUpload(id)
        #expect(await problem { _ = try await session.inspect(.upload(id)) } != nil)
        #expect(await problem { _ = try await session.upload(URL(filePath: "/no/such.wim")) { _ in } }?.kind == .input)
    }

    @Test func images() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        var image = try #require(try await session.allImages().first)
        func again() async throws -> InstallImage { try #require(try await session.allImages().first { $0.id == image.id }) }
        try await session.enable(image, false)
        try await session.edit(image, name: "Renamed", description: "", priority: 7)
        try await session.setUnattend("<unattend/>", of: image)
        try await session.set([Filter(type: "Model", policy: "Exclude", values: ["X"])], of: image)
        image = try await again()
        #expect(image.enabled == false && image.name == "Renamed" && image.description == "" && image.priority == 7 && image.hasUnattend == true)
        #expect(try await session.filters(of: image).first?.values == ["X"])
        try await session.setUnattend(nil, of: image)
        #expect(try await again().hasUnattend == false)
        try await session.set(session.accessList(of: image), of: image)

        _ = try await finish(session.copy(image, to: "Windows Server", moves: false, name: "Copy"), session)
        #expect(try await session.images(in: "Windows Server").contains { $0.name == "Copy" })
        _ = try await finish(session.copy(image, to: "Windows Server", moves: true), session)
        #expect(try await again().groupName == "Windows Server")
        _ = try await finish(session.replace(image, from: .server("D:\\a.wim"), index: 1), session)

        let onServer = try await finish(session.export(image, to: "D:\\x.wim", appends: true, name: "", description: ""), session)
        #expect(!onServer.hasFile && onServer.result(as: ExportResult.self)?.path == "D:\\x.wim")
        let job = try await finish(session.export(image, to: nil, appends: true, name: "", description: ""), session)
        #expect(job.hasFile)
        let target = server.folder.appending(path: "out.wim")
        try Data("old".utf8).write(to: target)
        try await session.downloadFile(of: job, to: target) { _ in }
        #expect(try Data(contentsOf: target).starts(with: Data("MSWIM".utf8)))
        // One that fails leaves the old file alone.
        var gone = job
        gone.id = ItemID("none")
        try Data("old".utf8).write(to: target)
        server.pause()
        #expect(await problem { try await session.downloadFile(of: gone, to: target) { _ in } }?.kind == .connection)
        #expect(try Data(contentsOf: target) == Data("old".utf8))
    }

    @Test func deletesImages() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        let image = try #require(try await session.allImages().first)
        try await session.delete(image)
        #expect(await problem { try await session.delete(image) }?.kind == .status(404))
    }

    @Test func computers() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        var fields = Session.ComputerFields()
        fields.name = "NEW-PC"
        #expect(await problem { try await session.check(fields) } != nil) // no address
        fields.smbiosGuid = "00000000-0000-0000-0000-000000000000"
        #expect(await problem { try await session.check(fields) } != nil) // no real one
        fields.smbiosGuid = ""
        let other = try #require(try await session.computers().first)
        fields.macAddress = try #require(other.macAddress).lowercased().replacing("-", with: ":")
        #expect(await problem { try await session.check(fields) }?.message.contains(other.name ?? "?") == true)
        fields.macAddress = "02:00:00:00:00:99"
        try await session.check(fields)
        (fields.unattend, fields.installImage, fields.domain, fields.joinsDomain) = ("<unattend/>", try await session.allImages().first?.id, "x", false)
        let computer = try await session.add(fields)
        #expect(computer.hasClientUnattend == true && computer.domain == nil && computer.installImageId == fields.installImage)
        #expect(server.log.contains("\"installImageId\":1"), "a number stays a number")
        #expect(try await session.unattend(of: computer) == "<unattend/>")
        fields = .init(computer)
        fields.description = "Edited"
        try await session.save(fields, of: computer)
        #expect(try await session.computers().last?.description == "Edited")
        #expect(try await session.unattend(of: other) == nil)
        try await session.synchronize(computer)
        try await session.delete(computer, fromDirectory: true)
        #expect(server.log.contains("deleteFromDirectory=true"))
        #expect(try await session.computers().count == 40)
    }

    @Test func pendingDevices() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        let open = try await session.pendingDevices(status: "Pending")
        var approval = Session.Approval()
        approval.joinsDomain = false
        try await session.approve(open[0], approval)
        #expect(server.log.contains("\"joinDomain\":false"))
        #expect(await problem { try await session.reject(open[0], message: "") }?.kind == .status(409))
        let left = try await session.pendingDevices(status: "Pending")
        if let next = left.first {
            try await session.reject(next, message: "No")
            #expect(try await session.pendingDevices(status: "Rejected").contains { $0.id == next.id && $0.message == "No" })
        }
        #expect(try await session.approveAll(.init()) == max(left.count - 1, 0))
        try await session.delete(open[0])
        let count = try await session.pendingDevices().count
        #expect(try await session.deleteDeviceRecords(status: "") == count)
    }

    @Test func multicast() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        let image = try #require(try await session.allImages().first)
        try await session.createTransmission(name: " ", image: image.id, isScheduled: true, clients: 3, start: Date(timeIntervalSince1970: 0))
        #expect(server.log.contains("1970-01-01T00:00:00Z"))
        try await session.createTransmission(name: "Auto", image: image.id, isScheduled: false, clients: 3, start: .now)
        var one = try #require(try await session.transmissions().last)
        #expect(one.name == "Auto" && one.startClientThreshold == nil && one.startTimeUtc == nil)
        try await session.start(one)
        one = try await session.transmission(one.id)
        #expect(one.state == "Active")
        try await session.stop(one)
        try await session.delete(one)
        if let busy = try await session.transmissions().first(where: { $0.clients?.isEmpty == false }), let member = busy.clients?.first {
            try await session.disconnect(member, from: busy)
            #expect(try await session.transmission(busy.id).clients?.contains { $0.id == member.id } == false)
        } else { Issue.record("the stand-in server has no client") }
    }

    @Test func settings() async throws {
        let server = try await MockServer(), session = try await signIn(server)
        let before = try await session.settings()
        try await session.saveSettings(["pendingMessage": .string("Wait"), "clientLogRetentionDays": .int(9)])
        let after = try await session.settings()
        #expect(after.text("pendingMessage") == "Wait" && after.text("clientLogRetentionDays") == "9")
        #expect(before.values.keys.allSatisfy { after.values[$0] != nil })
        try await session.setClientUnattend("<unattend/>", for: "x86")
        #expect(try await session.hasClientUnattend("x86"))
        try await session.setClientUnattend(nil, for: "x86")
        try await session.setClientUnattend(nil, for: "x86")
        #expect(try await session.hasClientUnattend("x86") == false)
        let report = try await session.reconcile()
        #expect(report.contains("Images imported: 1\n    Windows 11\\install.wim"))
    }

    @Test func readersChangeNothing() async throws {
        let server = try await MockServer(), session = try await signIn(server, "reader")
        #expect(await problem { try await session.createImageGroup("X", description: "") }?.kind == .status(403))
    }
}
