// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func A(_ key: String) -> String { trLabel("AboutDialog", key) }

struct AboutView: View {
    static let id = "about"
    private static let links = [("btnGitHub.AccessibleName", "GitHub", "https://github.com/CodingWonders/SDSMAN"), ("btnWebsite.AccessibleName", "CodingWonders", "https://codingwonders.github.io"),
                                ("btnForum.AccessibleName", "My Digital Life", "https://forums.mydigitallife.net/threads/discussion-dismtools.87263/"), ("btnDiscord.AccessibleName", "Discord", "https://discord.gg/5TxEmKXNwu")]
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    /// From the file: macOS may give the icon of a running program in grey.
    private static let icon = Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage ?? NSImage()

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: Self.icon).resizable().frame(width: 112, height: 112).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("\(tr("AboutDialog", "lblName.Text")) \(tr("AboutDialog", "lblNameEnd.Text"))").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(tr("AboutDialog", "Version.Label", Self.version)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(tr("LinuxShell", "About.Message"))
            VStack(alignment: .leading, spacing: 14) {
                section("lnkCredits.Text", tr("LinuxShell", "Credits.Message"))
                section("lnkLicenses.Text", tr("LinuxShell", "Licenses.Message"))
            }
            .font(.callout)
            HStack(spacing: 18) {
                ForEach(Self.links, id: \.0) { key, title, address in
                    if let url = URL(string: address) { Link(title, destination: url).help(tr("AboutDialog", key)).accessibilityLabel(tr("AboutDialog", key)) }
                }
            }
            Text(verbatim: "© 2027 CodingWonders Software").font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(width: 460)
        .fixedSize()
    }

    /// The titles are in capitals in the language files.
    private func section(_ key: String, _ text: String) -> some View {
        let title = A(key).lowercased(with: .current)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title.prefix(1).uppercased() + title.dropFirst()).font(.headline).accessibilityAddTraits(.isHeader)
            Text(text.replacing("\n\n", with: "\n")).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Takes the place of the panel of macOS, which has no room for the links.
struct AboutButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View { Button(tr("Mac", "About.Label")) { openWindow(id: AboutView.id) } }
}
