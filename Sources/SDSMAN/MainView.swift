// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

struct MainView: View {
    let model: AppModel

    var body: some View {
        if let session = model.session, model.isLocked {
            LockView(model: model, session: session)
                .frame(minWidth: 520, minHeight: 460)
                .modifier(DeskModifier(model: model)) // signing out can ask something
        } else if let session = model.session {
            BrowserView(model: model, session: session)
                .frame(minWidth: 760, minHeight: 460)
        } else {
            SignInView(model: model)
                .frame(minWidth: 520, minHeight: 600) // all fields and a problem
        }
    }
}

/// The sidebar and the page that is chosen in it.
struct BrowserView: View {
    @Bindable var model: AppModel
    let session: Session

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 360)
        } detail: {
            PageView(model: model, page: model.page)
                .id(model.page)
                .bar { ConnectionBanner(model: model, host: session.endpoint.host) }
                .safeAreaInset(edge: .bottom, spacing: 0) { ActivityBar(model: model) }
                .toolbar { toolbar }
        }
        .modifier(DeskModifier(model: model))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Button(trLabel("MainForm", "RefreshToolStripMenuItem.Text"), systemImage: "arrow.clockwise") { model.refresh() }
                .help(trLabel("MainForm", "RefreshToolStripMenuItem.Text"))
        }
        ToolbarItem {
            Menu {
                Section("\(session.account.name ?? "") — \(valueText("Role", session.account.isAdmin == true ? "Admin" : "Reader"))") {
                    Text(tr("MainForm", "Server.Label", session.endpoint.host))
                    PictureButtons(model: model)
                    Button(tr("LinuxShell", "LockNow.Label"), systemImage: "lock") { model.lock() }.disabled(!model.canLock)
                    Button(trLabel("MainForm", "SignOutToolStripMenuItem.Text"), systemImage: "rectangle.portrait.and.arrow.right") { model.askToSignOut() }
                }
            } label: {
                Label { Text(session.account.name ?? "") } icon: {
                    if let picture = model.picture { AccountPictureView.icon(picture) } else { Image(systemName: "person.crop.circle") }
                }
            }
            .help(session.account.name ?? "")
        }
    }
}

struct Sidebar: View {
    @Bindable var model: AppModel
    @AppStorage("showsImageGroups") private var showsImageGroups = true
    @AppStorage("showsDriverGroups") private var showsDriverGroups = true

    var body: some View {
        List(selection: $model.page) { // some page is always chosen
            Section(trLabel("MainForm", "ServerNode.Text")) {
                row(.overview)
                row(.jobs)
                row(.multicast)
                row(.settings)
            }
            Section(trLabel("MainForm", "InstallImages.Label")) {
                DisclosureGroup(isExpanded: $showsImageGroups) {
                    ForEach(model.imageGroups) { row(.imageGroup($0.name), help: $0.description) }
                } label: { row(.imageGroups) }
            }
            Section(trLabel("MainForm", "Drivers.Label")) {
                row(.driverPackages)
                DisclosureGroup(isExpanded: $showsDriverGroups) {
                    ForEach(model.driverGroups) { group in
                        row(.driverGroup(group.name), help: group.description)
                            .dropDestination(for: String.self) { items, _ in _ = model.addDragged(items, to: group.name) }
                    }
                } label: { row(.driverGroups) }
            }
            Section(trLabel("MainForm", "Clients.Label")) {
                row(.computers)
                row(.pending, badge: model.server?.counts?.pendingDevices ?? 0)
                row(.clientLogs)
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ page: Page, badge: Int = 0, help: String? = nil) -> some View {
        // The tag comes last: the list does not find it inside a badge.
        Label(page.title, systemImage: page.symbol).lineLimit(1).badge(badge).help(help ?? "").tag(page)
    }
}

/// Says that the connection is lost, or that the session is over. The page stays below it.
struct ConnectionBanner: View {
    let model: AppModel
    let host: String

    var body: some View {
        switch model.connection {
        case .fine:
            EmptyView()
        case .lost(let since):
            banner(tr("MainForm", "ConnectionLost.Message", host, since.formatted(date: .omitted, time: .shortened)), "wifi.exclamationmark", .orange,
                   trLabel("MainForm", "TryNow.Label")) { model.checkConnection() }
        case .restored:
            banner(tr("MainForm", "ConnectionRestored.Message", host), "checkmark.circle.fill", .green)
        case .ended:
            banner(tr("MainForm", "SessionEnded.Message", host), "person.crop.circle.badge.exclamationmark", .orange,
                   trLabel("MainForm", "SignInAgain.Label")) { model.signInAgain() }
        }
    }

    private func banner(_ text: String, _ symbol: String, _ color: Color, _ button: String = "", action: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).lineLimit(3)
            Spacer()
            if !button.isEmpty { Button(button, action: action) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .onChange(of: text, initial: true) { AccessibilityNotification.Announcement(text).post() }
    }
}

/// A message about a problem, inside the content it is about.
struct ProblemLabel: View {
    let text: String

    var body: some View {
        Label {
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
        .accessibilityElement(children: .combine)
        .onChange(of: text, initial: true) { AccessibilityNotification.Announcement(text).post() }
    }
}
