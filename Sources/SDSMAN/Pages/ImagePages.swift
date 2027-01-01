// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

private func P(_ key: String) -> String { trLabel("ImageGroupsPage", key) }
private func I(_ key: String) -> String { trLabel("ImagesPage", key) }

struct ImageGroupsPage: View {
    let model: AppModel
    @State private var selection: Set<ItemID> = []

    private var columns: [Column<ImageGroup>] {
        [Column("name", P("colName.HeaderText"), width: 160) { $0.name },
         Column("description", P("colDescription.HeaderText"), width: 200) { $0.description },
         .number("images", P("colImages.HeaderText")) { $0.imageCount },
         .bytes("size", "Res.RWM") { $0.resourceFileBytes },
         Column("unc", P("colUncPath.HeaderText"), width: 220, mono: true) { $0.uncPath },
         .date("modified", P("colModified.HeaderText")) { $0.modifiedUtc }]
    }

    var body: some View {
        PageContent(model: model, title: Page.imageGroups.title) { try await $0.imageGroups() } content: { groups in
            ItemTable(model: model, name: "imageGroups", items: groups, columns: columns, emptyText: tr("ImageGroupsPage", "gridGroups.EmptyText"),
                      selection: $selection, openTitle: P("btnShowImages.Text"), open: { model.page = .imageGroup($0.name) }, actions: { model.actions(for: $0) })
                .takesImages(model, group: nil)
        }
    }
}

struct ImagesPage: View {
    let model: AppModel
    let group: String
    @State private var selection: Set<ItemID> = []

    private var columns: [Column<InstallImage>] {
        [Column("name", I("colName.HeaderText"), width: 200) { $0.name },
         Column("file", I("colFile.HeaderText"), width: 130, mono: true) { $0.fileName },
         Column("arch", I("colArch.HeaderText"), width: 60) { $0.architecture },
         Column("version", I("colVersion.HeaderText")) { [$0.version, $0.editionId].compactMap { $0 }.joined(separator: " ") },
         Column("languages", I("colLanguages.HeaderText"), width: 80) { Format.list($0.languages) },
         .bytes("size", I("colSize.HeaderText")) { $0.totalBytes },
         Column("priority", I("colPriority.HeaderText"), trailing: true, by: { $0.priority }) { Format.number($0.priority) },
         Column("state", I("colState.HeaderText"), tone: { $0.status != "Ready" ? .bad : $0.enabled == true ? nil : .warning }) { image in
             Format.list([tr("ImagesPage", image.enabled == true ? "Enabled.Label" : "Disabled.Label"),
                          image.status == "Ready" ? "" : valueText("ImageStatus", image.status),
                          image.hasUnattend == true ? tr("ImagesPage", "Unattend.Label") : ""])
         }]
    }

    var body: some View {
        PageContent(model: model, title: group) { try await $0.images(in: group) } content: { images in
            ItemTable(model: model, name: "images", items: images, columns: columns, emptyText: tr("ImagesPage", "gridImages.EmptyText"), selection: $selection, actions: { model.actions(for: $0, in: group) })
                .takesImages(model, group: group)
        }
    }
}
