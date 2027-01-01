// SPDX-License-Identifier: GPL-3.0-or-later
// Driver packs: files of the Driver Pack Creator of DISMTools, and the unpacked ones of manufacturers. Ported from the Qt client.
import Foundation

/// A computer model, and the driver group for it.
public struct DriverTarget: Hashable, Sendable {
    public private(set) var groupName = "", manufacturers: [String] = [], models: [String] = []

    public init(manufacturer: String, model: String) {
        let maker = manufacturer.trimmingCharacters(in: .whitespacesAndNewlines), lower = maker.lowercased()
        var short = maker, name = model.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if lower.hasPrefix("dell") {
            short = "Dell"
            manufacturers = ["Dell Inc."]
            if !name.isEmpty {
                models = [name]
                models.addOnce(name.replacing("-", with: " "))
                // Newer models name themselves the other way round.
                if let match = name.wholeMatch(of: /(OptiPlex) (\d{4}) (.+)/.ignoresCase()) { models.addOnce("\(match.1) \(match.3) \(match.2)") }
            }
        } else if lower == "hp" || lower.hasPrefix("hp ") || lower.hasPrefix("hewlett") {
            short = "HP"
            manufacturers = ["HP", "Hewlett-Packard"]
            if !name.isEmpty { models = [name, name.lowercased().hasPrefix("hp ") ? String(name.dropFirst(3)) : "HP " + name] }
        } else if lower.hasPrefix("lenovo") {
            // Lenovo computers report a machine type instead of the name of the model.
            short = "Lenovo"
            manufacturers = ["LENOVO"]
            if name.wholeMatch(of: /\d[0-9A-Z]{3}([0-9A-Z]{6})?/.ignoresCase()) != nil { models = [name] }
        } else {
            manufacturers.addOnce(maker)
            models.addOnce(name)
        }
        if !short.isEmpty, !name.lowercased().hasPrefix(short.lowercased()) { name = (short + " " + name).trimmingCharacters(in: .whitespaces) }
        groupName = String(name.prefix(128)).trimmingCharacters(in: .whitespaces)
    }

    public func group(description: String) -> Session.DriverGroupFields {
        var fields = Session.DriverGroupFields()
        fields.name = groupName
        fields.description = description
        fields.filters = [("Manufacturer", manufacturers), ("Model", models)].filter { !$0.1.isEmpty }.map { Filter(type: $0.0, policy: "Include", values: $0.1) }
        return fields
    }
}

public struct DriverPackItem: Hashable, Sendable {
    public var name: String
    /// Nil: the drivers get no group.
    public var target: DriverTarget?
    public var infFiles: [String]
}

public struct DriverPackContent: Sendable {
    public var root: String, name: String, items: [DriverPackItem] = []

    fileprivate func checked() throws -> Self {
        if items.allSatisfy(\.infFiles.isEmpty) { throw SDSError(tr("DriverPackFiles", "NoDrivers.Message")) }
        return self
    }
}

/// Drivers that go to the same groups.
public struct DriverBatch: Hashable, Sendable { public var targets: [DriverTarget], infFiles: [String] }

extension [String] {
    mutating func addOnce(_ value: String) { if !value.isEmpty, !contains(value) { append(value) } }
}

/// These block, so they belong into `Work.run`.
public enum DriverPacks {
    // MARK: Unpacking

    public static func unpack(_ file: String, to folder: String, maker: String = "", _ work: Work) throws {
        let files = FileManager.default, name = (file as NSString).lastPathComponent
        func failed(_ reason: String) -> SDSError { SDSError(tr("DriverPackFiles", "UnpackFailed.Message", name, reason)) }
        func check(_ result: (status: Int32, errors: String), good: Int32) throws {
            if result.status < 0 || result.status > good { throw failed(result.errors.isEmpty ? String(result.status) : result.errors) }
        }
        try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var empty: [String] = []
        if maker == "Lenovo" { // an Inno Setup program
            guard let program = Tool.find("innoextract") else { throw SDSError(tr("LinuxDrivers", "NoInnoextract.Message")) }
            try check(work.run(program, ["--silent", "--output-dir", folder, file]), good: 0)
        } else {
            var arguments = ["x", file, "-o" + folder, "-y", "-bso0", "-bsp1"]
            let lists = try TemporaryFolder()
            empty = emptyFiles(in: file)
            if !empty.isEmpty {
                let list = lists.path + "/empty.txt"
                try Data(empty.joined(separator: "\n").utf8).write(to: URL(filePath: list))
                arguments += ["-spd", "-scsUTF-8", "-x@" + list] // -spd: the names are not patterns
            }
            try check(withExtendedLifetime(lists) { try work.run(Tool.sevenZip(), arguments) }, good: 1)
        }
        // Links in an archive could lead out of the folder.
        for inner in below(folder) where (try? files.destinationOfSymbolicLink(atPath: folder + "/" + inner)) != nil {
            do { try files.removeItem(atPath: folder + "/" + inner) } catch { throw failed(inner) }
        }
        // So these are created now that the links are gone.
        for inner in empty {
            let path = folder + "/" + inner
            try files.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if !files.fileExists(atPath: path), !files.createFile(atPath: path, contents: nil) { throw failed(inner) }
        }
    }

    /// The files without data in a ZIP archive; none for other formats, and for a damaged archive.
    /// The Driver Pack Creator used to write them as compressed files, and 7-Zip fails with a data error on those.
    static func emptyFiles(in archive: String) -> [String] {
        guard let file = FileHandle(forReadingAtPath: archive), let length = try? file.seekToEnd(), length >= 22 else { return [] }
        defer { try? file.close() }
        func read(_ from: UInt64, _ size: UInt64) -> [UInt8] {
            guard (try? file.seek(toOffset: from)) != nil, let data = try? file.read(upToCount: Int(size)) else { return [] }
            return [UInt8](data)
        }
        func number(_ bytes: [UInt8], _ at: Int, _ size: Int) -> UInt64 {
            guard at >= 0, at + size <= bytes.count else { return 0 }
            return (0..<size).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
        }
        func has(_ bytes: [UInt8], _ mark: [UInt8], _ at: Int) -> Bool { at >= 0 && at + 4 <= bytes.count && Array(bytes[at..<at + 4]) == [0x50, 0x4B] + mark }
        // The archive ends with a record of 22 bytes and a comment of up to 65535.
        let start = length > 22 + 65535 ? length - 22 - 65535 : 0, tail = read(start, length - start)
        guard tail.count >= 22, let at = (0...(tail.count - 22)).last(where: { has(tail, [5, 6], $0) }) else { return [] }
        var end = start + UInt64(at), size = number(tail, at + 12, 4)
        if has(tail, [6, 7], at - 20) { // ZIP64 has a longer record before it
            end = number(tail, at - 12, 8)
            guard end <= length else { return [] }
            let record = read(end, 56)
            guard record.count == 56, has(record, [6, 6], 0) else { return [] }
            size = number(record, 40, 8)
        }
        guard size <= end, size <= 256 << 20 else { return [] }
        let directory = read(end - size, size)
        var names: [String] = [], i = 0
        while i < directory.count {
            guard i + 46 <= directory.count, has(directory, [1, 2], i) else { return [] }
            let flags = number(directory, i + 8, 2), isEmpty = number(directory, i + 20, 4) == 0 && number(directory, i + 24, 4) == 0
            let from = i + 46, to = min(from + Int(number(directory, i + 28, 2)), directory.count), raw = directory[from..<to]
            i = to + Int(number(directory, i + 30, 2) + number(directory, i + 32, 2))
            guard isEmpty, let first = raw.first, let last = raw.last, last != 0x2F else { continue } // that is a folder
            // Left to 7-Zip: names that lead out of the folder, and ones that would not match in the list for it.
            guard flags & 1 == 0, first != 0x22, first != 0x20, last != 0x20, raw.allSatisfy({ $0 >= 32 && ($0 <= 126 || flags & 0x800 != 0) }),
                  let name = String(validating: raw, as: UTF8.self),
                  name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { continue }
            names.append(name)
        }
        return names
    }

    // MARK: Files

    /// Everything in a folder and the folders in it, relative to it.
    private static func below(_ folder: String) -> [String] { (FileManager.default.enumerator(atPath: folder)?.allObjects as? [String]) ?? [] }
    private static func entries(_ folder: String, folders: Bool) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { isFolder(folder + "/" + $0) == folders }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { folder + "/" + $0 }
    }
    private static func isFolder(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }
    private static func isInf(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name.hasSuffix(".inf") && name != "autorun.inf"
    }
    private static func infFiles(in folder: String) -> [String] { entries(folder, folders: false).filter(isInf) }
    private static func infFiles(below folder: String) -> [String] {
        below(folder).filter(isInf).map { folder + "/" + $0 }.filter { !isFolder($0) }.sorted()
    }

    /// Finds a file named by Windows: any case, either slash. Nothing outside the folder.
    static func find(_ name: String, in folder: String) -> String? {
        var folder = folder
        for part in name.split(whereSeparator: { $0 == "/" || $0 == "\\" }) where part != "." {
            guard part != "..", let entry = (try? FileManager.default.contentsOfDirectory(atPath: folder))?.first(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) else { return nil }
            folder += "/" + entry
        }
        return folder
    }

    // MARK: Reading

    /// A pack of DISMTools.
    public static func readPack(_ folder: String, fileName: String) throws -> DriverPackContent {
        guard let metadata = find("DRV_METADATA.XML", in: folder), let mark = find("PAKDAT", in: folder),
              let data = FileManager.default.contents(atPath: mark), data.range(of: Data("Driver Pack File".utf8)) != nil else {
            throw SDSError(tr("DriverPackFiles", "NotADriverPack.Message", fileName))
        }
        let root = try XMLNode.read(metadata)
        var content = DriverPackContent(root: folder, name: root.text(of: "name"))
        if content.name.isEmpty { content.name = fileName }

        var order: [String] = [], drivers: [String: [String]] = [:]
        for driver in root.all("drivers", "driver") {
            let id = driver.attribute("ID")
            if id.isEmpty || drivers[id] != nil { continue }
            let digits = id.filter { $0.isASCII && $0.isNumber }
            let home = find("DRIVERS/DRV_" + String(repeating: "0", count: max(0, 10 - digits.count)) + digits, in: folder)
            var files: [String] = []
            if let home {
                for name in [driver.text(of: "mainFile")] + driver.all("subDrivers", "subDriver").map(\.text) where !name.isEmpty {
                    if let file = find(name, in: home), !isFolder(file) { files.addOnce(file) }
                }
                if files.isEmpty { files = infFiles(below: home) }
            }
            drivers[id] = files
            order.append(id)
        }

        var used: Set<String> = []
        for computer in root.all("computers", "computer") {
            guard let info = computer.all("compinfo").first else { continue }
            let target = DriverTarget(manufacturer: info.text(of: "manufacturer"), model: info.text(of: "model"))
            let ids = computer.all("drivers", "driver").map(\.text).filter { drivers[$0] != nil }
            if target.groupName.isEmpty || ids.isEmpty { continue }
            used.formUnion(ids)
            let at = content.items.firstIndex { $0.name.caseInsensitiveCompare(target.groupName) == .orderedSame } ?? content.items.endIndex
            if at == content.items.endIndex { content.items.append(DriverPackItem(name: target.groupName, target: target, infFiles: [])) }
            for file in ids.flatMap({ drivers[$0] ?? [] }) { content.items[at].infFiles.addOnce(file) }
        }
        let others = order.filter { !used.contains($0) }.flatMap { drivers[$0] ?? [] }
        if !others.isEmpty { content.items.append(DriverPackItem(name: tr("DriverPackFiles", "NoComputer.Label"), infFiles: others)) }
        return try content.checked()
    }

    /// The unpacked drivers of a manufacturer.
    public static func readFolder(_ folder: String, of pack: CatalogPack) throws -> DriverPackContent {
        var content = DriverPackContent(root: folder, name: pack.model)
        let target = DriverTarget(manufacturer: pack.maker, model: pack.model)
        // Goes down to the folder that has one folder for each category.
        var top = folder
        while infFiles(in: top).isEmpty {
            let inner = entries(top, folders: true).filter { !infFiles(below: $0).isEmpty }
            let wide = inner.last { ["x64", "amd64"].contains(($0 as NSString).lastPathComponent.lowercased()) }
            guard let next = wide ?? (inner.count == 1 ? inner[0] : nil) else { break }
            if wide == nil, !infFiles(in: next).isEmpty { break }
            top = next
        }
        let loose = infFiles(in: top)
        if !loose.isEmpty { content.items.append(DriverPackItem(name: pack.model, target: target, infFiles: loose)) }
        for category in entries(top, folders: true) {
            let files = infFiles(below: category)
            if !files.isEmpty { content.items.append(DriverPackItem(name: (category as NSString).lastPathComponent, target: target, infFiles: files)) }
        }
        return try content.checked()
    }

    public static func batches(_ items: [DriverPackItem]) -> [DriverBatch] {
        var order: [String] = [], owners: [String: [DriverTarget]] = [:]
        for item in items {
            for file in item.infFiles {
                if owners[file] == nil {
                    order.append(file)
                    owners[file] = []
                }
                if let target = item.target, owners[file]?.contains(target) == false { owners[file]?.append(target) }
            }
        }
        var batches: [DriverBatch] = [], places: [[DriverTarget]: Int] = [:]
        for file in order {
            let targets = owners[file] ?? []
            if let at = places[targets] {
                batches[at].infFiles.append(file)
            } else {
                places[targets] = batches.count
                batches.append(DriverBatch(targets: targets, infFiles: [file]))
            }
        }
        return batches
    }

    /// Puts the chosen drivers into a ZIP file: everything that is with them, but no other INF files.
    public static func pack(_ infFiles: [String], of root: String, to zip: String, _ work: Work) throws {
        let files = FileManager.default, chosen = Set(infFiles), staging = zip + ".files"
        defer { try? files.removeItem(atPath: staging) }
        // 7-Zip gets a folder with links to the chosen files, so that the archive has nothing else.
        for folder in Set(infFiles.map { ($0 as NSString).deletingLastPathComponent }) {
            for inner in below(folder) {
                try work.check()
                let file = folder + "/" + inner
                if isFolder(file) || (file.lowercased().hasSuffix(".inf") && !chosen.contains(file)) { continue }
                let target = staging + file.dropFirst(root.count)
                if files.fileExists(atPath: target) { continue }
                try files.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                if (try? files.linkItem(atPath: file, toPath: target)) == nil { try files.copyItem(atPath: file, toPath: target) }
            }
        }
        let result = try work.run(Tool.sevenZip(), ["a", "-tzip", "-mx=1", "-bso0", "-bsp1", zip, staging + "/*"])
        if result.status != 0 { throw SDSError("7-Zip: " + (result.errors.isEmpty ? String(result.status) : result.errors)) }
    }
}

/// A small tree of an XML file.
final class XMLNode {
    let name: String
    private let attributes: [String: String]
    fileprivate(set) var text = ""
    fileprivate(set) var children: [XMLNode] = []

    fileprivate init(_ name: String, _ attributes: [String: String]) { (self.name, self.attributes) = (name, attributes) }

    func attribute(_ name: String) -> String { (attributes[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    func text(of child: String) -> String { children.first { $0.name == child }?.text ?? "" }
    func all(_ path: String...) -> [XMLNode] { path.reduce([self]) { nodes, name in nodes.flatMap { $0.children.filter { $0.name == name } } } }
    func descendants(_ name: String) -> [XMLNode] { children.flatMap { ($0.name == name ? [$0] : []) + $0.descendants(name) } }

    static func read(_ path: String) throws -> XMLNode {
        let reader = Reader()
        guard let data = FileManager.default.contents(atPath: path) else { throw CocoaError(.fileReadNoSuchFile) }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true // names come without their prefix
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else {
            throw SDSError(tr("SettingsPage", "NotValidXMLFile.Message", (path as NSString).lastPathComponent, "XML"))
        }
        return root
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var root: XMLNode?
        private var open: [XMLNode] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if open.count > 100 { return parser.abortParsing() }
            let node = XMLNode(name, attributes)
            if let parent = open.last { parent.children.append(node) } else { root = node }
            open.append(node)
        }
        func parser(_ parser: XMLParser, foundCharacters text: String) { open.last?.text += text }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { open.last?.text += String(decoding: data, as: UTF8.self) }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard let node = open.popLast() else { return }
            node.text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // None of the files has entities of its own; they could name other files or grow without end.
        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { parser.abortParsing() }
        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { parser.abortParsing() }
    }
}
