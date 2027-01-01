// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func M(_ key: String) -> String { trLabel("MulticastCreateDialog", key) }
private func J(_ key: String) -> String { trLabel("JobPropertiesDialog", key) }

struct TransmissionSheet: View {
    let model: AppModel, session: Session, images: [InstallImage]
    @State private var name: String
    @State private var image: ItemID
    @State private var isScheduled = false
    @State private var clients = 0
    @State private var hasTime = false
    @State private var time = Date.now.addingTimeInterval(3600)

    init(model: AppModel, session: Session, images: [InstallImage]) {
        (self.model, self.session, self.images) = (model, session, images)
        _name = State(initialValue: images[0].name)
        _image = State(initialValue: images[0].id)
    }

    var body: some View {
        SheetFrame(title: M("Form.Text"), button: M("btnOk.Text"), width: 520) {
            try await session.createTransmission(name: name, image: image, isScheduled: isScheduled, clients: clients, start: hasTime ? time : nil)
            model.notify(tr("SdsPage", "TransmissionCreated.Message"))
            model.refresh()
        } content: {
            Form {
                TextField(M("lblTransmissionName.Text"), text: $name)
                Picker(M("lblInstallImage.Text"), selection: $image) {
                    ForEach(images) { Text("\($0.groupName ?? "") / \($0.name) (\($0.architecture ?? ""))").tag($0.id) }
                }
                Picker(M("lblTransmissionType.Text"), selection: $isScheduled) {
                    Text(M("WhenFirstClientAsksImage.Message")).tag(false)
                    Text(M("NumberClientsTimeScheduledCast.Message")).tag(true)
                }
                if isScheduled {
                    TextField(M("lblStartClientThreshold.Text"), value: Binding { clients } set: { clients = min(max($0, 0), 100_000) }, format: .number)
                    Toggle(M("lblStartTime.Text"), isOn: $hasTime)
                    if hasTime { DatePicker(M("lblStartTime.Text"), selection: $time).labelsHidden() }
                }
            }
            .sheetForm()
            .onChange(of: image) { old, new in // a name that the user typed stays
                if name == images.first(where: { $0.id == old })?.name { name = images.first { $0.id == new }?.name ?? "" }
            }
        }
    }
}

/// Everything about a job, with the others of the list one click away.
struct JobSheet: View {
    let jobs: [Job]
    @State var index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let job = jobs[index]
        VStack(spacing: 0) {
            Text(jobs.count == 1 ? tr("JobPropertiesDialog", "Properties2.Label", valueText("JobType", job.type))
                 : tr("JobPropertiesDialog", "Properties.Label", valueText("JobType", job.type), (index + 1).formatted(), jobs.count.formatted()))
                .font(.headline).padding(.top, 18).accessibilityAddTraits(.isHeader)
            DialogTabs {
                DialogTab(J("tpGeneral.Text")) {
                    Form {
                        InfoRow(J("lblType.Text"), valueText("JobType", job.type))
                        InfoRow(J("lblDescription.Text"), job.description)
                        InfoRow(J("lblStatus.Text"), valueText("JobStatus", job.status) + (job.isFinished ? "" : " \(job.progressText)"))
                        InfoRow(job.status == "Failed" ? J("Stopped.Label") : J("lblStage.Text"), job.stage)
                        InfoRow(J("lblRequestedBy.Text"), job.requestedBy)
                        InfoRow(J("lblCreated.Text"), Format.date(job.createdUtc))
                        InfoRow(J("lblStarted.Text"), job.startedUtc.map { Format.date($0) } ?? J("NotStarted.Label"))
                        InfoRow(J("lblCompleted.Text"), job.completedUtc.map { Format.date($0) } ?? J("NotYet.Label"))
                        InfoRow(J("lblDuration.Text"), duration(job))
                        InfoRow(J("lblJobId.Text"), job.id.description)
                        if let error = job.error, !error.isEmpty { ProblemLabel(text: error) }
                    }
                    .sheetForm(scrolls: true)
                }
                DialogTab(J("tpResult.Text")) {
                    ScrollView {
                        Text(job.status == "Failed" ? J("JobFailedHasNoResult.Message") : !job.isFinished ? J("ResultAppearsWhenJobEnds.Message")
                             : job.resultText.isEmpty ? J("JobReportedNoResult.Message") : job.resultText)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    }
                }
                DialogTab(allSettingsTitle()) { AllSettings(job) }
            }
            HStack {
                Button(trLabel("LinuxShell", "Previous.Label"), systemImage: "chevron.backward") { index -= 1 }.disabled(index == 0)
                Button(trLabel("LinuxShell", "Next.Label"), systemImage: "chevron.forward") { index += 1 }.disabled(index == jobs.count - 1)
                Spacer()
                Button(J("btnClose.Text")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 560, height: 520)
        .onExitCommand { dismiss() }
    }

    private func duration(_ job: Job) -> String {
        guard let start = job.startedUtc, let end = job.completedUtc else { return "" }
        let seconds = Int(end.timeIntervalSince(start))
        if seconds < 1 { return J("LessThanSecond.Label") }
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}

/// A longer text, such as a report.
struct TextSheet: View {
    let title: String, text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                .background(.background.secondary, in: .rect(cornerRadius: 8))
            HStack {
                Button(trLabel("TextViewerDialog", "btnCopy.Text")) {
                    copyText(text)
                }
                Spacer()
                Button(trLabel("TextViewerDialog", "btnClose.Text")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
        .onExitCommand { dismiss() }
    }
}
