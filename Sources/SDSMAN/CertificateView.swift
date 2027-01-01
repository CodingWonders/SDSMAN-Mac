// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

struct CertificateQuestion: Identifiable {
    let certificate: ServerCertificate
    let endpoint: Endpoint
    var id: String { certificate.id }
}

/// Asks whether to trust the certificate of a server that macOS does not trust.
struct CertificateView: View {
    let question: CertificateQuestion
    let answer: (Bool) -> Void

    var body: some View {
        let text = question.certificate.question(host: question.endpoint.host)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("MainForm", "UntrustedCertificate.Label")).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(text.intro)
                }
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(text.details, id: \.label) { row in
                    GridRow {
                        Text(row.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(row.value.replacing(" · ", with: "\n")).textSelection(.enabled)
                    }
                }
            }
            Text(text.remark).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(tr("LinuxSignIn", "Trust.Label")) { answer(true) }
                // Trusting a server is not for a quick Return.
                Button(trLabel("MessageBox", "Cancel.Button"), role: .cancel) { answer(false) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 520)
        .onExitCommand { answer(false) }
    }
}
