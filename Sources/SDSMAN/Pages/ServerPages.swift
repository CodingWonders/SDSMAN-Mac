// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func O(_ key: String) -> String { trLabel("OverviewPage", key) }
private func J(_ key: String) -> String { trLabel("JobsPage", key) }
private func M(_ key: String) -> String { trLabel("MulticastPage", key) }

private func tone(of job: Job) -> Tone { job.status == "Succeeded" ? .good : job.status == "Failed" ? .bad : .warning }

// MARK: Overview

struct OverviewPage: View {
    let model: AppModel

    private struct Data { var server: ServerInfo, jobs: [Job] }
    private struct Notice: Identifiable { var id: String { text }; let text: String, symbol: String, color: Color, page: Page? }

    var body: some View {
        PageContent(model: model, title: Page.overview.title, subtitle: { tr("OverviewPage", "ConnectedSDS.Message", $0.server.server ?? "", $0.server.version ?? "") }) { session in
            async let server = session.serverInfo()
            async let jobs = session.jobs(20)
            return try await Data(server: server, jobs: jobs)
        } content: { data in
            Form {
                Section { tiles(data.server.counts) }
                if model.isAdmin {
                    Section(O("lblQuickActions.Text")) {
                        ViewThatFits(in: .horizontal) { // in one row, or below each other when the titles need more room
                            HStack { quickActions }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), alignment: .leading)], alignment: .leading) { quickActions }
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Section(O("lblAttentionHeading.Text")) { ForEach(notices(data)) { row($0) } }
                Section(O("lblJobsHeading.Text")) { recent(data.jobs) }
                Section(O("lblServerHeading.Text")) { details(data.server) }
            }
            .formStyle(.grouped)
            .pageActions(model.overviewActions)
        }
    }

    private var quickActions: some View {
        ForEach(model.overviewActions) { Button($0.title, systemImage: $0.symbol, action: $0.run).fixedSize() }
    }

    private func tiles(_ counts: ServerInfo.Counts?) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
            tile("tileImageGroups.Caption", counts?.imageGroups, .imageGroups)
            tile("tileImages.Caption", counts?.images, .imageGroups)
            tile("tileDriverPackages.Caption", counts?.driverPackages, .driverPackages)
            tile("tileDriverGroups.Caption", counts?.driverGroups, .driverGroups)
            tile("tileComputers.Caption", counts?.computers, .computers)
            tile("tilePending.Caption", counts?.pendingDevices, .pending)
            tile("tileMulticast.Caption", counts?.multicastTransmissions, .multicast)
        }
    }

    private func tile(_ caption: String, _ count: Int?, _ page: Page) -> some View {
        Button { model.page = page } label: {
            VStack(alignment: .leading, spacing: 2) {
                Label((count ?? 0).formatted(), systemImage: page.symbol).font(.title2.weight(.semibold)).monospacedDigit()
                Text(O(caption)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func notices(_ data: Data) -> [Notice] {
        let failed = data.jobs.filter { $0.status == "Failed" && ($0.completedUtc ?? $0.createdUtc ?? .distantPast) > .now - 86400 }
        let running = data.jobs.count { !$0.isFinished }
        var notices: [Notice] = []
        if let pending = data.server.counts?.pendingDevices, pending > 0 {
            notices.append(Notice(text: tr("OverviewPage", "DeviceSWaitingApproval.Label", pending.formatted()), symbol: "questionmark.circle.fill", color: .orange, page: .pending))
        }
        if let last = failed.first {
            notices.append(Notice(text: tr("OverviewPage", "JobSFailedLast24.Message", failed.count.formatted(), last.description ?? ""), symbol: "xmark.octagon.fill", color: .red, page: .jobs))
        }
        if running > 0 {
            notices.append(Notice(text: tr("OverviewPage", "JobSRunning.Label", running.formatted()), symbol: "gearshape.arrow.triangle.2.circlepath", color: .accentColor, page: .jobs))
        }
        if data.server.counts?.imageGroups == 0 {
            notices.append(Notice(text: tr("OverviewPage", "NoImageGroupYetCreate.Message"), symbol: "folder.badge.plus", color: .secondary, page: .imageGroups))
        }
        return notices.isEmpty ? [Notice(text: tr("OverviewPage", "NothingNeedsAttention.Message"), symbol: "checkmark.circle.fill", color: .green, page: nil)] : notices
    }

    @ViewBuilder private func row(_ notice: Notice) -> some View {
        let label = Label { Text(notice.text) } icon: { Image(systemName: notice.symbol).foregroundStyle(notice.color) }
        if let page = notice.page {
            Button { model.page = page } label: {
                HStack {
                    label
                    Spacer()
                    Image(systemName: "chevron.forward").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            label
        }
    }

    @ViewBuilder private func recent(_ jobs: [Job]) -> some View {
        if jobs.isEmpty { Text(tr("OverviewPage", "gridRecentJobs.EmptyText")).foregroundStyle(.secondary) }
        ForEach(jobs.prefix(6)) { job in
            LabeledContent {
                Text(valueText("JobStatus", job.status) + (job.isFinished ? "" : " \(job.progressText)")).foregroundStyle(tone(of: job).color)
            } label: {
                Text(job.summary)
                Text("\(valueText("JobType", job.type)) · \(Format.date(job.createdUtc))")
            }
        }
    }

    @ViewBuilder private func details(_ server: ServerInfo) -> some View {
        value("lblServerCaption.Text", server.server)
        value("lblVersionCaption.Text", server.version)
        value("lblRootCaption.Text", server.root)
        share("lblImagesShareCaption.Text", server.shares?.images, "btnOpenImagesShare.Text")
        share("lblDriversShareCaption.Text", server.shares?.drivers, "btnOpenDriversShare.Text")
        value("lblDataDirectoryCaption.Text", server.dataDirectory)
        value("lblActiveDirectoryCaption.Text", server.activeDirectory.map { tr("OverviewPage", $0 ? "Enabled.Label" : "DisabledLocalDatabaseOnly.Label") })
    }

    @ViewBuilder private func value(_ key: String, _ text: String?) -> some View {
        if let text, !text.isEmpty { LabeledContent(O(key)) { Text(text).textSelection(.enabled) } }
    }

    @ViewBuilder private func share(_ key: String, _ path: String?, _ open: String) -> some View {
        if let path, !path.isEmpty {
            LabeledContent(O(key)) {
                HStack {
                    Text(path).textSelection(.enabled)
                    if let url = Format.shareURL(path) {
                        Button(O(open), systemImage: "folder") { NSWorkspace.shared.open(url) }.labelStyle(.iconOnly).buttonStyle(.borderless).help(O(open))
                    }
                }
            }
        }
    }
}

// MARK: Jobs

struct JobsPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []

    private var columns: [Column<Job>] {
        [.date("created", J("colCreated.HeaderText")) { $0.createdUtc },
         Column("type", J("colType.HeaderText")) { valueText("JobType", $0.type) },
         Column("description", J("colDescription.HeaderText"), width: 280) { $0.summary },
         Column("status", J("colStatus.HeaderText"), width: 90, tone: { tone(of: $0) }) { valueText("JobStatus", $0.status) },
         Column("progress", J("colProgress.HeaderText"), by: { $0.progress }) { $0.progressText },
         Column("by", J("colRequestedBy.HeaderText")) { $0.requestedBy },
         .date("completed", J("colCompleted.HeaderText")) { $0.completedUtc }]
    }

    var body: some View {
        PageContent(model: model, title: Page.jobs.title) { try await $0.jobs() } content: { jobs in
            ItemTable(model: model, name: "jobs", items: jobs, columns: columns, emptyText: tr("JobsPage", "gridJobs.EmptyText"), selection: $selection, actions: { model.actions(for: $0, of: jobs) })
        }
    }
}

// MARK: Multicast

struct MulticastPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []
    @State private var clientSelection: Set<ItemID> = []

    private var columns: [Column<Transmission>] {
        [Column("name", M("colName.HeaderText"), width: 160) { $0.name },
         Column("image", M("colImage.HeaderText"), width: 150) { $0.imageName ?? tr("MulticastPage", "UnknownImage.Label") },
         Column("type", M("colType.HeaderText"), width: 100) { valueText("MulticastType", $0.type) },
         Column("state", M("colState.HeaderText"), width: 80, tone: { $0.lastError?.isEmpty == false ? .bad : $0.state == "Active" ? .good : $0.state == "Waiting" ? .warning : nil }) {
             valueText("MulticastState", $0.state)
         },
         Column("criteria", M("colCriteria.HeaderText"), width: 130) { item in
             let clients = item.startClientThreshold.map { tr("MulticastPage", "Clients.Label", $0.formatted()) }
             let time = item.startTimeUtc.map { Format.date($0) }
             if let clients, let time { return tr("MulticastPage", "Or.Label", clients, time) }
             return clients ?? time
         },
         .number("clients", M("colClients.HeaderText")) { $0.connectedClients },
         Column("session", M("colSession.HeaderText"), width: 150, mono: true) { item in
             guard let streams = item.session?.streams, let first = streams.first else {
                 return item.state == "Active" && item.lastError?.isEmpty != false ? tr("MulticastPage", "Preparing.Message") : ""
             }
             return "\(first.address ?? ""):\(first.port ?? 0)" + (streams.count > 1 ? " +\(streams.count - 1)" : "")
         },
         .date("activated", M("colActivated.HeaderText")) { $0.activatedUtc },
         Column("error", M("colError.HeaderText"), width: 160, tone: { _ in .bad }) { $0.lastError }]
    }

    private var clientColumns: [Column<MulticastClient>] {
        [Column("mac", M("colClientMac.HeaderText"), width: 150, mono: true) { $0.macAddress },
         Column("ip", "IP") { $0.ipAddress },
         Column("computer", M("colComputer.HeaderText"), width: 140) { $0.computerName },
         Column("percent", M("colPercent.HeaderText"), trailing: true, by: { $0.percentComplete }) { "\(Int($0.percentComplete ?? 0))%" },
         .number("stream", M("colStream.HeaderText")) { $0.stream },
         .date("joined", M("colJoined.HeaderText")) { $0.joinedUtc },
         .date("left", M("colLeft.HeaderText")) { $0.leftUtc },
         Column("reason", M("colReason.HeaderText"), width: 160, tone: { _ in .bad }) { $0.disconnectReason }]
    }

    var body: some View {
        let chosen = selection.count == 1 ? selection.first : nil
        PageContent(model: model, title: Page.multicast.title, query: chosen) { session in
            var list = try await session.transmissions()
            // The list does not always carry the clients.
            if let at = list.firstIndex(where: { $0.id == chosen }) { list[at] = try await session.transmission(list[at].id) }
            return list
        } content: { list in
            let one = list.first { $0.id == chosen }
            VSplitView {
                ItemTable(model: model, name: "multicast", items: list, columns: columns, emptyText: tr("MulticastPage", "gridTransmissions.EmptyText"), selection: $selection, isMain: false, actions: { model.actions(for: $0, clients: chosenClients(one)) })
                    .frame(minHeight: 140)
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(one.map { tr("MulticastPage", "Clients2.Label", $0.name ?? "") }
                             ?? (selection.count > 1 ? tr("MulticastPage", "SelectSingleTransmissionSeeClients.Message") : M("lblClients.Text"))).font(.headline)
                        if let one { Text(detail(one)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                    .padding(12)
                    ItemTable(model: model, name: "multicastClients", items: one?.clients ?? [], columns: clientColumns,
                              emptyText: one == nil ? tr("MulticastPage", "gridClients.EmptyText") : "—", selection: $clientSelection, isMain: false, label: M("lblClients.Text"))
                }
                .frame(minHeight: 160)
            }
            .pageActions(model.actions(for: list.filter { selection.contains($0.id) }, clients: chosenClients(one)))
        }
    }

    private func chosenClients(_ item: Transmission?) -> [MulticastClient] { (item?.clients ?? []).filter { clientSelection.contains($0.id) } }

    private func detail(_ item: Transmission) -> String {
        if let error = item.lastError, !error.isEmpty { return tr("MulticastPage", "SenderErrorStartRetries.Message", error) }
        guard let session = item.session else {
            return tr("MulticastPage", item.state == "Active" ? "ExportingImageMulticastSessionStarts.Message" : "NoSessionTransmissionNotSending.Message")
        }
        let streams = (session.streams ?? []).map { stream in
            let rate = Int(stream.rateKBps ?? 0)
            return tr("MulticastPage", "At.Label", String(stream.index ?? 0), stream.address ?? "", String(stream.port ?? 0),
                      rate <= 0 ? tr("MulticastPage", "Unlimited.Label") : tr("MulticastPage", "KBps.Label", rate.formatted()))
        }
        return tr("MulticastPage", "SessionBlocksBytesSHA256.Message", session.sessionId?.description ?? "", Format.bytes(session.fileLength), Format.number(session.totalBlocks),
                  Format.number(session.blockSize), session.sha256 ?? "", streams.joined(separator: "; "), tr("MulticastPage", session.fallbackToUnicast == true ? "On.Label" : "Off.Label"))
    }
}
