// SPDX-License-Identifier: GPL-3.0-or-later
// Draws windows without showing them. SDSMAN_PICTURES names a folder for the pictures.
import AppKit
import SwiftUI
import Testing
@testable import SDSCore
@testable import SDSMAN

@MainActor @Suite struct RenderTests {
    private func draw(_ name: String, _ view: some View, width: CGFloat, height: CGFloat?, when isReady: () -> Bool = { true }, check: (NSView) async throws -> Void = { _ in }) async throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height ?? host.fittingSize.height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        let end = ContinuousClock.now + .seconds(5)
        while !isReady(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        try await check(host)
        if let height { #expect(host.bounds.height < height + 60, "the content must not make the window grow") }
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        window.effectiveAppearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: picture) }
        let data = try #require(picture.representation(using: .png, properties: [:]))
        #expect(data.count > 5000)
        if let folder = ProcessInfo.processInfo.environment["SDSMAN_PICTURES"] {
            try data.write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
    }

    private func views<V: NSView>(_ type: V.Type, in root: NSView) -> [V] {
        root.subviews.flatMap { ((($0 as? V).map { [$0] }) ?? []) + views(type, in: $0) }
    }
    /// The rows of the sidebar with the groups of the stand-in server; nil is a heading.
    nonisolated static let rows: [Page?] = [
        nil, .overview, .jobs, .multicast, .settings,
        nil, .imageGroups, .imageGroup("Windows 11"), .imageGroup("Windows Server"), .imageGroup("Ünïcode 组"),
        nil, .driverPackages, .driverGroups, .driverGroup("Latitude 7440"), .driverGroup("Everything"),
        nil, .computers, .pending, .clientLogs]

    private func sidebar(in root: NSView) -> NSOutlineView? {
        // The tables of the pages are outline views, too; the sidebar is the leftmost.
        views(NSOutlineView.self, in: root).min { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// Waits until something is so, but not for long; the tests share one main thread.
    private func eventually(_ isSo: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(5)
        while !isSo(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        return isSo()
    }

    /// A click in the sidebar shows the page.
    @Test func sidebarSelects() async throws {
        let server = try await MockServer()
        let (model, _) = try await signedIn(server)
        let host = NSHostingView(rootView: Sidebar(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        try await Task.sleep(for: .milliseconds(300))
        #expect(await eventually { sidebar(in: host)?.numberOfRows == Self.rows.count })
        let list = try #require(sidebar(in: host))
        for page in [Page.settings, .driverGroup("Everything"), .pending, .computers] {
            list.selectRowIndexes([try #require(Self.rows.firstIndex(of: page))], byExtendingSelection: false)
            #expect(await eventually { model.page == page }, "\(page) \(model.page) \(list.selectedRow)")
        }
        for page in [Page.jobs, .pending, .imageGroup("Windows 11"), .overview] { // shown by a menu or a link
            model.page = page
            #expect(await eventually { list.selectedRow == Self.rows.firstIndex(of: page) }, "\(page)")
        }
        list.deselectAll(nil)
        #expect(await eventually { list.selectedRow == 1 })
        #expect(model.page == .overview)
        await model.signOut()
    }

    @Test func certificate() async throws {
        let server = try await MockServer(tls: true)
        let endpoint = try Endpoint("127.0.0.1:\(server.port)", https: true)
        var certificate: ServerCertificate?
        do { _ = try await Session.signIn(to: endpoint, userName: "admin", password: "admin") } catch { certificate = (error as? SDSError)?.certificate }
        let shown = try #require(certificate)
        try await draw("certificate", CertificateView(question: .init(certificate: shown, endpoint: endpoint)) { _ in }, width: 520, height: nil)
    }

    private func signedIn(_ server: MockServer) async throws -> (AppModel, Session) {
        let model = AppModel()
        useOwnStores(model)
        let session = try await Session.signIn(to: Endpoint("127.0.0.1:\(server.port)", https: false), userName: "admin", password: "admin")
        model.signedIn(session)
        let end = ContinuousClock.now + .seconds(10)
        while model.server == nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.server?.counts?.computers == 40)
        return (model, session)
    }

    /// The pages, and the last thing that each asks the server for.
    nonisolated static let pages: [[(Page, String)]] = [
        [(.overview, "jobs?take=20"), (.jobs, "jobs?take=100"), (.multicast, "multicast")],
        [(.settings, "server/client-unattend/arm64"), (.imageGroups, "image-groups"), (.imageGroup("Windows 11"), "images?group=Windows%2011")],
        [(.driverPackages, "drivers"), (.driverGroups, "driver-groups"), (.driverGroup("Latitude 7440"), "driver-groups/Latitude%207440/packages")],
        [(.computers, "computers"), (.pending, "pending-devices?status=Pending"), (.clientLogs, "client-logs?take=200")],
    ]

    @Test(arguments: 0..<4) func pages(part: Int) async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        for (page, path) in Self.pages[part] {
            // How often it was asked before: the sidebar reads the groups, too.
            func asked() -> Int { server.log.split(separator: "\n").count { $0.trimmingCharacters(in: .whitespaces) == "GET /api/" + path } }
            let before = asked()
            model.page = page
            let name = "page-" + String(describing: page).prefix { $0 != "(" }
            try await draw(name, BrowserView(model: model, session: session), width: 1100, height: 700) { asked() > before } check: { root in
                #expect(await eventually { sidebar(in: root)?.selectedRow == Self.rows.firstIndex(of: page) }, "\(page)")
            }
            #expect(asked() > before, "\(page)")
        }
        await model.signOut()
        #expect(model.session == nil)
    }

    /// Every dialog, as it opens.
    @Test(arguments: 0..<5) func dialogs(part: Int) async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        let images = try await session.allImages(), image = images[0], group = try await session.imageGroups()[0]
        let devices = try await session.pendingDevices(status: "Pending"), computer = try await session.computers()[0]
        func show(_ name: String, _ view: some View) async throws {
            try await draw("dialog-" + name, view.background(.background), width: NSHostingView(rootView: view).fittingSize.width, height: nil, check: { root in
                for bar in views(NSSegmentedControl.self, in: root) {
                    let frame = bar.convert(bar.bounds, to: root)
                    #expect(frame.width >= bar.intrinsicContentSize.width && frame.minX > 0 && frame.maxX < root.bounds.width, "the tabs of \(name) show their titles")
                }
            })
        }
        switch part {
        case 0:
            try await show("group-new", ImageGroupSheet(model: model, session: session, group: nil))
            try await show("group-permissions", GroupPermissionsSheet(model: model, session: session, group: group))
            try await show("group-delete", DeleteSheet<ImageGroup>(title: "Delete A", text: "Delete it?", also: "Also delete the 3 image(s) it contains", button: "Delete", name: \.name, work: { _, _ in }, done: {}, changed: {}, items: [group]))
            try await show("image", ImageSheet(model: model, session: session, image: image))
            try await show("image-copy", CopyImagesSheet(model: model, session: session, moves: false, targets: ["Windows Server"], images: [image], target: "Windows Server"))
            try await show("image-export", ExportImageSheet(model: model, session: session, image: image))
        case 1:
            try await show("image-replace", ReplaceImageSheet(model: model, session: session, image: image))
            try await show("image-filter", FilterSheet(isNew: true, filter: Filter(type: "Manufacturer", policy: "Include", values: ["Lenovo", "HP"])) { _ in })
            try await show("image-wizard", ImageWizard(model: model, session: session, group: nil, file: nil))
            try await show("computer-wizard", ComputerWizard(model: model, session: session))
            try await show("computer", ComputerSheet(model: model, session: session, computer: computer))
        case 2:
            try await show("driver-package", DriverPackageSheet(model: model, session: session, package: try await session.details(of: try await session.drivers()[0])))
            try await show("driver-group", DriverGroupSheet(model: model, session: session, group: model.driverGroups[0]))
            try await show("driver-group-new", NewDriverGroupSheet(model: model, session: session))
            try await show("driver-group-delete", DeleteDriverGroupsSheet(model: model, session: session, groups: model.driverGroups, packages: try await session.drivers()))
            try await show("driver-add-to-group", AddToGroupSheet(model: model, session: session, packages: try await session.drivers(), groups: ["Everything"], group: "Everything"))
            try await show("driver-pick", PickPackagesSheet(group: "Everything", packages: try await session.drivers()) { _ in })
        case 3:
            try await show("driver-wizard", DriverWizard(model: model, session: session, file: nil))
            try await show("driver-pack-wizard", DriverPackWizard(model: model, session: session, file: nil))
            try await show("device", DeviceSheet(device: devices[0]))
            try await show("log-entry", LogEntrySheet(entry: try await session.clientLogs(.init())[0]))
            try await show("all-settings", AllSettings(image).frame(width: 600, height: 500))
        default:
            try await show("approve", ApproveSheet(model: model, session: session, devices: [devices[0]]))
            try await show("reject", RejectSheet(model: model, session: session, devices: [devices[0]]))
            try await show("transmission", TransmissionSheet(model: model, session: session, images: images))
            let job = try await session.compact(group)
            try await show("job", JobSheet(jobs: [job, job], index: 0))
            try await show("report", TextSheet(title: "Consistency report", text: try await session.reconcile()))
        }
        await model.signOut()
    }

    /// The actions as the menus run them, with their messages.
    @Test func actionsRun() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        func run(_ actions: [PageAction], _ id: String) throws {
            let action = try #require(actions.first { $0.id == id })
            #expect(action.isEnabled)
            action.run()
        }
        let images = try await session.images(in: "Windows 11")
        #expect(model.actions(for: images, in: "Windows 11").first { $0.id == "export" }?.isEnabled == (images.count == 1))
        try run(model.actions(for: images, in: "Windows 11"), "toggle")
        #expect(await eventually { model.note == countText(images.count, "Image.Disabled") })
        try run(model.actions(for: [images[0]], in: "Windows 11"), "delete")
        #expect(model.isAsking && model.question?.isDestructive == true)
        #expect(!server.log.contains("DELETE /api/images"), "nothing happens before the answer")
        model.question?.action()
        model.question = nil
        #expect(await eventually { model.note == countText(1, "Image.Deleted") })
        // It is gone now: the problem waits until the open dialog is closed.
        model.present { ImageGroupSheet(model: model, session: $0, group: nil) }
        model.performEach([images[0]], "Delete", name: \.name, done: "") { try await $0.delete($1) }
        #expect(await eventually { model.activities.isEmpty })
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.problem == nil && model.sheet != nil)
        model.sheet = nil
        #expect(await eventually { model.problem != nil })
        model.problem = nil
        // A job is followed to its end.
        let groups = try await session.imageGroups()
        try run(model.actions(for: [groups[0]]), "compact")
        model.question?.action()
        model.question = nil
        #expect(await eventually { model.note?.hasPrefix("Group compacted: ") == true })
        // Settings: a number has to be one, and only what was edited is sent.
        model.settingsEdits = ["pendingMaxRetries": .string("many")]
        model.saveSettings()
        #expect(model.problem?.contains("whole number") == true && !model.settingsEdits.isEmpty)
        model.problem = nil
        model.settingsEdits = ["pendingMaxRetries": .string("12"), "pendingMessage": .string("")]
        model.saveSettings()
        #expect(await eventually { model.settingsEdits.isEmpty })
        #expect(try await session.settings().text("pendingMaxRetries") == "12")
        #expect(try await session.settings().has("pendingMessage") == false)
        await model.signOut()
    }

    /// Someone who may only read is offered nothing that changes something.
    @Test func readersGetNoActions() async throws {
        let server = try await MockServer()
        let model = AppModel()
        useOwnStores(model)
        model.signedIn(try await Session.signIn(to: Endpoint("127.0.0.1:\(server.port)", https: false), userName: "reader", password: "reader"))
        #expect(model.actions(for: [ImageGroup]()).isEmpty && model.actions(for: [], clients: []).isEmpty && model.overviewActions.isEmpty)
        // Properties, which only show something.
        for actions in [model.actions(for: [InstallImage](), in: "x"), model.actions(for: [Computer]()), model.actions(for: [PendingDevice](), shown: ""), model.actions(for: [DriverPackage]()),
                        model.actions(for: [DriverGroup]()), model.actions(for: [ClientLogEntry]()), model.actions(for: [], of: [])] { #expect(actions.map(\.id) == ["details"]) }
        #expect(model.actions(for: [DriverPackage](), in: "Everything").map(\.id) == ["properties", "details"])
        #expect(model.addDragged(["sdsman-driver-package:1"], to: "Everything") == false && !model.hasWds)
        // In the dialogs, everything is locked, and there is only a button to close them.
        let session = try #require(model.session)
        func fields(_ view: some View) async throws -> [NSTextField] {
            let window = window(view)
            try await Task.sleep(for: .milliseconds(500))
            return views(NSTextField.self, in: try #require(window.contentView)).filter { $0.isEditable && $0.isEnabled }
        }
        #expect(try await fields(ImageSheet(model: model, session: session, image: try await session.allImages()[0])).isEmpty)
        #expect(try await fields(ComputerSheet(model: model, session: session, computer: try await session.computers()[0])).isEmpty)
        #expect(try await fields(DriverPackageSheet(model: model, session: session, package: try await session.drivers()[0])).isEmpty)
        #expect(try await fields(DriverGroupSheet(model: model, session: session, group: try await session.driverGroups()[0])).isEmpty)
        await model.signOut()
    }

    private func window(_ view: some View) -> NSWindow {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        host.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return window
    }
    private func pressReturn(_ window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        _ = window.performKeyEquivalent(with: event)
    }
    /// Presses Return again and again, until something is so. Each step enables its button when it is ready.
    private func goOn(_ window: NSWindow, until isSo: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(12)
        while !isSo(), ContinuousClock.now < end {
            try pressReturn(window)
            try await Task.sleep(for: .milliseconds(250))
        }
        return isSo()
    }

    /// From the first step to the last, with nothing but the Return key.
    @Test func imageWizardAdds() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        let file = server.folder.appending(path: "install.wim")
        try Data(repeating: 1, count: 100_000).write(to: file)
        let window = window(ImageWizard(model: model, session: session, group: "Windows Server", file: file))
        #expect(try await goOn(window) { server.log.contains("POST /api/image-groups/Windows%20Server/images") })
        #expect(await eventually { model.note?.contains("The images were added to Windows Server.") == true })
        #expect(model.page == .imageGroup("Windows Server") && model.problem == nil)
        #expect(server.log.contains("\"indexes\":[1,2,3]"))
        #expect(server.log.split(separator: "\n").count { $0.hasPrefix("POST /api/uploads") } == 1, "the file is sent once")
        await model.signOut()
    }

    @Test func driverWizardAdds() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        model.page = .driverGroup("Everything") // its page proposes the group
        let file = server.folder.appending(path: "net.zip")
        try Data(repeating: 1, count: 1000).write(to: file)
        let window = window(DriverWizard(model: model, session: session, file: file))
        #expect(try await goOn(window) { server.log.contains("POST /api/drivers/import") })
        #expect(server.log.contains("\"driverGroups\":[\"Everything\"]") && server.log.contains("\"architectures\":null"))
        // Something was skipped, so there is a report.
        #expect(await eventually { model.sheet != nil })
        #expect(try await session.packages(in: "Everything").contains { $0.title.hasPrefix("Imported driver") })
        await model.signOut()
    }

    /// The whole migration, with nothing but the Return key. Meanwhile, quitting asks first.
    @Test func wdsWizardMigrates() async throws {
        let server = try await MockServer(wds: true)
        let (model, session) = try await signedIn(server)
        #expect(await eventually { model.hasWds })
        let migration = Migration()
        model.migration = migration
        let window = window(WdsWizard(model: model, session: session, migration: migration))
        #expect(try await goOn(window) { migration.isRunning || migration.summary != nil })
        let limit = ContinuousClock.now + .seconds(20)
        while migration.summary == nil, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(50)) }
        #expect(migration.summary?.failed == 0 && migration.summary?.wasStopped == false, "\(migration.log)")
        #expect(await eventually { model.imageGroups.contains { $0.name == "Legacy" } })
        #expect(!server.log.contains("wds/stop"), "WDS goes on unless it is chosen")
        #expect(server.log.contains("wds/boot-image") && migration.log.contains(":") && !migration.asksToStop)
        await model.signOut()
        #expect(!model.hasWds && model.migration == nil)
    }

    /// The steps of the wizard, as pictures.
    @Test func wdsWizardSteps() async throws {
        let server = try await MockServer(wds: true)
        let (model, session) = try await signedIn(server)
        let migration = Migration()
        for (step, name) in ["welcome", "inventory", "options", "confirm", "done"].enumerated() {
            try await draw("wds-" + name, WdsWizard(model: model, session: session, migration: step == 4 ? migration : Migration()).background(.background), width: 600, height: 520, check: { host in
                let window = try #require(host.window)
                func reads() -> Int { server.log.split(separator: "\n").count { $0.contains("wds/inventory") } }
                let before = reads()
                if step > 0 { #expect(try await goOn(window) { reads() > before }) }
                if step > 0 { #expect(await eventually { !views(NSTableView.self, in: host).isEmpty }, "what WDS has") }
                for _ in 0..<max(0, step - 1) {
                    try await Task.sleep(for: .milliseconds(700))
                    try pressReturn(window)
                }
                let limit = ContinuousClock.now + .seconds(20)
                while step == 4, migration.summary == nil, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(50)) }
                try await Task.sleep(for: .milliseconds(700))
                #expect((migration.summary != nil) == (step == 4))
                if name == "inventory" { #expect(!views(NSTableView.self, in: host).isEmpty) }
            })
        }
        await model.signOut()
    }

    @Test func aboutAndPicture() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        try await draw("about", AboutView().background(.background), width: 460, height: nil)
        let picture = project.appending(path: "Resources/icon.png")
        model.choosePart(of: picture)
        #expect(model.sheet != nil && model.problem == nil)
        model.sheet = nil
        let (image, _) = try AccountPictures.read(picture)
        let sheet = PictureSheet(model: model, account: session.account.name ?? "", file: picture, image: image, canTurn: true)
        try await draw("picture", sheet.background(.background), width: 420, height: nil, check: { host in
            try pressReturn(try #require(host.window))
            #expect(await eventually { model.picture != nil })
        })
        #expect(model.picture?.width == 256)
        try await draw("lock-picture", LockView(model: model, session: session), width: 700, height: 500)
        try await draw("toolbar-picture", BrowserView(model: model, session: session), width: 1100, height: 700)
        model.removePicture()
        #expect(model.picture == nil && model.problem == nil)
        model.choosePart(of: project.appending(path: "README.md"))
        #expect(model.sheet == nil && model.problem?.contains("not a picture") == true)
        await model.signOut()
    }

    @Test(.enabled(if: hasSevenZip)) func driverPackWizardAdds() async throws {
        let server = try await MockServer(), place = Place()
        try place.makePack()
        let (model, session) = try await signedIn(server)
        let window = window(DriverPackWizard(model: model, session: session, file: URL(filePath: place.path + "/office.dtdrvpak")))
        #expect(try await goOn(window) { server.log.split(separator: "\n").count { $0.hasPrefix("POST /api/drivers/import") } == 3 })
        #expect(await eventually { model.sheet != nil })
        #expect(await eventually { model.driverGroups.contains { $0.name == "Dell OptiPlex 7020 Micro" } })
        #expect(try await session.packages(in: "HP EliteBook 840").count == 1)
        #expect(try await session.packages(in: "Dell OptiPlex 7020 Micro").count == 2)
        #expect(model.problem == nil)
        await model.signOut()
    }

    /// The list of models, with the real catalogs: SDSMAN_ONLINE=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SDSMAN_ONLINE"] != nil), arguments: DriverCatalog.makers) func showsCatalogs(maker: String) async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        try await draw("catalog-" + maker, DriverPackWizard(model: model, session: session, file: nil, maker: maker).background(.background), width: 600, height: 520, check: { host in
            try pressReturn(try #require(host.window))
            let end = ContinuousClock.now + .seconds(20)
            while views(NSTableView.self, in: host).allSatisfy({ $0.numberOfRows < 200 }), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(100)) }
            #expect(views(NSTableView.self, in: host).contains { $0.numberOfRows > 200 })
            try await Task.sleep(for: .milliseconds(500))
        })
        await model.signOut()
    }

    /// The actions of the driver pages, and the dialogs that they open.
    @Test func driverActionsRun() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        func run(_ actions: [PageAction], _ id: String) throws { try #require(actions.first { $0.id == id && $0.isEnabled }).run() }
        let packages = try await session.drivers()
        try run(model.actions(for: [packages[0]]), "details")
        #expect(await eventually { model.sheet != nil })
        model.sheet = nil
        try run(model.actions(for: packages), "toggle")
        #expect(await eventually { model.note?.hasSuffix("disabled.") == true })
        #expect(try await session.drivers().allSatisfy { $0.enabled != true })
        let target = packages.filter { !($0.groups ?? []).contains("Latitude 7440") }
        #expect(model.addDragged(target.compactMap { model.dragText($0) }, to: "Latitude 7440") && !model.addDragged(["something else"], to: "Latitude 7440"))
        #expect(await eventually { model.note == countText(target.count, "Package.AddedTo", "Latitude 7440") })
        #expect(try await session.packages(in: "Latitude 7440").count == packages.count)
        try run(model.actions(for: [packages[0]], in: "Latitude 7440"), "remove")
        model.question?.action()
        model.question = nil
        #expect(await eventually { model.note == countText(1, "Package.Removed") })
        try run(model.actions(for: [packages[0]]), "delete")
        #expect(model.question?.isDestructive == true)
        model.question?.action()
        model.question = nil
        #expect(await eventually { model.note == countText(1, "Package.Deleted") })
        try run(model.actions(for: [model.driverGroups[0]]), "delete")
        #expect(await eventually { model.sheet != nil })
        #expect(try await session.driverGroups().count == 2, "nothing happens before the answer")
        await model.signOut()
    }

    /// A double click shows the properties, or opens a group.
    @Test func doubleClicks() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        let window = window(BrowserView(model: model, session: session))
        let host = try #require(window.contentView)
        func table() -> NSTableView? {
            let left = sidebar(in: host)
            return views(NSTableView.self, in: host).first { $0 !== left && $0.numberOfRows > 0 }
        }
        func doubleClick() async throws {
            #expect(await eventually { table() != nil })
            try await Task.sleep(for: .milliseconds(300))
            let list = try #require(table())
            // A window that is not shown gets no clicks, so the table is told that its first row had one.
            let clicked = try #require(class_getInstanceMethod(type(of: list), #selector(getter: NSTableView.clickedRow)))
            let old = method_setImplementation(clicked, imp_implementationWithBlock({ _ in 0 } as @convention(block) (AnyObject) -> Int))
            defer { method_setImplementation(clicked, old) }
            list.selectRowIndexes([0], byExtendingSelection: false)
            try await Task.sleep(for: .milliseconds(100))
            #expect(list.sendAction(list.doubleAction, to: list.target))
        }
        for page in [Page.computers, .imageGroup("Windows 11"), .driverPackages, .pending, .clientLogs] {
            model.page = page
            try await Task.sleep(for: .milliseconds(500))
            try await doubleClick()
            #expect(await eventually { model.sheet != nil }, "\(page)")
            model.sheet = nil
        }
        model.page = .driverGroups
        try await Task.sleep(for: .milliseconds(500))
        try await doubleClick()
        #expect(await eventually { model.page == .driverGroup("Latitude 7440") })
        await model.signOut()
    }

    @Test func computerWizardAdds() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        let window = window(ComputerWizard(model: model, session: session))
        let host = try #require(window.contentView)
        func fields() -> [NSTextField] { views(NSTextField.self, in: host).filter(\.isEditable) }
        #expect(await eventually { fields().count >= 4 })
        for (index, text) in ["WIZARD-PC", "02-00-00-00-00-77"].enumerated() {
            window.makeFirstResponder(fields()[index])
            (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        }
        window.makeFirstResponder(nil)
        #expect(try await goOn(window) { server.log.contains("POST /api/computers ") })
        let added = try await session.computers().last
        #expect(added?.name == "WIZARD-PC" && added?.macAddress == "02-00-00-00-00-77" && added?.joinDomain == true)
        await model.signOut()
    }

    @Test func toolbarShowsActions() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        let window = window(BrowserView(model: model, session: session))
        for (page, title) in [(Page.imageGroup("Windows 11"), "Add images…"), (.computers, "Add computer…"), (.multicast, "Start"), (.settings, "Save settings"), (.pending, "Approve…"), (.driverPackages, "Add driver pack…"), (.driverGroups, "New group…"), (.driverGroup("Everything"), "Group properties")] {
            model.page = page
            #expect(await eventually { window.toolbar?.items.contains { $0.label == title } == true }, "\(title): \(window.toolbar?.items.map(\.label) ?? [])")
            // The name of the program is in the title bar, that of the page below it.
            #expect(await eventually { window.title == SDSManagerApp.fullName && window.subtitle.hasPrefix(page.title) }, "\(window.title), \(window.subtitle)")
            if let folder = ProcessInfo.processInfo.environment["SDSMAN_PICTURES"], let frame = window.contentView?.superview, let picture = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: picture)
                try picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "window-\(page.title).png"))
            }
        }
        await model.signOut()
    }

    private actor Passwords: PasswordStore {
        var saved: [String: String] = [:]
        func has(_ user: String, on endpoint: Endpoint) -> Bool { saved[user] != nil }
        func read(_ user: String, on endpoint: Endpoint) -> String? { saved[user] }
        func save(_ password: String, _ user: String, on endpoint: Endpoint) { saved[user] = password }
        func forget(_ user: String, on endpoint: Endpoint) { saved[user] = nil }
    }
    /// Neither the settings, the keychain nor Touch ID of whoever runs the tests.
    private func useOwnStores(_ model: AppModel) {
        let name = "sdsman-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        model.preferences = Preferences(defaults)
        model.passwords = Passwords()
        model.confirmOwner = { _ in }
        model.pictures = AccountPictures(folder: FileManager.default.temporaryDirectory.appending(path: name))
    }
    private func message(_ work: () async throws -> Void) async -> String? {
        do { try await work() } catch { return error.localizedDescription }
        return nil
    }

    @Test func locksAndUnlocks() async throws {
        let server = try await MockServer()
        let (model, first) = try await signedIn(server)
        model.page = .computers
        // After ten minutes, unless something is open.
        model.lockWhenIdle(now: model.lastInput + .seconds(599))
        #expect(!model.isLocked)
        model.problem = "x"
        model.lockWhenIdle(now: model.lastInput + .seconds(601))
        #expect(!model.isLocked)
        model.problem = nil
        model.lastInput = .now
        model.lockWhenIdle(now: model.lastInput + .seconds(601))
        #expect(model.isLocked && !model.isOpen && !model.canLock)
        try await draw("lock", MainView(model: model), width: 700, height: 500)

        #expect(await message { try await model.unlock(password: "wrong") } == tr("MainForm", "WrongPasswordAccountCannotSign.Message"))
        #expect(await message { try await model.unlock(password: "") } == tr("MainForm", "EnterPassword.Message"))
        #expect(model.isLocked)
        try await model.unlock(password: "admin")
        #expect(model.isOpen && model.page == .computers && model.session !== first)
        await #expect(throws: SDSError.self) { try await first.serverInfo() } // the old one ended

        // With a saved password: only if the owner of the Mac agrees, and one that is wrong is forgotten.
        try await model.passwords.save("admin", "admin", on: first.endpoint)
        model.lock()
        model.confirmOwner = { _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) { try await model.unlock(password: "") }
        #expect(model.isLocked)
        model.confirmOwner = { _ in }
        try await model.unlock(password: "")
        #expect(model.isOpen)
        try await model.passwords.save("old", "admin", on: first.endpoint)
        model.lock()
        #expect(await message { try await model.unlock(password: "") } == tr("MainForm", "PasswordSavedWindowsHelloNo.Message"))
        #expect(await model.passwords.has("admin", on: first.endpoint) == false)

        model.preferences.idleLockMinutes = 0
        try await model.unlock(password: "admin")
        model.lockWhenIdle(now: model.lastInput + .seconds(99999))
        #expect(!model.isLocked, "never")
        model.lock()
        await model.signOut()
        #expect(model.session == nil && !model.isLocked)
    }

    @Test func signInWindow() async throws {
        let server = try await MockServer()
        for method in SignInMethod.allCases {
            let model = AppModel()
            useOwnStores(model)
            model.preferences.serverAddress = "127.0.0.1:\(server.port)"
            model.preferences.useHttps = false
            model.preferences.userName = "admin"
            model.preferences.windowsUserName = "SDS\\admin"
            model.preferences.signInMethod = method
            model.preferences.rememberPassword = true
            try await model.passwords.save("admin", "admin", on: Endpoint("127.0.0.1:\(server.port)", https: false))
            try await draw("sign-in-\(method)", MainView(model: model), width: 700, height: 600, check: { _ in
                try await Task.sleep(for: .milliseconds(400)) // the saved password is looked for
            })
            guard method == .password else { continue }
            let window = window(MainView(model: model))
            #expect(try await goOn(window) { model.session != nil }, "Return signs in with the saved password")
            #expect(try await model.passwords.has("admin", on: Endpoint("127.0.0.1:\(server.port)", https: false)))
            await model.signOut()
        }
        try await draw("settings", SettingsView(), width: 420, height: nil)
    }

    @Test func lostConnection() async throws {
        let server = try await MockServer()
        let (model, session) = try await signedIn(server)
        model.page = .computers
        server.pause()
        model.checkConnection()
        let limit = ContinuousClock.now + .seconds(8)
        while model.connection == .fine, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
        #expect({ if case .lost = model.connection { true } else { false } }())
        try await draw("lost", BrowserView(model: model, session: session), width: 1100, height: 700)
        await model.signOut()
    }

    /// The details of the certificate have to be found in the text of every language.
    @Test(arguments: Localizer.codes) func certificateRows(code: String) {
        let text = Localizer(directory: languages, code: code).text("MainForm", "CertificateNotTrustedComputerIssued.Message", ["h", "\n", "a", "b", "c", "d", "e", "f"])
        let parts = ServerCertificate.takeApart(text)
        #expect(parts.details.map(\.value).last == "f" && parts.details.count == 5)
        #expect(parts.details.allSatisfy { !$0.label.isEmpty && !$0.value.isEmpty } && !parts.remark.isEmpty)
    }
}
