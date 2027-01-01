// SPDX-License-Identifier: GPL-3.0-or-later
// Driver packs and catalogs. The packs are made here; they follow the tests of the Qt client.
import Foundation
import Testing
@testable import SDSCore

/// A folder for one test.
struct Place {
    let folder = try! TemporaryFolder()
    var path: String { folder.path }

    func write(_ name: String, _ text: String) throws {
        let file = URL(filePath: path + "/" + name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + name) }

    @discardableResult func run(_ program: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "\(program) \(arguments)")
        return String(decoding: data, as: UTF8.self)
    }

    /// Adds a file without data that says it is deflated, as the old Driver Pack Creator wrote them.
    func addBrokenEmptyFile(_ zip: String, _ name: String) throws {
        try run("/usr/bin/python3", ["-I", "-c", """
        import struct, sys
        path, name = sys.argv[1], sys.argv[2].encode()
        data = open(path, "rb").read()
        end = data.rindex(b"PK\\5\\6")
        count, size, start = struct.unpack_from("<HII", data, end + 10)
        local = struct.pack("<4sHHHHHIIIHH", b"PK\\3\\4", 20, 0x800, 8, 0, 33, 0, 0, 0, len(name), 0) + name
        central = struct.pack("<4sHHHHHHIIIHHHHHII", b"PK\\1\\2", 20, 20, 0x800, 8, 0, 33, 0, 0, 0, len(name), 0, 0, 0, 0, 0, start) + name
        directory = data[start:start + size] + central
        open(path, "wb").write(data[:start] + local + directory + struct.pack("<4sHHHHIIH", b"PK\\5\\6", 0, 0, count + 1, count + 1, len(directory), start + len(local), 0))
        """, path + "/" + zip, name])
    }

    /// A pack with drivers for a Dell and an HP computer, and one that is for neither.
    func makePack() throws {
        try write("source/PAKDAT", "Driver Pack File")
        try write("source/DRV_METADATA.XML", """
        <?xml version="1.0"?><pack><name>Office</name><drivers>
        <driver ID="DRV_1"><mainFile>net.inf</mainFile></driver><driver ID="2"><mainFile>SUB\\audio.inf</mainFile></driver><driver ID="3"><mainFile>x.inf</mainFile></driver></drivers>
        <computers><computer><compinfo><manufacturer>Dell Inc.</manufacturer><model>OptiPlex 7020 Micro</model></compinfo><drivers><driver>DRV_1</driver><driver>2</driver></drivers></computer>
        <computer><compinfo><manufacturer>HP</manufacturer><model>EliteBook 840</model></compinfo><drivers><driver>DRV_1</driver></drivers></computer></computers></pack>
        """)
        try write("source/DRIVERS/DRV_0000000001/Net.INF", "[Version]")
        try write("source/DRIVERS/DRV_0000000001/net.sys", "x")
        try write("source/DRIVERS/DRV_0000000002/sub/audio.inf", "[Version]")
        try write("source/DRIVERS/DRV_0000000003/x.inf", "[Version]")
        try run(try Tool.sevenZip(), ["a", "-tzip", "-bso0", "-bsp0", path + "/office.dtdrvpak", path + "/source/*"])
        try addBrokenEmptyFile("office.dtdrvpak", "DRIVERS/DRV_0000000001/empty ü.txt")
    }
}

let hasSevenZip = Tool.find("7zz", "7z", "7za") != nil

@Suite struct DriverPackTests {
    init() { _ = english }

    @Test func targets() {
        let dell = DriverTarget(manufacturer: "Dell Inc.", model: "OptiPlex 7020 Micro-X")
        #expect(dell.groupName == "Dell OptiPlex 7020 Micro-X" && dell.manufacturers == ["Dell Inc."])
        #expect(dell.models == ["OptiPlex 7020 Micro-X", "OptiPlex 7020 Micro X", "OptiPlex Micro-X 7020"])
        #expect(DriverTarget(manufacturer: "Hewlett-Packard", model: "HP  EliteBook 840").models == ["HP EliteBook 840", "EliteBook 840"])
        #expect(DriverTarget(manufacturer: "HP", model: "ProBook 4").models == ["ProBook 4", "HP ProBook 4"])
        #expect(DriverTarget(manufacturer: "LENOVO", model: "20ud").models == ["20ud"] && DriverTarget(manufacturer: "LENOVO", model: "ThinkPad T14").models.isEmpty)
        #expect(DriverTarget(manufacturer: "LENOVO", model: "ThinkPad T14").groupName == "Lenovo ThinkPad T14")
        #expect(DriverTarget(manufacturer: "Acme", model: String(repeating: "x", count: 300)).groupName.count == 128)
        #expect(dell.group(description: "d").filters == [Filter(type: "Manufacturer", policy: "Include", values: dell.manufacturers), Filter(type: "Model", policy: "Include", values: dell.models)])
    }

    @Test(.enabled(if: hasSevenZip)) func unpacksReadsAndPacks() async throws {
        let place = Place(), path = place.path
        try place.makePack()
        // A link that leads out of the folder, with a file behind it.
        try place.write("links/DRIVERS/a.txt", "a")
        try FileManager.default.createDirectory(atPath: path + "/outside", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: path + "/links/DRIVERS/link", withDestinationPath: "a.txt")
        try FileManager.default.createSymbolicLink(atPath: path + "/links/DRIVERS/away", withDestinationPath: "../../outside")
        try place.run("/bin/sh", ["-c", "cd \"$1/links\" && zip -qry ../office.zip DRIVERS && mv ../office.zip ../links.zip", "sh", path])
        try place.addBrokenEmptyFile("links.zip", "DRIVERS/away/escaped.txt")
        do { // 7-Zip may refuse the link itself; what matters is that nothing gets out
            try await Work.run { try DriverPacks.unpack(path + "/links.zip", to: path + "/from-links", $0) }
            #expect(place.has("from-links/DRIVERS/away/escaped.txt"))
        } catch { #expect(error is SDSError) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: path + "/outside").isEmpty)

        #expect(DriverPacks.emptyFiles(in: path + "/office.dtdrvpak") == ["DRIVERS/DRV_0000000001/empty ü.txt"])
        #expect(DriverPacks.emptyFiles(in: path + "/source/PAKDAT").isEmpty)
        try await Work.run { try DriverPacks.unpack(path + "/office.dtdrvpak", to: path + "/unpacked", $0) }
        #expect(place.has("unpacked/DRIVERS/DRV_0000000001/empty ü.txt"))

        let content = try DriverPacks.readPack(path + "/unpacked", fileName: "office.dtdrvpak")
        #expect(content.name == "Office" && content.items.map(\.name) == ["Dell OptiPlex 7020 Micro", "HP EliteBook 840", "Drivers that are not for a computer of the pack"])
        #expect(content.items.map(\.infFiles.count) == [2, 1, 1] && content.items[2].target == nil)
        let batches = DriverPacks.batches(content.items)
        #expect(batches.map(\.targets.count) == [2, 1, 0]) // for both computers, for Dell, and for nobody

        try await Work.run { try DriverPacks.pack(batches[0].infFiles, of: path + "/unpacked", to: path + "/part.zip", $0) }
        let names = try place.run(try Tool.sevenZip(), ["l", "-ba", path + "/part.zip"])
        #expect(names.contains("Net.INF") && names.contains("net.sys") && names.contains("empty") && !names.contains("audio.inf"))
        #expect(!place.has("part.zip.files"))
    }

    @Test(.enabled(if: hasSevenZip)) func refusesOtherFiles() async throws {
        let place = Place(), path = place.path
        try place.write("a/DRIVERS/x.inf", "x")
        #expect(throws: SDSError.self) { try DriverPacks.readPack(path + "/a", fileName: "a.zip") }
        try place.write("b/PAKDAT", "Driver Pack File")
        try place.write("b/DRV_METADATA.XML", "<!DOCTYPE p [<!ENTITY a SYSTEM \"file:///etc/passwd\">]><pack><name>&a;</name></pack>")
        #expect(throws: (any Error).self) { try DriverPacks.readPack(path + "/b", fileName: "b") }
        try place.write("b/DRV_METADATA.XML", "<pack/>")
        #expect(throws: SDSError.self) { try DriverPacks.readPack(path + "/b", fileName: "b") }
        try place.write("c.zip", "this is no archive")
        await #expect(throws: SDSError.self) { try await Work.run { try DriverPacks.unpack(path + "/c.zip", to: path + "/c", $0) } }
        #expect(DriverPacks.find("../b/PAKDAT", in: path + "/a") == nil && DriverPacks.find("drivers\\X.INF", in: path + "/a") != nil)
    }

    @Test func foldersOfManufacturers() throws {
        let place = Place(), pack = CatalogPack(maker: "Dell", model: "Latitude 7440")
        for file in ["win11/x64/network/a/n.inf", "win11/x64/video/v.inf", "win11/x64/autorun.inf", "win11/x86/network/o.inf"] { try place.write("d/" + file, "x") }
        let content = try DriverPacks.readFolder(place.path + "/d", of: pack)
        #expect(content.items.map(\.name) == ["network", "video"] && content.items.allSatisfy { $0.target?.groupName == "Dell Latitude 7440" })
        try place.write("e/one.inf", "x")
        try place.write("e/audio/two.inf", "x")
        #expect(try DriverPacks.readFolder(place.path + "/e", of: pack).items.map(\.name) == ["Latitude 7440", "audio"])
    }

    @Test func stopsPrograms() async throws {
        let start = ContinuousClock.now
        let task = Task { try await Work.run { _ = try $0.run("/bin/sleep", ["30"]) } }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func catalogs() async throws {
        let place = Place(), path = place.path
        func read(_ maker: String, _ text: String) async throws -> [CatalogPack] {
            try place.write(maker + ".xml", text)
            return try await Work.run { try DriverCatalog.read(maker, path + "/\(maker).xml", $0) }
        }
        let dell = try await read("Dell", """
        <DriverPackManifest xmlns="openmanifest" baseLocation="downloads.dell.com"><DriverPackage type="win" path="/F1/pack.exe" size="1000" hashMD5="abc">
        <Cryptography><Hash algorithm="SHA256">def</Hash></Cryptography><SupportedSystems><Brand><Model name="Latitude 7440" systemID="0C0F"/></Brand></SupportedSystems>
        <SupportedOperatingSystems><OperatingSystem osArch="x64"><Display lang="en"><![CDATA[Windows 11 x64]]></Display></OperatingSystem></SupportedOperatingSystems></DriverPackage></DriverPackManifest>
        """)
        #expect(dell.count == 1 && dell[0].url == "https://downloads.dell.com/F1/pack.exe" && dell[0].sha256 == "def" && dell[0].system == "Windows 11 x64" && !dell[0].only32Bit)
        #expect(dell[0].matches(["latitude", "0c0f", "11"]) && !dell[0].matches(["latitude", "10"]))
        let hp = try await read("HP", """
        <NewDataSet><HPClientDriverPackCatalog><SoftPaqList><SoftPaq><Id>sp1</Id><Url>http://ftp.hp.com/sp1.exe</Url><Size>5</Size></SoftPaq></SoftPaqList>
        <ProductOSDriverPackList><ProductOSDriverPack><Architecture>64-bit</Architecture><SystemId>8AB1,8AB2</SystemId><SystemName>HP EliteBook 840</SystemName><OSName>Windows 11</OSName><SoftPaqId>SP1</SoftPaqId></ProductOSDriverPack></ProductOSDriverPackList></HPClientDriverPackCatalog></NewDataSet>
        """)
        #expect(hp.count == 1 && hp[0].url == "https://ftp.hp.com/sp1.exe" && hp[0].ids == "8AB1, 8AB2")
        let lenovo = try await read("Lenovo", """
        <ModelList><Model name="ThinkPad T14"><Types><Type>20UD</Type><Type>20UE</Type></Types><SCCM os="win11" version="23H2" crc="aa">https://download.lenovo.com/a.exe</SCCM></Model></ModelList>
        """)
        #expect(lenovo.count == 1 && lenovo[0].system == "Windows 11 23H2" && lenovo[0].ids == "20UD, 20UE")
        await #expect(throws: SDSError.self) { _ = try await read("Lenovo", "<ModelList/>") }
    }

    /// The real ones, when a folder has them: SDSMAN_CATALOGS.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SDSMAN_CATALOGS"] != nil), arguments: DriverCatalog.makers) func realCatalogs(maker: String) async throws {
        let place = Place(), file = place.path + "/" + (DriverCatalog.address(maker) as NSString).lastPathComponent
        try FileManager.default.copyItem(atPath: ProcessInfo.processInfo.environment["SDSMAN_CATALOGS"]! + "/" + (file as NSString).lastPathComponent, toPath: file)
        let packs = try await Work.run { try DriverCatalog.read(maker, file, $0) }
        print("CATALOG", maker, packs.count, packs.count { !$0.sha256.isEmpty }, packs.count { !$0.md5.isEmpty }, packs.count { $0.size > 0 }, packs.count { $0.only32Bit }, packs.last!)
        #expect(packs.count > 200 && packs.allSatisfy { $0.url.hasPrefix("https://") && !$0.system.isEmpty && $0.sha256.count + $0.md5.count >= 32 })
        #expect(Set(packs).count == packs.count, "each is there once, as the table needs it")
    }

    /// Downloads the catalogs from the manufacturers: SDSMAN_ONLINE=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SDSMAN_ONLINE"] != nil), arguments: DriverCatalog.makers) func onlineCatalogs(maker: String) async throws {
        #expect(try await DriverCatalog.load(maker) { _ in }.count > 200)
        await #expect(throws: SDSError.self) { try await PublicDownload.run(DriverCatalog.address(maker), to: Place().path + "/x", sha256: "00") { _ in } }
    }

    @Test func digests() async throws {
        let place = Place()
        try place.write("abc", "abc")
        let path = place.path
        let digests = try await Work.run { try PublicDownload.digests(of: URL(filePath: path + "/abc"), $0) }
        #expect(digests.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" && digests.md5 == "900150983cd24fb0d6963f7d28e17f72")
        await #expect(throws: SDSError.self) { try await PublicDownload.run("http://127.0.0.1/a", to: path + "/x") { _ in } } // only HTTPS
    }
}

@Suite struct DriverActionTests {
    @Test func packagesAndGroups() async throws {
        _ = english
        let server = try await MockServer()
        let session = try await Session.signIn(to: Endpoint("127.0.0.1:\(server.port)", https: false), userName: "admin", password: "admin")
        let package = try #require(try await session.drivers().first)
        #expect(try await session.details(of: package).id == package.id)
        let before = server.log.count
        try await session.edit(package)
        #expect(!server.log.dropFirst(before).contains("PATCH"), "nothing changed")
        try await session.edit(package, name: "Renamed", enabled: false)
        let edited = try await session.details(of: package)
        #expect(edited.title == "Renamed" && edited.enabled == false)

        var fields = Session.DriverGroupFields()
        fields.name = " Lab/1 & 2 "
        fields.filters = [Filter(type: "Model", policy: "Exclude", values: ["A", "B"])]
        let group = try await session.createDriverGroup(fields)
        #expect(group.name == "Lab/1 & 2" && group.filters == fields.filters)
        try await session.add([package], to: group.name)
        #expect(try await session.packages(in: group.name).map(\.id) == [package.id])
        fields.name = "Lab"
        fields.applicability = "All"
        try await session.save(fields, of: group)
        #expect(try await session.driverGroups().first { $0.id == group.id }?.applicability == "All")
        try await session.remove([package], from: "Lab")
        #expect(try await session.packages(in: "Lab").isEmpty)
        let saved = try #require(try await session.driverGroups().first { $0.name == "Lab" })
        try await session.delete(saved)
        try await session.delete(package)
        await #expect(throws: SDSError.self) { _ = try await session.details(of: package) }
        await session.signOut()
    }

    @Test(.enabled(if: hasSevenZip)) func sendsPacks() async throws {
        _ = english
        let server = try await MockServer(), place = Place(), path = place.path
        let session = try await Session.signIn(to: Endpoint("127.0.0.1:\(server.port)", https: false), userName: "admin", password: "admin")
        try place.makePack()
        try await Work.run { try DriverPacks.unpack(path + "/office.dtdrvpak", to: path + "/unpacked", $0) }
        let content = try DriverPacks.readPack(path + "/unpacked", fileName: "office.dtdrvpak")
        var jobs: [Job] = []
        for batch in DriverPacks.batches(content.items) {
            jobs.append(try await session.send(batch, of: content.root, description: "From Office", architectures: ["amd64", "arm64"], isEnabled: false) { _ in })
        }
        let groups = try await session.driverGroups()
        #expect(groups.count { $0.name == "Dell OptiPlex 7020 Micro" } == 1 && groups.count { $0.name == "HP EliteBook 840" } == 1)
        #expect(groups.first { $0.name == "HP EliteBook 840" }?.filters?.map(\.type) == ["Manufacturer", "Model"])
        #expect(server.log.contains("\"architectures\":[\"amd64\",\"arm64\"]") && server.log.contains("\"enabled\":false"))
        #expect(server.log.split(separator: "\n").count { $0.hasPrefix("POST /api/uploads") } == 3)
        for index in jobs.indices { while !jobs[index].isFinished { try await Task.sleep(for: .milliseconds(100)); jobs[index] = try await session.job(jobs[index].id) } }
        let result = ImportResult(jobs)
        #expect(result.added == 3 && result.known == 0 && !result.isEmpty)
        #expect(result.details(onlyFileNames: true).contains("    old.inf: No supported architecture") && result.details(onlyFileNames: false).contains("C:\\x\\old.inf"))
        await session.signOut()
    }

    @Test func rawItems() throws {
        let item = RawItem(Filter(type: "Model", policy: nil, values: ["A", "B"]))
        #expect(item.values.map(\.name) == ["type", "values"] && item.values[1].text == "A\nB" && item.json.contains("\"type\" : \"Model\""))
    }
}
