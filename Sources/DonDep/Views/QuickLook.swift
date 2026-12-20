import AppKit
import QuickLookUI
import SwiftUI

/// Quick Look for SwiftUI screens through the system preview panel (the one Finder opens with the space bar).
///
/// The panel looks for its controller along the key window's responder chain, so an invisible `QuickLookAnchor` view
/// becomes first responder while it shows; it also closes the panel again on the space bar.
@MainActor
final class QuickLook: NSObject {
    static let shared = QuickLook()

    private var items: [URL] = []
    private var index = 0
    fileprivate weak var anchor: QuickLookAnchorView?

    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    /// Shows `items` starting at `index`, or closes the panel when it is already open.
    func toggle(_ items: [URL], at index: Int = 0) {
        if isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        show(items, at: index)
    }

    func show(_ items: [URL], at index: Int = 0) {
        guard !items.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.items = items
        self.index = min(max(0, index), items.count - 1)
        if let anchor, let window = anchor.window { window.makeFirstResponder(anchor) }
        if panel.isVisible {
            panel.reloadData()
            panel.currentPreviewItemIndex = self.index
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    fileprivate func begin(_ panel: QLPreviewPanel) {
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = index
    }

    fileprivate func end(_ panel: QLPreviewPanel) {
        panel.dataSource = nil
    }
}

extension QuickLook: @preconcurrency QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items.indices.contains(index) ? items[index] as NSURL : nil
    }
}

/// The responder that controls the preview panel; put it behind the content that offers Quick Look.
/// `onSpace` runs when the space bar is pressed while the anchor has the keyboard, which it takes when the panel opens.
struct QuickLookAnchor: NSViewRepresentable {
    var onSpace: () -> Void

    func makeNSView(context: Context) -> QuickLookAnchorView {
        let view = QuickLookAnchorView()
        view.onSpace = onSpace
        QuickLook.shared.anchor = view
        return view
    }

    func updateNSView(_ view: QuickLookAnchorView, context: Context) {
        view.onSpace = onSpace
        QuickLook.shared.anchor = view
    }
}

final class QuickLookAnchorView: NSView {
    var onSpace: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLook.shared.begin(panel) }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLook.shared.end(panel) }
    }

    override func keyDown(with event: NSEvent) {
        // Space opens and closes the panel, as in Finder; everything else goes on up the chain.
        if event.charactersIgnoringModifiers == " ", let onSpace {
            onSpace()
        } else {
            super.keyDown(with: event)
        }
    }
}
