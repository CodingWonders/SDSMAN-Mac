// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

struct PageView: View {
    let model: AppModel
    let page: Page

    var body: some View {
        switch page {
        case .overview: OverviewPage(model: model)
        case .jobs: JobsPage(model: model)
        case .multicast: MulticastPage(model: model)
        case .settings: ServerSettingsPage(model: model)
        case .imageGroups: ImageGroupsPage(model: model)
        case .imageGroup(let name): ImagesPage(model: model, group: name)
        case .driverPackages: DriversPage(model: model)
        case .driverGroups: DriverGroupsPage(model: model)
        case .driverGroup(let name): DriverGroupPage(model: model, name: name)
        case .computers: ComputersPage(model: model)
        case .pending: PendingDevicesPage(model: model)
        case .clientLogs: ClientLogsPage(model: model)
        }
    }
}
