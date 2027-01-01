// SPDX-License-Identifier: GPL-3.0-or-later
import SDSCore
import SwiftUI

/// Creates an image group, or edits one.
struct ImageGroupSheet: View {
    let model: AppModel, session: Session, group: ImageGroup?
    @State private var name: String
    @State private var text: String

    init(model: AppModel, session: Session, group: ImageGroup?) {
        (self.model, self.session, self.group) = (model, session, group)
        _name = State(initialValue: group?.name ?? "")
        _text = State(initialValue: group?.description ?? "")
    }

    var body: some View {
        SheetFrame(title: group.map { tr("ImageGroupEditDialog", "Edit.Label", $0.name) } ?? tr("ImageGroupEditDialog", "Form.Text"),
                   button: group == nil ? trLabel("ImageGroupEditDialog", "btnOk.Text") : trLabel("ImageGroupEditDialog", "Save.Label")) {
            let name = name.trimmingCharacters(in: .whitespaces), text = text.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { throw SDSError(tr("ImageAddWizard", "EnterNameGroup.Message")) }
            if !Input.isFileName(name) { throw SDSError(tr("ImageAddWizard", "GroupFolderServerNameCannot.Message")) }
            if let group {
                try await session.edit(group, name: name, description: text)
                if model.page == .imageGroup(group.name) { model.page = .imageGroup(name) }
            } else {
                try await session.createImageGroup(name, description: text)
            }
            model.notify(group == nil ? tr("ImageGroupsPage", "GroupCreated.Message") : tr("ImageGroupsPage", "GroupSaved.Message"))
            model.refresh()
        } content: {
            Form {
                TextField(group == nil ? trLabel("ImageGroupEditDialog", "lblName.Text") : trLabel("ImageGroupEditDialog", "NameRenamesFolder.Label"), text: $name)
                TextField(trLabel("ImageGroupEditDialog", "lblDescription.Text"), text: $text)
            }
            .sheetForm()
        }
    }
}

/// Asks before deleting, with a switch for what belongs to the items.
struct DeleteSheet<T: Sendable>: View {
    let title: String, text: String, also: String, button: String
    let name: (T) -> String
    let work: @MainActor (T, Bool) async throws -> Void
    let done: () -> Void
    let changed: () -> Void
    @State var items: [T]
    @State private var isOn = false

    var body: some View {
        SheetFrame(title: title, button: button, isDestructive: true) {
            let result = await forEach(items, name: name) { try await work($0, isOn) }
            if result.left.count < items.count { changed() }
            items = result.left // another try only takes these
            try result.check()
            done()
        } content: {
            Form {
                Text(text).fixedSize(horizontal: false, vertical: true)
                Toggle(also, isOn: $isOn)
            }
            .sheetForm()
        }
    }
}

/// Who may do what with an image group.
struct GroupPermissionsSheet: View {
    let model: AppModel, session: Session, group: ImageGroup
    @State private var list: AccessList?

    var body: some View {
        SheetFrame(title: tr("ImageGroupsPage", "Permissions.Label", group.name), button: trLabel("ImageGroupEditDialog", "Save.Label"), width: 620, height: 520) {
            guard let list else { return }
            try await session.set(list, of: group)
            model.notify(tr("SdsPage", "PermissionsSaved.Message"))
        } content: {
            AccessListEditor(list: $list, inherit: trLabel("AclEditorDialog", "chkInheritFromParent.Text"), load: { try await session.accessList(of: group) })
        }
    }
}

struct AccessListEditor: View {
    @Binding var list: AccessList?
    let inherit: String
    var isReadOnly = false
    let load: @MainActor () async throws -> AccessList
    @State private var problem: String?

    var body: some View {
        Form {
            if let list {
                Toggle(inherit, isOn: Binding { list.inheritFromParent == true } set: { self.list?.inheritFromParent = $0 }).disabled(isReadOnly)
                let own = (list.entries ?? []).filter { $0.inherited != true }, others = (list.entries ?? []).filter { $0.inherited == true }
                Section {
                    ForEach(own) { row($0) }
                    Button(trLabel("AclEditorDialog", "btnAddEntry.Text"), systemImage: "plus") { self.list?.entries = (list.entries ?? []) + [.init()] }
                } header: { Text(trLabel("AclEditorDialog", "lblEntries.Text")) }
                .disabled(isReadOnly)
                Section(trLabel("AclEditorDialog", "lblInherited.Text")) {
                    if others.isEmpty { Text(tr("AclEditorDialog", "None.Message")).foregroundStyle(.secondary) }
                    ForEach(others) { entry in
                        LabeledContent(entry.identity) { Text("\(valueText("EntryType", entry.allow ? "Allow" : "Deny")) – \(valueText("Access", entry.access))") }
                    }
                }
            } else if let problem {
                ProblemLabel(text: tr("ImagePropertiesDialog", "PermissionsCouldNotRead.Message", problem))
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .sheetForm(scrolls: true)
        .task {
            guard list == nil else { return }
            do { list = try await load() } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    private func row(_ entry: AccessList.Entry) -> some View {
        HStack {
            TextField(trLabel("AclEditorDialog", "colIdentity.HeaderText"), text: bind(entry, \.identity, ""), prompt: Text(verbatim: "DOMAIN\\name")).labelsHidden()
            ValuePicker(title: trLabel("AclEditorDialog", "colType.HeaderText"), kind: "EntryType", values: ["Allow", "Deny"],
                        selection: Binding { entry.allow ? "Allow" : "Deny" } set: { bind(entry, \.allow, true).wrappedValue = $0 == "Allow" }).labelsHidden().fixedSize()
            ValuePicker(title: trLabel("AclEditorDialog", "colAccess.HeaderText"), kind: "Access", values: ["Read", "Modify", "FullControl"], selection: bind(entry, \.access, "Read")).labelsHidden().fixedSize()
            Button(trLabel("AclEditorDialog", "btnRemoveEntry.Text"), systemImage: "minus.circle") { list?.entries?.removeAll { $0.id == entry.id } }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help(trLabel("AclEditorDialog", "btnRemoveEntry.Text"))
        }
    }

    private func bind<V>(_ entry: AccessList.Entry, _ path: WritableKeyPath<AccessList.Entry, V>, _ other: V) -> Binding<V> {
        Binding { list?.entries?.first { $0.id == entry.id }?[keyPath: path] ?? other } set: { value in
            if let index = list?.entries?.firstIndex(where: { $0.id == entry.id }) { list?.entries?[index][keyPath: path] = value }
        }
    }
}
