// SPDX-License-Identifier: GPL-3.0-or-later
// Live updates: asks the server for changes with a long poll, and watches the connection.
import Foundation
import Network

@MainActor
public final class ServerWatcher {
    public enum Event: Equatable, Sendable {
        /// Something changed; nil stands for everything.
        case changed(Set<String>?)
        /// The time that the page wanted to be read again after.
        case polled
        case lost, restored
        /// The server does not know the session any more. Nothing comes after this.
        case ended
    }

    private struct Changes: Decodable { var token: ItemID?, all: Bool?, changed: [String]? }

    private let client: RestClient
    private let handler: (Event) -> Void
    private let waitSeconds: Int
    private let network = NWPathMonitor()
    private var loop: Task<Void, Never>?
    private var step: Task<Changes?, any Error>?
    private var token: String?
    private var hasChanges = true // servers before this feature answer 404
    private var isLost = false
    private var checksNow = false
    private var pollSeconds = 15
    private var alwaysPolls = false

    public init(_ client: RestClient, waitSeconds: Int = 15, handler: @escaping (Event) -> Void) {
        self.client = client
        self.waitSeconds = waitSeconds
        self.handler = handler
    }

    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while let self, !Task.isCancelled, await self.runOnce() {}
        }
        var isFirst = true
        network.pathUpdateHandler = { [weak self] _ in
            MainActor.assumeIsolated {
                if !isFirst { self?.checkNow() }
                isFirst = false
            }
        }
        network.start(queue: .main)
    }

    public func stop() {
        loop?.cancel()
        step?.cancel()
        network.cancel()
    }

    /// How often the page wants to be read again. `always`: the server does not report every change of it.
    public func setPolling(seconds: Int, always: Bool) {
        let isSooner = hasChanges ? always && !alwaysPolls : seconds < pollSeconds
        pollSeconds = seconds
        alwaysPolls = always
        if isSooner, !isLost { step?.cancel() }
    }

    /// Checks the connection at once.
    public func checkNow() {
        checksNow = true
        step?.cancel()
    }

    private var failures = 0

    /// One request, and the pause after it when it fails. False at the end of the session.
    private func runOnce() async -> Bool {
        let isQuick = checksNow || failures > 0
        checksNow = false
        if !hasChanges, !isQuick, await !pause(pollSeconds) { return !Task.isCancelled }

        let client = client, token = token, asksForChanges = hasChanges
        let seconds = isQuick ? 0 : alwaysPolls ? pollSeconds : waitSeconds
        let request = Task<Changes?, any Error> {
            guard asksForChanges else {
                try await client.send("GET", "api/auth/me")
                return nil
            }
            var path = "api/changes?wait=\(seconds)"
            if let token { path += "&since=\(RestClient.segment(token))" }
            return try client.decode(await client.send("GET", path, timeout: TimeInterval(seconds + 8)))
        }
        step = request
        let result = await request.result
        guard !Task.isCancelled else { return false }
        if request.isCancelled { return true }

        switch result {
        case .failure(let error):
            let kind = (error as? SDSError)?.kind
            if kind == .status(404), hasChanges {
                hasChanges = false
                return true
            }
            failures += 1
            // One failure can be chance; the second one, a moment later, is not.
            if failures >= 2 {
                if kind == .status(401) || kind == .status(403) {
                    handler(.ended)
                    return false
                }
                if !isLost {
                    isLost = true
                    handler(.lost)
                }
            }
            _ = await pause(failures < 2 ? 1 : [2, 3, 5, 10, 15][min(failures - 2, 4)])
            return !Task.isCancelled

        case .success(let answer):
            failures = 0
            if isLost {
                isLost = false
                hasChanges = true // the server may have been updated meanwhile
                handler(.restored)
            }
            guard let answer else {
                if !isQuick { handler(.polled) }
                return true
            }
            let isFirst = self.token == nil
            self.token = answer.token?.description
            if isFirst { return true }
            if answer.all == true {
                handler(.changed(nil))
            } else if let topics = answer.changed, !topics.isEmpty {
                handler(.changed(Set(topics)))
            } else if alwaysPolls, !isQuick {
                handler(.polled)
            }
            return true
        }
    }

    /// False when something woke it before the time.
    private func pause(_ seconds: Int) async -> Bool {
        let sleep = Task<Changes?, any Error> {
            try await Task.sleep(for: .seconds(seconds))
            return nil
        }
        step = sleep
        _ = await sleep.result
        return !sleep.isCancelled
    }
}
