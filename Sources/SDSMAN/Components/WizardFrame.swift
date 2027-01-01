// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

/// A dialog with steps. `next` checks the shown step and moves on, or throws why not.
struct WizardFrame<Content: View>: View {
    let title: String
    let step: String
    let note: String
    let nextTitle: String
    /// What goes on, and how far it is.
    var status = ""
    var fraction: Double?
    var cancelTitle = trLabel("MessageBox", "Cancel.Button")
    var canCancel = true
    /// Takes the place of Cancel while something runs that cannot just be left.
    var stop: (() -> Void)?
    var canStop = true
    /// Nil when the button is of no use, as on the first step.
    let back: (() -> Void)?
    var canGoOn = true
    let cancelled: () -> Void
    let next: @MainActor () async throws -> Void
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(step).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if !note.isEmpty { Text(note).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.top, .horizontal], 20)
            content
                .disabled(work != nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            SheetFooter(problem: problem, isBusy: work != nil, status: status, fraction: fraction) {
                if let stop {
                    Button(cancelTitle, action: stop).keyboardShortcut(.cancelAction).disabled(!canStop)
                } else if canCancel {
                    Button(cancelTitle, role: .cancel) {
                        work?.cancel()
                        cancelled()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                if let back {
                    Button(tr("ComputerAddWizard", "btnBack.Text").trimmingCharacters(in: CharacterSet(charactersIn: "<> "))) {
                        problem = nil
                        back()
                    }
                    .disabled(work != nil)
                }
                Button(nextTitle) {
                    problem = nil
                    work = Task {
                        do { try await next() } catch is CancellationError {} catch { problem = error.localizedDescription }
                        work = nil
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(work != nil || !canGoOn)
            }
        }
        .frame(width: 600, height: 520)
        .interactiveDismissDisabled()
        .accessibilityLabel(title)
    }
}
