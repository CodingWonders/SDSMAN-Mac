// SPDX-License-Identifier: GPL-3.0-or-later
// The catalogs of driver packs that Dell, HP and Lenovo publish.
import CryptoKit
import Foundation
import Synchronization

public struct CatalogPack: Hashable, Identifiable, Sendable {
    public var maker = "", model = "", system = "", ids = "", url = "", sha256 = "", md5 = "", size: Int64 = 0, only32Bit = false
    public var id: Self { self }
    public init(maker: String, model: String) { (self.maker, self.model) = (maker, model) }

    /// Every word is somewhere in the model, the system or the IDs.
    public func matches(_ words: [String]) -> Bool {
        let all = model + " " + system + " " + ids
        return words.allSatisfy { all.localizedCaseInsensitiveContains($0) }
    }
}

public enum DriverCatalog {
    public static let makers = ["Dell", "HP", "Lenovo"]

    static func address(_ maker: String) -> String {
        switch maker {
        case "Dell": "https://downloads.dell.com/catalog/DriverPackCatalog.cab"
        case "HP": "https://ftp.hp.com/pub/caps-softpaq/cmit/HPClientDriverPackCatalog.cab"
        default: "https://download.lenovo.com/cdrt/td/catalogv2.xml"
        }
    }

    private static let known = Mutex<[String: [CatalogPack]]>([:])

    /// Downloaded once while the program runs.
    public static func load(_ maker: String, progress: @escaping @Sendable (Double) -> Void) async throws -> [CatalogPack] {
        if let packs = known.withLock({ $0[maker] }) { return packs }
        let folder = try TemporaryFolder(), address = address(maker), file = folder.path + "/" + (address as NSString).lastPathComponent
        try await PublicDownload.run(address, to: file, progress: progress)
        let packs = try await Work.run { try read(maker, file, $0) }
        withExtendedLifetime(folder) { known.withLock { $0[maker] = packs } }
        return packs
    }

    static func read(_ maker: String, _ file: String, _ work: Work) throws -> [CatalogPack] {
        var xml = file
        if file.lowercased().hasSuffix(".cab") {
            let folder = (file as NSString).deletingLastPathComponent, name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
            let result = try work.run(Tool.sevenZip(), ["x", file, "-o" + folder, "-y", "-bso0", "-bsp0"])
            if result.status != 0 { throw SDSError(tr("DriverPackFiles", "UnpackFailed.Message", (file as NSString).lastPathComponent, result.errors.isEmpty ? String(result.status) : result.errors)) }
            guard let inner = DriverPacks.find(name + ".xml", in: folder) else { throw SDSError(tr("DriverPackFiles", "EmptyCatalog.Message")) }
            xml = inner
        }
        let root = try XMLNode.read(xml)
        let packs = (maker == "Dell" ? dell(root) : maker == "HP" ? hp(root) : lenovo(root)).filter { !$0.model.isEmpty && !$0.url.isEmpty }
        if packs.isEmpty { throw SDSError(tr("DriverPackFiles", "EmptyCatalog.Message")) }
        return packs.sorted {
            let order = $0.model.localizedStandardCompare($1.model)
            return order != .orderedSame ? order == .orderedAscending : $0.system.localizedStandardCompare($1.system) == .orderedDescending // the newest first
        }
    }

    private static func secure(_ url: String) -> String { url.lowercased().hasPrefix("http://") ? "https://" + url.dropFirst(7) : url }

    private static func dell(_ root: XMLNode) -> [CatalogPack] {
        var site = root.attribute("baseLocation")
        if site.isEmpty { site = "downloads.dell.com" }
        if !site.contains("://") { site = "https://" + site }
        while site.hasSuffix("/") { site.removeLast() }
        return root.all("DriverPackage").flatMap { entry -> [CatalogPack] in
            let path = entry.attribute("path").drop { $0 == "/" }
            if entry.attribute("type").lowercased() != "win" || path.isEmpty { return [] }
            var pack = CatalogPack(maker: "Dell", model: "")
            pack.url = secure(site + "/" + path)
            pack.size = Int64(entry.attribute("size")) ?? 0
            pack.md5 = entry.attribute("hashMD5")
            pack.sha256 = entry.all("Cryptography", "Hash").last { $0.attribute("algorithm").uppercased() == "SHA256" }?.text ?? ""
            let systems = entry.descendants("OperatingSystem")
            pack.only32Bit = !systems.isEmpty && systems.allSatisfy { $0.attribute("osArch").lowercased() == "x86" }
            var names: [String] = []
            for system in systems { names.addOnce(system.text(of: "Display")) }
            pack.system = names.joined(separator: ", ")
            var order: [String] = [], models: [String: (name: String, ids: [String])] = [:]
            for model in entry.descendants("Model") {
                let name = model.attribute("name"), key = name.lowercased()
                if models[key] == nil { order.append(key) }
                models[key, default: (name, [])].ids.addOnce(model.attribute("systemID"))
            }
            return order.map { key in
                var one = pack
                one.model = models[key]?.name ?? ""
                one.ids = models[key]?.ids.joined(separator: ", ") ?? ""
                return one
            }
        }
    }

    private static func hp(_ root: XMLNode) -> [CatalogPack] {
        let files = Dictionary(root.all("HPClientDriverPackCatalog", "SoftPaqList", "SoftPaq").map { ($0.text(of: "Id").lowercased(), $0) }) { $1 }
        return root.all("HPClientDriverPackCatalog", "ProductOSDriverPackList", "ProductOSDriverPack").compactMap { entry in
            guard let file = files[entry.text(of: "SoftPaqId").lowercased()] else { return nil }
            var pack = CatalogPack(maker: "HP", model: entry.text(of: "SystemName"))
            pack.system = entry.text(of: "OSName")
            pack.ids = entry.text(of: "SystemId").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
            pack.url = secure(file.text(of: "Url"))
            pack.sha256 = file.text(of: "SHA256")
            pack.md5 = file.text(of: "MD5")
            pack.size = Int64(file.text(of: "Size")) ?? 0
            pack.only32Bit = entry.text(of: "Architecture").hasPrefix("32")
            return pack
        }
    }

    private static func lenovo(_ root: XMLNode) -> [CatalogPack] {
        root.all("Model").flatMap { model in
            model.all("SCCM").map { file in
                var pack = CatalogPack(maker: "Lenovo", model: model.attribute("name"))
                var system = file.attribute("os")
                let release = file.attribute("version")
                if system.lowercased().hasPrefix("win"), !system.lowercased().hasPrefix("windows") { system = "Windows " + system.dropFirst(3) }
                if !release.isEmpty, release != "*" { system += " " + release }
                pack.system = system
                pack.ids = model.all("Types", "Type").map(\.text).joined(separator: ", ")
                pack.url = secure(file.text)
                pack.sha256 = file.attribute("crc") // that is what it is
                pack.md5 = file.attribute("md5")
                return pack
            }
        }
    }
}

/// Files of the manufacturers. Nothing about the server or the user goes there.
public enum PublicDownload {
    public static func run(_ pack: CatalogPack, to target: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await run(pack.url, to: target, sha256: pack.sha256, md5: pack.md5, progress: progress)
    }

    static func run(_ address: String, to target: String, sha256: String = "", md5: String = "", progress: @escaping @Sendable (Double) -> Void) async throws {
        func failed(_ reason: String) -> SDSError { SDSError(tr("DriverPackWizard", "DownloadFailed.Message", reason), kind: .connection) }
        guard let url = URL(string: address), url.scheme?.lowercased() == "https" else { throw failed(address) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        // The digest is that of the file as it is, so it must not come compressed.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let file: URL, response: URLResponse
        do { (file, response) = try await session.download(for: request, delegate: Delegate(progress)) } catch {
            try Task.checkCancellation()
            throw (error as? URLError)?.code == .timedOut ? SDSError(tr("DriverPackFiles", "NoAnswer.Message"), kind: .connection) : failed(error.localizedDescription)
        }
        let files = FileManager.default
        defer { try? files.removeItem(at: file) }
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else { throw failed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
        let size = try Int64(file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        if response.expectedContentLength > 0, size != response.expectedContentLength { throw SDSError(tr("DriverPackFiles", "Incomplete.Message"), kind: .connection) }
        if !sha256.isEmpty || !md5.isEmpty {
            let isGood = try await Work.run { work in
                let digests = try digests(of: file, work)
                return (sha256.isEmpty || sha256.lowercased() == digests.sha256) && (md5.isEmpty || md5.lowercased() == digests.md5)
            }
            if !isGood { throw SDSError(tr("DriverPackFiles", "WrongHash.Message", (target as NSString).lastPathComponent)) }
        }
        try files.moveItem(at: file, to: URL(filePath: target))
    }

    static func digests(of file: URL, _ work: Work) throws -> (sha256: String, md5: String) {
        var sha256 = SHA256(), md5 = Insecure.MD5()
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while try autoreleasepool(invoking: {
            try work.check()
            guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            sha256.update(data: data)
            md5.update(data: data)
            return true
        }) {}
        func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        return (hex(sha256.finalize()), hex(md5.finalize()))
    }

    private final class Delegate: NSObject, URLSessionTaskDelegate {
        private let progress: @Sendable (Double) -> Void
        private let observation = Mutex<UncheckedBox<NSKeyValueObservation>?>(nil)
        init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
        func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
            let progress = progress
            let new = UncheckedBox(task.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) })
            observation.withLock { $0 = new }
        }
        func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            request.url?.scheme?.lowercased() == "https" ? request : nil
        }
    }
}
