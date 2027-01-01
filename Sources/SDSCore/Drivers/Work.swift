// SPDX-License-Identifier: GPL-3.0-or-later
// Work that blocks a thread: other programs, and folders with thousands of files.
import Foundation
import Synchronization

/// Tells how far something is, and hears that it has to stop.
public final class Work: Sendable {
    private struct State { var isCancelled = false, process: Process? }
    private let state = Mutex(State())
    let progress: @Sendable (Double) -> Void

    init(_ progress: @escaping @Sendable (Double) -> Void = { _ in }) { self.progress = progress }

    func check() throws { if state.withLock({ $0.isCancelled }) { throw CancellationError() } }

    fileprivate func cancel() {
        state.withLock {
            $0.isCancelled = true
            if let process = $0.process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Runs `body` on a thread of its own.
    public static func run<T: Sendable>(_ progress: @escaping @Sendable (Double) -> Void = { _ in }, _ body: @escaping @Sendable (Work) throws -> T) async throws -> T {
        let work = Work(progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                DispatchQueue.global(qos: .userInitiated).async {
                    waiting.resume(with: Result {
                        try work.check()
                        return try body(work)
                    })
                }
            }
        } onCancel: { work.cancel() }
    }

    /// Starts a program and waits for its end. Percentages in its output are the progress.
    func run(_ program: String, _ arguments: [String]) throws -> (status: Int32, errors: String) {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let problems = Mutex(Data()), group = DispatchGroup()
        try state.withLock {
            if $0.isCancelled { throw CancellationError() }
            try process.run()
            $0.process = process
        }
        group.enter()
        DispatchQueue.global().async {
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            problems.withLock { $0 = data }
            group.leave()
        }
        while case let data = output.fileHandleForReading.availableData, !data.isEmpty {
            if let last = String(decoding: data, as: UTF8.self).matches(of: /(\d{1,3})%/).last, let percent = Double(last.1) { progress(min(percent / 100, 1)) }
        }
        process.waitUntilExit()
        group.wait()
        state.withLock { $0.process = nil }
        try check()
        return (process.terminationReason == .exit ? process.terminationStatus : -1,
                String(decoding: problems.withLock { $0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Programs that come from Homebrew or MacPorts. An app that Finder starts does not have their folders in its PATH.
enum Tool {
    static func find(_ names: String...) -> String? {
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return names.lazy.flatMap { name in folders.lazy.map { $0 + "/" + name } }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static func sevenZip() throws -> String {
        guard let program = find("7zz", "7z", "7za") else { throw SDSError(tr("DriverPackFiles", "NoSevenZip.Message")) }
        return program
    }
}

/// A folder that is deleted with the object.
public final class TemporaryFolder: Sendable {
    public let path: String

    public init() throws {
        path = FileManager.default.temporaryDirectory.path + "/sdsman-drivers-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit {
        let path = path
        DispatchQueue.global(qos: .utility).async { // there can be thousands of files
            let files = FileManager.default
            if (try? files.removeItem(atPath: path)) != nil { return }
            // An archive can have folders that may not be written to.
            for name in files.enumerator(atPath: path) ?? .init() {
                guard let name = name as? String else { continue }
                var isFolder: ObjCBool = false
                if files.fileExists(atPath: path + "/" + name, isDirectory: &isFolder), isFolder.boolValue { chmod(path + "/" + name, 0o700) }
            }
            try? files.removeItem(atPath: path)
        }
    }
}
