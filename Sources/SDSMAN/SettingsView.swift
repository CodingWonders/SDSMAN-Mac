// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

struct SettingsView: View {
    @AppStorage(Preferences.Key.colorMode) private var colorMode = Preferences.ColorMode.system
    @AppStorage(Preferences.Key.idleLockMinutes) private var minutes = Preferences.standardIdleLockMinutes

    var body: some View {
        Form {
            Picker(trLabel("MainForm", "ColorModeToolStripMenuItem.Text"), selection: $colorMode) {
                ForEach(Preferences.ColorMode.allCases, id: \.self) { Text($0.title) }
            }
            Picker(tr("Mac", "IdleLock.Label"), selection: $minutes) {
                ForEach([1, 5, 10, 15, 30, 60], id: \.self) { Text(Duration.seconds($0 * 60).formatted(.units(allowed: [.minutes], width: .wide))).tag($0) }
                Divider()
                Text(tr("ComputerPropertiesDialog", "Never.Label")).tag(0)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
