// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import SDSCore

let project = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let languages = project.appending(path: "Resources/language")

/// The tests compare English texts.
let english: Void = Localizer.use(Localizer(directory: languages, code: "en-US"))

/// The stand-in server, on a port of its own.
final class MockServer {
    let port: Int
    let folder: URL
    private var process = Process()
    private let arguments: [String]

    var log: String { (try? String(contentsOf: folder.appending(path: "log"), encoding: .utf8)) ?? "" }

    init(tls: Bool = false, wds: Bool = false) async throws {
        _ = english
        folder = FileManager.default.temporaryDirectory.appending(path: "sdsman-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        port = try Self.freePort()
        var arguments = [project.appending(path: "Tests/mock/mock_server.py").path, "--port", String(port), "--log", folder.appending(path: "log").path]
        if wds { arguments.append("--wds") }
        if tls {
            let pem = folder.appending(path: "server.pem").path
            let openssl = Process()
            openssl.executableURL = URL(filePath: "/usr/bin/openssl")
            openssl.arguments = ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=localhost", "-keyout", pem, "-out", pem + ".crt"]
            openssl.standardError = FileHandle.nullDevice
            try openssl.run()
            openssl.waitUntilExit()
            let certificate = try Data(contentsOf: URL(filePath: pem + ".crt"))
            let file = try FileHandle(forWritingTo: URL(filePath: pem))
            try file.seekToEnd()
            try file.write(contentsOf: certificate)
            try file.close()
            arguments += ["--tls", pem]
        }
        self.arguments = arguments
        try await start()
    }

    /// Ends the server without a word.
    func pause() {
        process.terminate()
        process.waitUntilExit()
    }
    func resume() async throws {
        process = Process()
        try await start()
    }

    private func start() async throws {
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let end = ContinuousClock.now + .seconds(10)
        while !Self.answers(port), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
    }

    deinit {
        process.terminate()
        try? FileManager.default.removeItem(at: folder)
    }

    private static func withSocket<T>(_ port: Int, _ body: (Int32, UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(handle) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = in_port_t(port).bigEndian
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
    static func answers(_ port: Int) -> Bool { withSocket(port) { connect($0, $1, $2) == 0 } }
    static func freePort() throws -> Int {
        withSocket(0) { handle, address, size in
            _ = bind(handle, address, size)
            var bound = sockaddr_in(), length = size
            withUnsafeMutablePointer(to: &bound) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(handle, $0, &length) }
            }
            return Int(in_port_t(bigEndian: bound.sin_port))
        }
    }
}
