// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SDSCore
import SwiftUI

/// Something that a page can do with what is selected. The toolbar, the context menu and the Actions menu all show it.
struct PageAction: Identifiable {
    let id: String
    var title: String
    var symbol: String
    var shortcut: KeyboardShortcut?
    var isEnabled = true
    var isDestructive = false
    /// Only the common ones; the toolbar stays short.
    var isInToolbar = false
    /// It belongs to the page, not to the selection, so a context menu of an item leaves it out.
    var isForPage = false
    let run: @MainActor () -> Void
}

extension [PageAction] {
    /// Separators around what belongs together: the page, the selection, and what destroys.
    var sections: [[PageAction]] {
        [filter(\.isForPage), filter { !$0.isForPage && !$0.isDestructive }, filter { !$0.isForPage && $0.isDestructive }].filter { !$0.isEmpty }
    }
}

struct ActionButtons: View {
    let actions: [PageAction]
    var hasShortcuts = false

    var body: some View {
        ForEach(actions.sections, id: \.first?.id) { section in
            ForEach(section) { action in
                Button(role: action.isDestructive ? .destructive : nil) { if hasShortcuts, action.shortcut == .delete { unlessTyping(action.run) } else { action.run() } } label: { Label(action.title, systemImage: action.symbol) }
                    .keyboardShortcut(hasShortcuts ? action.shortcut : nil)
                    .disabled(!action.isEnabled)
            }
            Divider()
        }
    }
}

// Written out, because the macro for this comes only with Xcode.
private struct PageActionsKey: FocusedValueKey { typealias Value = [PageAction] }
extension FocusedValues {
    var pageActions: [PageAction]? {
        get { self[PageActionsKey.self] }
        set { self[PageActionsKey.self] = newValue }
    }
}

struct ActionMenu: Commands {
    let model: AppModel
    @FocusedValue(\.pageActions) private var actions

    var body: some Commands {
        CommandMenu(trLabel("ActionSidebar", "Actions.Label")) {
            // Nothing starts behind a sheet or a question.
            ActionButtons(actions: actions ?? [], hasShortcuts: true).disabled(model.isAsking || !model.isOpen)
        }
    }
}

struct ActionToolbar: ToolbarContent {
    let actions: [PageAction]

    var body: some ToolbarContent {
        ToolbarItemGroup {
            ForEach(actions.filter(\.isInToolbar)) { action in
                Button(action.title, systemImage: action.symbol, action: action.run)
                    .help(action.title)
                    .disabled(!action.isEnabled)
            }
        }
    }
}

extension KeyboardShortcut {
    static let new = KeyboardShortcut("n")
    static let details = KeyboardShortcut("i")
    static let edit = KeyboardShortcut("e")
    static let delete = KeyboardShortcut(.delete)
    static let toggle = KeyboardShortcut("e", modifiers: [.option, .command])
}

/// ⌘⌫ deletes to the start of the line while something is typed, for example in the search field.
@MainActor func unlessTyping(_ work: () -> Void) {
    if NSApp.currentEvent?.type == .keyDown, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable { editor.deleteToBeginningOfLine(nil) } else { work() }
}

/// Title of something that asks for more first.
func ellipsis(_ title: String) -> String { (title.hasSuffix("...") ? String(title.dropLast(3)) : title.hasSuffix("…") ? String(title.dropLast()) : title) + "…" }
