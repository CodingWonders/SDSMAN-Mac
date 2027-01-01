// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import Observation
import SDSCore

/// Who is signed in, which page is shown, and what the connection to the server is doing.
@MainActor @Observable
final class AppModel {
    enum Connection: Equatable { case fine, lost(since: Date), restored, ended }

    private(set) var session: Session?
    /// Shown in the sign-in window after a session that ended by itself.
    private(set) var farewell: String?
    private(set) var connection = Connection.fine
    private(set) var isLocked = false
    /// Signed in, and not locked.
    var isOpen: Bool { session != nil && !isLocked }
    @ObservationIgnored var lastInput = ContinuousClock.now
    // The tests have their own.
    @ObservationIgnored var preferences = Preferences()
    @ObservationIgnored var passwords: any PasswordStore = Keychain()
    @ObservationIgnored var confirmOwner: @MainActor (String) async throws -> Void = { try await DeviceOwner.confirm($0) }
    @ObservationIgnored var pictures = AccountPictures()
    /// Of the account that is signed in, when somebody chose one.
    var picture: CGImage?
    /// Goes up each time that the shown page has to be read again.
    private(set) var pageRevision = 0

    var page = Page.overview {
        didSet { if page != oldValue { applyPolling() } }
    }

    // On top of the pages
    var sheet: PresentedSheet?
    var question: Question?
    var problem: String?
    var note: String?
    var activities: [Activity] = []
    /// Changes of the server settings that are not saved. They stay while other pages are shown.
    var settingsEdits: [String: JSONValue] = [:]
    @ObservationIgnored var noteTimer: Task<Void, Never>?

    // The sidebar
    private(set) var imageGroups: [ImageGroup] = []
    private(set) var driverGroups: [DriverGroup] = []
    private(set) var server: ServerInfo?

    /// The server runs next to a WDS server that can be migrated.
    var hasWds = false
    @ObservationIgnored var migration: Migration?

    @ObservationIgnored private var watcher: ServerWatcher?
    @ObservationIgnored private var pageIsStale = false
    @ObservationIgnored private var sidebarIsStale = false
    @ObservationIgnored private var catchUp: Task<Void, Never>?
    @ObservationIgnored private var restoredTimer: Task<Void, Never>?

    // MARK: Session

    func signedIn(_ session: Session) {
        self.session = session
        farewell = nil
        page = .overview
        lastInput = .now
        startWatching(session)
    }

    func lock() {
        guard isOpen else { return }
        stopWatching() // the pages are read again when it is unlocked
        note = nil
        isLocked = true
    }

    /// After the session was unlocked. With another role, the pages have other actions.
    func resume(_ session: Session) {
        if session.account.isAdmin != self.session?.account.isAdmin {
            page = .overview
            settingsEdits = [:]
        }
        self.session = session
        isLocked = false
        lastInput = .now
        startWatching(session)
    }

    private func startWatching(_ session: Session) {
        connection = .fine
        loadPicture()
        let watcher = ServerWatcher(session.client) { [weak self] in self?.handle($0) }
        self.watcher = watcher
        applyPolling()
        watcher.start()
        Task { await loadSidebar() }
        Task { await checkWds() }
    }

    /// Asks first when something would be lost.
    func askToSignOut() {
        if settingsEdits.isEmpty {
            Task { await signOut() }
            return
        }
        ask(tr("LinuxShell", "Unsaved.Label"), tr("LinuxShell", "DiscardEdits.Message"), button: tr("LinuxShell", "Discard.Label"), isDestructive: true) { Task { await self.signOut() } }
    }

    func signOut() async {
        guard let session else { return }
        forget()
        await session.signOut()
    }

    /// After the session ended by itself.
    func signInAgain() {
        let host = session?.endpoint.host ?? ""
        forget()
        farewell = tr("MainForm", "SessionEnded.Message", host)
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
        catchUp?.cancel()
        catchUp = nil
        restoredTimer?.cancel()
        connection = .fine
        pageIsStale = false
        sidebarIsStale = false
    }

    private func forget() {
        stopWatching()
        isLocked = false
        activities.forEach { $0.task?.cancel() }
        activities = []
        settingsEdits = [:]
        (sheet, question, problem, note) = (nil, nil, nil, nil)
        migration?.abandon()
        migration = nil
        hasWds = false
        session = nil
        picture = nil
        server = nil
        imageGroups = []
        driverGroups = []
        farewell = nil
    }

    // MARK: Reading again

    func refresh() {
        pageRevision += 1
        Task { await loadSidebar() }
    }

    func checkConnection() {
        watcher?.checkNow()
    }

    func loadSidebar() async {
        guard let session else { return }
        async let images = session.imageGroups()
        async let drivers = session.driverGroups()
        async let info = session.serverInfo()
        // The pages tell about problems.
        guard let answer = try? await (images, drivers, info), self.session === session else { return }
        (imageGroups, driverGroups, server) = answer
        switch page { // a group that is gone has no page
        case .imageGroup(let name) where !answer.0.contains(where: { $0.name == name }): page = .imageGroups
        case .driverGroup(let name) where !answer.1.contains(where: { $0.name == name }): page = .driverGroups
        default: break
        }
    }

    private func applyPolling() {
        watcher?.setPolling(seconds: page.pollSeconds, always: page.alwaysPolls)
    }

    private func handle(_ event: ServerWatcher.Event) {
        switch event {
        case .changed(let topics):
            pageIsStale = pageIsStale || topics.map { !$0.isDisjoint(with: page.topics) } ?? true
            sidebarIsStale = sidebarIsStale || topics.map { !$0.isDisjoint(with: ["imageGroups", "images", "driverGroups", "drivers", "pendingDevices"]) } ?? true
            readWhatIsStale()
        case .polled:
            pageIsStale = true
            readWhatIsStale()
        case .lost:
            restoredTimer?.cancel()
            connection = .lost(since: .now)
        case .restored:
            connection = .restored
            pageIsStale = true
            sidebarIsStale = true
            readWhatIsStale()
            restoredTimer = Task {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, connection == .restored { connection = .fine }
            }
        case .ended:
            connection = .ended
        }
    }

    /// At once, and then once a second at most: a running job reports changes all the time.
    private func readWhatIsStale() {
        guard catchUp == nil else { return }
        catchUp = Task {
            while !Task.isCancelled, pageIsStale || sidebarIsStale {
                if pageIsStale {
                    pageIsStale = false
                    pageRevision += 1
                }
                if sidebarIsStale {
                    sidebarIsStale = false
                    await loadSidebar()
                }
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled { catchUp = nil }
        }
    }
}
