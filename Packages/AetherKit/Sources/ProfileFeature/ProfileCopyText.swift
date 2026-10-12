import AppKit
import SwiftUI
import SharedSupport

/// NSTextView handles selection first; a plain click copies, while a drag remains a selection.
struct ProfileCopyText: NSViewRepresentable {
    let value: String
    let label: String
    let didCopy: () -> Void
    func makeNSView(context: Context) -> CopyTextView {
        let view = CopyTextView(frame: .zero)
        view.isEditable = false; view.isSelectable = true; view.drawsBackground = false
        view.isRichText = false; view.font = .systemFont(ofSize: 14); view.textColor = .labelColor
        view.textContainerInset = .zero; view.textContainer?.lineFragmentPadding = 0
        view.isHorizontallyResizable = false; view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = false
        return view
    }
    func updateNSView(_ view: CopyTextView, context: Context) {
        if view.string != value { view.string = value }
        view.didCopy = didCopy; view.toolTip = "单击复制，拖动选择文本"
        view.setAccessibilityLabel(label)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CopyTextView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? 280)
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: max(20, ceil(layout.usedRect(for: container).height)))
    }
    final class CopyTextView: NSTextView {
        var didCopy: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            let start = NSEvent.mouseLocation
            super.mouseDown(with: event)
            let end = NSEvent.mouseLocation
            if event.clickCount == 1 && selectedRange().length == 0 && hypot(end.x-start.x, end.y-start.y) < 4 {
                copyValue(string)
            }
        }
        override func copy(_ sender: Any?) {
            let range = selectedRange()
            if range.length > 0 { copyValue((string as NSString).substring(with: range)) }
        }
        private func copyValue(_ value: String) {
            let board = AppEnvironment.clipboardPasteboard
            board.clearContents(); board.setString(value, forType: .string)
            didCopy?()
        }
    }
}
