import AppKit
import SwiftUI

// MARK: - Lists by keyboard

extension EnvironmentValues {
    /// The row the keyboard is on in the focused list, or nil when that list doesn't have the keyboard.
    @Entry var listCursor: AnyHashable? = nil
    /// Moves the keyboard to a row (and its list), e.g. after a click.
    @Entry var setListCursor: ListCursorSetter? = nil
}

/// Moves a list's keyboard ring. It writes through the list's own state, which never changes identity, so every
/// setter of one list counts as the same and the rows aren't redrawn for a new closure on each update.
struct ListCursorSetter: Equatable {
    let move: (AnyHashable) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// A list that takes the keyboard like a Mac list: ↑ and ↓ move a visible ring from row to row (scrolling it into
/// view), Space toggles the row's check. Rows mark themselves with `listCursorRow(_:)`. Tab reaches the list as it
/// reaches a text field.
private struct KeyboardList<ID: Hashable>: ViewModifier {
    let ids: [ID]
    @Binding var cursor: ID?
    let toggle: ((ID) -> Void)?
    /// What → does to the row, e.g. open a folder.
    let open: ((ID) -> Void)?
    let takesFocusOnAppear: Bool
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .environment(\.listCursor, isFocused ? cursor.map { AnyHashable($0) } : nil)
                .environment(\.setListCursor, ListCursorSetter { id in
                    guard let id = id.base as? ID else { return }
                    cursor = id
                    isFocused = true
                })
                .focusable(interactions: .edit)
                .focusEffectDisabled()
                .focused($isFocused)
                .onKeyPress(.downArrow) { move(by: 1, proxy) }
                .onKeyPress(.upArrow) { move(by: -1, proxy) }
                .onKeyPress(.rightArrow) {
                    guard let open, let cursor, ids.contains(cursor) else { return .ignored }
                    open(cursor)
                    return .handled
                }
                .onKeyPress(.space) {
                    guard let toggle, let cursor, ids.contains(cursor) else { return .ignored }
                    toggle(cursor)
                    return .handled
                }
                .onAppear { if takesFocusOnAppear { isFocused = true } }
        }
    }

    private func move(by step: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !ids.isEmpty else { return .ignored }
        let next: ID
        if let cursor, let index = ids.firstIndex(of: cursor) {
            next = ids[min(max(0, index + step), ids.count - 1)]
        } else {
            next = step > 0 ? ids[0] : ids[ids.count - 1]
        }
        cursor = next
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(next) }
        return .handled
    }
}

/// The ring on the row the keyboard is on: 2 pt, white 0.8, on the row's own rounded shape.
private struct ListCursorRow: ViewModifier {
    let id: AnyHashable
    var cornerRadius: CGFloat = 10
    var inset: CGFloat = 6
    @Environment(\.listCursor) private var cursor
    @Environment(\.setListCursor) private var setCursor

    func body(content: Content) -> some View {
        content
            .overlay {
                if cursor == id {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.brand.opacity(0.8), lineWidth: 2)
                        .padding(.horizontal, inset)
                        .allowsHitTesting(false)
                }
            }
            .simultaneousGesture(TapGesture().onEnded { setCursor?.move(id) })
            .id(id)
    }
}

extension View {
    /// Lets the list take the keyboard; `cursor` is the row it is on, `toggle` what Space does to that row.
    /// A trailing closure is `toggle` (it comes before `open`, which must be named).
    func keyboardList<ID: Hashable>(_ ids: [ID], cursor: Binding<ID?>, takesFocusOnAppear: Bool = false,
                                    toggle: ((ID) -> Void)? = nil, open: ((ID) -> Void)? = nil) -> some View {
        modifier(KeyboardList(ids: ids, cursor: cursor, toggle: toggle, open: open, takesFocusOnAppear: takesFocusOnAppear))
    }

    /// Marks a row of a `keyboardList`, which draws the keyboard ring on it.
    func listCursorRow<ID: Hashable>(_ id: ID, cornerRadius: CGFloat = 10, inset: CGFloat = 6) -> some View {
        modifier(ListCursorRow(id: AnyHashable(id), cornerRadius: cornerRadius, inset: inset))
    }
}

// MARK: - Menu commands

/// "Scan Again" of the screen in front, for the View menu (⌘R).
struct RescanCommand {
    let title: LocalizedStringKey
    let action: () -> Void
}

/// Select All (⌘A) and Deselect All (⌘⇧A) of the list in front, for the Edit menu.
struct SelectionCommands {
    let selectAll: () -> Void
    let deselectAll: () -> Void
}

extension FocusedValues {
    @Entry var rescan: RescanCommand?
    @Entry var listSelection: SelectionCommands?
}

extension View {
    /// Offers Select All and Deselect All in the Edit menu while this screen is in front.
    func selectionCommands(selectAll: @escaping () -> Void, deselectAll: @escaping () -> Void) -> some View {
        focusedSceneValue(\.listSelection, SelectionCommands(selectAll: selectAll, deselectAll: deselectAll))
    }
}

/// The app's menu commands: the modules (⌘1–⌘8) and Scan Again (⌘R) in View, Select All / Deselect All in Edit.
struct AppCommands: Commands {
    @FocusedValue(\.rescan) private var rescan
    @FocusedValue(\.listSelection) private var selection

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            ForEach(Array(Module.allCases.enumerated()), id: \.element) { index, module in
                Button(module.title) { ModuleRouter.shared.open(module) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            Divider()
            Button(rescan?.title ?? "Scan Again") { rescan?.action() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(rescan == nil)
            Divider()
        }
        // Cut, Copy and Paste go to the text being edited, as before. Select All selects the text in a text field, and
        // otherwise every row of the list in front; Deselect All clears that list.
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
                .keyboardShortcut("x", modifiers: .command)
            Button("Copy") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
                .keyboardShortcut("c", modifiers: .command)
            Button("Paste") { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
                .keyboardShortcut("v", modifiers: .command)
            Divider()
            Button("Select All") {
                if let text = NSApp.keyWindow?.firstResponder as? NSText {
                    text.selectAll(nil)
                } else {
                    selection?.selectAll()
                }
            }
            .keyboardShortcut("a", modifiers: .command)
            Button("Deselect All") { selection?.deselectAll() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(selection == nil)
        }
    }
}
