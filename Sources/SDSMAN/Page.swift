// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore

/// What the sidebar can show.
enum Page: Hashable {
    case overview, jobs, multicast, settings
    case imageGroups, imageGroup(String)
    case driverPackages, driverGroups, driverGroup(String)
    case computers, pending, clientLogs

    static let main: [Page] = [.overview, .jobs, .multicast, .settings, .imageGroups, .driverPackages, .driverGroups, .computers, .pending, .clientLogs]

    var title: String {
        switch self {
        case .overview: trLabel("MainForm", "OverviewToolStripMenuItem.Text")
        case .jobs: trLabel("MainForm", "JobsToolStripMenuItem.Text")
        case .multicast: trLabel("MainForm", "Multicast.Label")
        case .settings: trLabel("MainForm", "ServerSettingsToolStripMenuItem.Text")
        case .imageGroups: trLabel("MainForm", "ImageGroupsToolStripMenuItem.Text")
        case .driverPackages: trLabel("MainForm", "DriverPackagesToolStripMenuItem.Text")
        case .driverGroups: trLabel("MainForm", "DriverGroupsToolStripMenuItem.Text")
        case .computers: trLabel("MainForm", "ComputersToolStripMenuItem.Text")
        case .pending: trLabel("MainForm", "PendingDevicesToolStripMenuItem.Text")
        case .clientLogs: trLabel("MainForm", "ClientLogsToolStripMenuItem.Text")
        case .imageGroup(let name), .driverGroup(let name): name
        }
    }

    var symbol: String {
        switch self {
        case .overview: "house"
        case .jobs: "list.bullet.rectangle"
        case .multicast: "dot.radiowaves.left.and.right"
        case .settings: "gearshape"
        case .imageGroups: "externaldrive"
        case .driverPackages: "shippingbox"
        case .driverGroups: "square.stack.3d.up"
        case .imageGroup, .driverGroup: "folder"
        case .computers: "desktopcomputer"
        case .pending: "questionmark.circle"
        case .clientLogs: "doc.text"
        }
    }

    /// What the server calls the things on the page when they change.
    var topics: Set<String> {
        switch self {
        case .overview: ["imageGroups", "images", "drivers", "driverGroups", "computers", "pendingDevices", "multicast", "jobs"]
        case .jobs: ["jobs"]
        case .multicast: ["multicast"]
        case .settings: ["settings"]
        case .imageGroups, .imageGroup: ["imageGroups", "images"]
        case .driverPackages, .driverGroups, .driverGroup: ["drivers", "driverGroups"]
        case .computers: ["computers"]
        case .pending: ["pendingDevices"]
        case .clientLogs: ["clientLogs"]
        }
    }

    /// Seconds between readings when the server cannot say what changed.
    var pollSeconds: Int {
        switch self {
        case .jobs: 2
        case .overview, .multicast, .pending: 5
        default: 15
        }
    }
    /// The server does not report the changes of its multicast sender.
    var alwaysPolls: Bool { self == .multicast }
}
