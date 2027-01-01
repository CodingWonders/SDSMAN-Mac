// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

@main
struct SDSManagerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @AppStorage(Preferences.Key.colorMode) private var colorMode = Preferences.ColorMode.system

    init() {
        if let folder = Bundle.main.resourceURL?.appending(path: "language") {
            // The language of this program in System Settings, or that of the system.
            Localizer.use(Localizer(directory: folder, code: Localizer.pick(for: Bundle.main.preferredLocalizations)))
        }
    }

    /// In the title bar and, from Info.plist, in the menu bar.
    static let fullName = "DISMTools System Deployment Services Manager"

    var body: some Scene {
        Window(Self.fullName, id: "main") {
            MainView(model: delegate.model)
                .onChange(of: colorMode, initial: true) { NSApp.appearance = colorMode.appearance }
        }
        .defaultSize(width: 1100, height: 700)
        .commands { AppCommands(model: delegate.model) }

        Window(tr("Mac", "About.Label"), id: AboutView.id) { AboutView() }
            .windowResizability(.contentSize)
            .windowStyle(.hiddenTitleBar)
            .defaultPosition(.center)
            .restorationBehavior(.disabled)
            .commandsRemoved() // it is in the menu of the program

        Settings { SettingsView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) { model.watchInput() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Does not leave a session behind on the server.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.session != nil else { return .terminateNow }
        if let migration = model.migration, migration.isRunning {
            migration.asksToStop = true
            return .terminateCancel
        }
        if !model.settingsEdits.isEmpty {
            let alert = NSAlert()
            alert.messageText = tr("LinuxShell", "Unsaved.Label")
            alert.informativeText = tr("LinuxShell", "DiscardEdits.Message")
            alert.addButton(withTitle: trLabel("MessageBox", "Cancel.Button"))
            alert.addButton(withTitle: tr("LinuxShell", "Discard.Label")).hasDestructiveAction = true
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        Task {
            await model.signOut()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) { AboutButton() }
        CommandGroup(replacing: .newItem) {}
        CommandMenu(trLabel("MainForm", "SessionToolStripMenuItem.Text")) {
            Button(trLabel("MainForm", "RefreshToolStripMenuItem.Text"), systemImage: "arrow.clockwise") { model.refresh() }
                .keyboardShortcut("r")
                .disabled(!model.isOpen)
            Divider()
            // Only an administrator can, and only when SDS runs next to WDS.
            Button(ellipsis(trLabel("MainForm", "MigrateDataFromWDSServerToolStripMenuItem.Text")), systemImage: "square.and.arrow.down.on.square") { model.migrateFromWds() }
                .disabled(!model.hasWds || !model.isOpen || model.isAsking)
            Divider()
            PictureButtons(model: model)
            Divider()
            Button(tr("LinuxShell", "LockNow.Label"), systemImage: "lock") { model.lock() }
                .keyboardShortcut("l", modifiers: [.option, .command])
                .disabled(!model.canLock)
            Button(trLabel("MainForm", "SignOutToolStripMenuItem.Text"), systemImage: "rectangle.portrait.and.arrow.right") { model.askToSignOut() }
                .disabled(model.session == nil)
        }
        SidebarCommands()
        ActionMenu(model: model)
        CommandGroup(after: .sidebar) {
            ForEach(Array(Page.main.enumerated()), id: \.element) { index, page in
                Button(page.title, systemImage: page.symbol) { model.page = page }
                    .keyboardShortcut(KeyEquivalent(Character(String((index + 1) % 10))))
            }
            .disabled(!model.isOpen)
            Divider()
        }
        CommandGroup(replacing: .help) {
            if let session = model.session, let address = URL(string: session.endpoint.base + "openapi/v1.json") {
                Link(trLabel("MainForm", "OpenApiDocumentToolStripMenuItem.Text"), destination: address)
            }
            if let address = URL(string: "https://github.com/CodingWonders/SDSMAN-Linux") {
                Link(tr("AboutDialog", "btnGitHub.AccessibleName"), destination: address)
            }
        }
    }
}

extension Preferences.ColorMode {
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    var title: String {
        switch self {
        case .system: trLabel("MainForm", "UseSystemSettingToolStripMenuItem.Text")
        case .light: trLabel("MainForm", "LightToolStripMenuItem.Text")
        case .dark: trLabel("MainForm", "DarkToolStripMenuItem.Text")
        }
    }
}
