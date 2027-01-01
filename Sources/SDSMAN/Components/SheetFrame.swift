// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI
import UniformTypeIdentifiers

/// A dialog: its content, a problem when there is one, and the buttons.
struct SheetFrame<Content: View>: View {
    let title: String
    let button: String
    var isDestructive = false
    var width: CGFloat = 480
    var height: CGFloat?
    /// Only shows something: a button to close it, and none to save.
    var isReadOnly = false
    /// What goes on, for example an upload.
    var fraction: Double?
    /// Runs after Cancel.
    var cancelled: () -> Void = {}
    /// Does the work; the dialog closes when it returns and stays when it throws.
    let accept: @MainActor () async throws -> Void
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).lineLimit(2).padding(.top, 18).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
            content.disabled(work != nil)
            SheetFooter(problem: problem, isBusy: work != nil, fraction: fraction) {
                if isReadOnly {
                    Button(trLabel("TextViewerDialog", "btnClose.Text")) { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button(trLabel("MessageBox", "Cancel.Button"), role: .cancel) {
                        work?.cancel()
                        cancelled()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                if isReadOnly {
                } else if isDestructive { // never by a quick Return
                    Button(button, role: .destructive, action: start).disabled(work != nil)
                } else {
                    Button(button, action: start).keyboardShortcut(.defaultAction).disabled(work != nil)
                }
            }
        }
        .frame(width: width, height: height)
        .interactiveDismissDisabled(work != nil)
        .onExitCommand { if isReadOnly { dismiss() } }
    }

    private func start() {
        problem = nil
        work = Task {
            do {
                try await accept()
                if !Task.isCancelled { dismiss() }
            } catch is CancellationError {
            } catch {
                problem = error.localizedDescription
            }
            work = nil
        }
    }
}

struct SheetFooter<Buttons: View>: View {
    let problem: String?
    let isBusy: Bool
    var status = ""
    let fraction: Double?
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem { ProblemLabel(text: problem).lineLimit(8) }
            HStack {
                if isBusy {
                    if let fraction { ProgressView(value: min(max(fraction, 0), 1)).frame(maxWidth: status.isEmpty ? 180 : 100) } else { ProgressView().controlSize(.small) }
                }
                if isBusy, !status.isEmpty { Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2).monospacedDigit() }
                Spacer()
                buttons
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }
}

extension View {
    /// The form in a dialog. It is as high as its rows need when `scrolls` is false.
    func sheetForm(scrolls: Bool = false) -> some View {
        formStyle(.grouped).scrollBounceBehavior(.basedOnSize).fixedSize(horizontal: false, vertical: !scrolls)
    }
}

/// A choice from a fixed list of values, with their names. A value that this program does not know stays.
struct ValuePicker: View {
    let title: String
    let kind: String
    let values: [String]
    var empty: String?
    @Binding var selection: String

    var body: some View {
        Picker(title, selection: $selection) {
            if let empty { Text(empty).tag("") }
            ForEach(values + (values.contains(selection) || selection.isEmpty ? [] : [selection]), id: \.self) { Text(valueText(kind, $0)).tag($0) }
        }
    }
}

struct ArchitecturePicker: View {
    let title: String
    let any: String
    @Binding var selection: String

    var body: some View { ValuePicker(title: title, kind: "Architecture", values: ["x86", "amd64", "arm64"], empty: any, selection: $selection) }
}

// MARK: Files

/// A file on this computer, chosen or dropped.
struct FileRow: View {
    let title: String
    let text: String
    let types: [String]
    var button = trLabel("SourcePicker", "btnBrowse.Text")
    var remove: (() -> Void)?
    let choose: (URL) -> Void

    @State private var isChoosing = false
    @State private var isTarget = false

    var body: some View {
        LabeledContent {
            HStack {
                if let remove { Button(trLabel("ComputerAddWizard", "btnRemoveFile.Text"), action: remove) }
                Button(button) { isChoosing = true }
            }
        } label: {
            Text(title)
            Text(text).lineLimit(2).truncationMode(.middle)
        }
        .listRowBackground(isTarget ? Color.accentColor.opacity(0.2) : nil)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: types.compactMap { UTType(filenameExtension: $0) }) { if case .success(let file) = $0 { choose(file) } }
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first(where: { types.contains($0.pathExtension.lowercased()) }) else { return false }
            choose(file)
            return true
        } isTargeted: { isTarget = $0 }
    }
}

/// An unattend file: read and checked when it is chosen.
struct UnattendRow: View {
    let title: String
    let empty: String
    @Binding var xml: String?
    /// Of the chosen file. The dialog keeps it, as the row goes away with its tab or step.
    @Binding var name: String
    @State private var problem: String?

    var body: some View {
        FileRow(title: title, text: xml == nil ? empty : name, types: ["xml"], button: trLabel("ComputerAddWizard", "btnSelectFile.Text"),
                remove: xml == nil ? nil : { xml = nil }) { file in
            do {
                xml = try Input.unattend(at: file)
                name = file.path
                problem = nil
            } catch { problem = error.localizedDescription }
        }
        if let problem { ProblemLabel(text: problem) }
    }
}

/// Uploads a file once, and forgets the upload when nothing used it.
@MainActor @Observable
final class Uploader {
    var file: URL?
    var serverPath = ""
    private(set) var fraction: Double?
    @ObservationIgnored private var sent: (file: URL, id: String)?

    func resolve(_ session: Session, takesServerPath: Bool) async throws -> FileSource {
        let path = serverPath.trimmingCharacters(in: .whitespaces)
        if takesServerPath, !path.isEmpty { return .server(path) }
        guard let file else { throw SDSError(tr("SourcePicker", takesServerPath ? "EnterPathServerChooseFile.Message" : "ChooseFileComputer.Message")) }
        if let sent, sent.file == file { return .upload(sent.id) }
        discard(session)
        fraction = 0
        defer { fraction = nil }
        let id = try await session.upload(file) { value in Task { @MainActor in if self.fraction != nil { self.fraction = value } } }
        sent = (file, id)
        return .upload(id)
    }
    /// It belongs to a job now.
    func keep() { sent = nil }
    func discard(_ session: Session) {
        guard let id = sent?.id else { return }
        sent = nil
        Task { await session.discardUpload(id) }
    }
}
