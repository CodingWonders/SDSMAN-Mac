// SPDX-License-Identifier: GPL-3.0-or-later
// Bringing a WDS server over, against the stand-in, and the picture of an account.
import AppKit
import Foundation
import Testing
@testable import SDSCore
@testable import SDSMAN

@MainActor @Suite struct MigrationTests {
    private func signIn(_ server: MockServer, _ user: String = "admin") async throws -> Session {
        try await Session.signIn(to: Endpoint("127.0.0.1:\(server.port)", https: false), userName: user, password: user)
    }
    private final class Log { var lines: [(level: WdsMigrator.Level, text: String)] = []; var stages: [String] = []; var fractions: [Double] = [] }
    private func migrator(_ session: Session, _ inventory: WdsInventory, _ choices: WdsChoices, _ log: Log) -> WdsMigrator {
        let migrator = WdsMigrator(session, inventory, choices) { log.lines.append(($0, $1)) } progressed: {
            if let stage = $0 { log.stages.append(stage) }
            log.fractions.append($1)
        }
        migrator.pause = .milliseconds(20)
        return migrator
    }

    @Test func status() async throws {
        let plain = try await MockServer(), wds = try await MockServer(wds: true)
        #expect(try await signIn(plain).wdsStatus()?.running == false)
        #expect(try await signIn(wds).wdsStatus()?.running == true)
    }

    @Test func migratesEverythingOnce() async throws {
        let server = try await MockServer(wds: true), session = try await signIn(server)
        let inventory = try await session.wdsInventory()
        var selection = WdsSelection(inventory, existing: try await session.imageGroups().map(\.name))
        #expect(!selection.has(.imageGroup(1)) && !selection.has(.image(1, 0)), "a group that SDS has is not merged")
        #expect(selection.categories.allSatisfy { selection.hasAll(of: $0) })
        selection.set(.imageGroup(0), false)
        #expect(!selection.has(.image(0, 0)) && !selection.has(.image(0, 1)))
        selection.set(.image(0, 1), true)
        #expect(selection.has(.imageGroup(0)) && !selection.has(.image(0, 0)) && selection.choices.imageGroups[0].images.map(\.name) == ["Windows 10 N"])
        selection.set(selection.categories[1], true)
        var choices = selection.choices
        choices.bootImage = inventory.sortedBootImages.first
        choices.stopWds = true
        let text = choices.summary(of: inventory)
        #expect(text.split(separator: "\n").count == 10 && text.contains("Windows 10 (") && !text.contains("{"), "\(text)")

        let log = Log(), result = await migrator(session, inventory, choices, log).run()
        let lines = log.lines.map(\.text).joined(separator: "\n")
        #expect(result.failed == 0 && !result.wasStopped, "\(lines)")
        #expect(log.stages.count == 10 && log.fractions == log.fractions.sorted() && log.fractions.last == 1, "\(log.fractions)")

        let settings = try await session.settings()
        #expect(settings.text("responsePolicy") == "KnownOnly" && settings.text("namingPolicy") == "WDS%#" && settings.text("clientLoggingLevel") == "Warnings" && settings.text("multicastAddressEnd") == "239.1.0.9")
        #expect(try await session.hasClientUnattend("amd64"))
        #expect(lines.contains("SDS has no ia64 clients") && lines.contains("already gets the x64 file"))
        let images = try await session.images(in: "Legacy")
        #expect(images.map(\.name).sorted() == ["Windows 10", "Windows 10 N"] && images.first { $0.name == "Windows 10 N" }?.enabled == false)
        let first = try #require(images.first { $0.name == "Windows 10" })
        #expect(try await session.filters(of: first).map(\.type) == ["Uuid"])
        #expect(lines.contains("A warning of the copy."))
        let group = try #require(try await session.driverGroups().first { $0.name == "WDS group" })
        #expect(group.filters == [Filter(type: "InstallImage", policy: "Include", values: ["Windows 10"])] && group.applicability == "Matching", "images by name, and without the unknown filter")
        #expect(try await session.packages(in: "WDS group").count == 1)
        #expect(try await session.computers().contains { $0.name == "OLD-1" && $0.macAddress == "00-15-5D-0A-0B-0C" })
        #expect(lines.contains("OLD-2") && lines.contains("no name or no MAC address"))
        #expect(try await session.transmissions().contains { $0.name == "Cast" })
        #expect(server.log.contains("POST /api/server/wds/boot-image") && server.log.contains("POST /api/server/wds/stop"))

        // Again: what is there is left alone.
        let second = Log(), again = await migrator(session, inventory, choices, second).run()
        #expect(again.failed == 0 && again.skipped > result.skipped, "\(second.lines)")
        #expect(try await session.imageGroups().count { $0.name == "Legacy" } == 1)
        #expect(try await session.computers().count { $0.name == "OLD-1" } == 1)
    }

    @Test func stops() async throws {
        let server = try await MockServer(wds: true), session = try await signIn(server)
        let inventory = try await session.wdsInventory(), choices = WdsSelection(inventory, existing: []).choices
        let log = Log()
        var running: WdsMigrator?
        running = WdsMigrator(session, inventory, choices) { log.lines.append(($0, $1)) } progressed: { stage, _ in if stage == "Client unattend files" { running?.stop() } }
        let result = await running!.run()
        #expect(result.wasStopped && result.migrated == 1 && result.failed == 0, "\(result) \(log.lines)")
        #expect(!server.log.contains("PUT /api/server/client-unattend") && !server.log.contains("/copy"))
        #expect(log.lines.last?.text.contains("stays in SDS") == true)
    }

    /// One item that fails does not end the rest.
    @Test func failuresAreCounted() async throws {
        let server = try await MockServer(wds: true), reader = try await signIn(server, "reader")
        let inventory = try await signIn(server).wdsInventory()
        var choices = WdsChoices()
        (choices.settings, choices.clients, choices.driverGroups) = (true, inventory.clients ?? [], inventory.driverGroups ?? [])
        let log = Log(), result = await migrator(reader, inventory, choices, log).run()
        #expect(result == .init(migrated: 0, skipped: 1, failed: 3, wasStopped: false), "\(log.lines)")
        #expect(log.lines.count { $0.level == .error } == 3)
    }

    @Test func settingsOfWds() {
        func map(_ wds: [String: JSONValue]) -> [String: JSONValue] { WdsMigrator.sdsSettings(wds).changes }
        let empty = map([:])
        #expect(empty["responsePolicy"] == "All" && empty["joinDomain"] == true && empty["pendingMaxRetries"] == .int(2160) && empty["clientLoggingLevel"] == "Info" && empty["multicastFallbackToUnicast"] == true)
        #expect(empty["namingPolicy"] == nil && empty["multicastPortStart"] == nil && empty["accountLocation"] == "ServerDomain")
        #expect(map(["answerClients": false, "answerOnlyKnownClients": true])["responsePolicy"] == "RespondToNone")
        #expect(map(["ouType": "Custom", "newMachineOU": "OU=A"])["organizationalUnit"] == "OU=A" && map(["ouType": "Custom", "newMachineOU": "OU=A"])["accountLocation"] == "Specific")
        #expect(WdsMigrator.sdsSettings(["ouType": "Custom"]).hasUnknownUnit && !WdsMigrator.sdsSettings([:]).hasUnknownUnit)
        #expect(map(["slowClientPolicy": "MultistreamAutoDisconnect", "multistreamCount": .int(3), "autoDisconnectKbps": .int(50)])["multicastTransferMode"] == "ThreeStreams")
        #expect(map(["slowClientPolicy": "None", "autoDisconnectKbps": .int(50)])["multicastSlowClientThresholdKbps"] == .int(0))
        #expect(map(["udpStartPort": .int(10), "udpEndPort": .int(5)])["multicastPortStart"] == nil && map(["multicastTtl": .int(999), "clientLogLevel": .int(9)])["multicastTimeToLive"] == .int(255))
    }

    /// Every text that is used through a short name.
    @Test func hasTexts() throws {
        for (file, section) in [("WDS/Migrator", "WdsMigrator"), ("WDS/Inventory", "WdsMigrationWizard")] {
            let source = try String(contentsOf: project.appending(path: "Sources/SDSCore/\(file).swift"), encoding: .utf8)
            let keys = source.matches(of: /text\("([^"]+\.[^"]+)"/).map { String($0.1) }
            #expect(keys.count > 10)
            for code in Localizer.codes {
                let texts = Localizer(directory: languages, code: code)
                for key in keys { #expect(texts.contains(section, key), "[\(section)] \(key) \(code)") }
            }
        }
    }

    // MARK: The picture

    private func makePhoto(_ file: URL, orientation: Int) throws {
        let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 200, y: 0, width: 200, height: 200))
        let target = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(target, try #require(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
    }

    @Test func pictures() throws {
        _ = english
        let place = Place(), file = URL(filePath: place.path + "/photo.jpg"), store = AccountPictures(folder: URL(filePath: place.path + "/pictures"))
        try makePhoto(file, orientation: 6)
        let upright = try AccountPictures.read(file), lying = try AccountPictures.read(file, isUpright: false)
        #expect(upright.canTurn && upright.image.width == 200 && upright.image.height == 400 && lying.image.width == 400)

        var crop = PictureCrop(size: CGSize(width: 400, height: 200))
        #expect(crop.part == CGRect(x: 100, y: 0, width: 200, height: 200))
        crop.move(x: 9, y: 9)
        #expect(crop.part == CGRect(x: 200, y: 0, width: 200, height: 200), "it stays inside")
        try store.save(lying.image, crop, for: "SDS\\Admin")
        let saved = try #require(store.picture(of: "sds\\admin"))
        #expect(saved.width == 256 && saved.height == 256 && store.picture(of: "other") == nil)
        let color = try #require(NSBitmapImageRep(cgImage: saved).colorAt(x: 128, y: 128))
        #expect(color.blueComponent > 0.9 && color.redComponent < 0.2, "the right half is blue")
        crop.set(zoom: 99)
        #expect(crop.zoom == 5 && crop.part.width == 40)
        try store.remove("sds\\admin")
        try store.remove("sds\\admin") // there is none any more
        #expect(store.picture(of: "sds\\admin") == nil)
        try place.write("no.png", "not a picture")
        #expect(throws: SDSError.self) { try AccountPictures.read(URL(filePath: place.path + "/no.png")) }
        #expect(["SDS\\jane.doe@x.org", "admin", "a b c", "x\\", ""].map(AccountPictures.initials) == ["JD", "A", "AC", "X", ""])
    }
}
