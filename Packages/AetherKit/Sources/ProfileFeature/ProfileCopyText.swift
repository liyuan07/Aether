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
        view.isHorizontallyResizable = false; view.isVerticallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize.height = 1_000_000
        return view
    }
    func updateNSView(_ view: CopyTextView, context: Context) {
        if view.string != value { view.string = value; view.measuredHeights.removeAll() }
        view.didCopy = didCopy; view.toolTip = "单击复制，拖动选择文本"
        view.setAccessibilityLabel(label)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CopyTextView, context: Context) -> CGSize? {
        measuredSize(width: proposal.width ?? 280, view: nsView)
    }
    func measuredSize(width proposed: CGFloat, view nsView: CopyTextView) -> CGSize {
        let width = proposed.isFinite ? max(1, proposed) : 280
        if let height = nsView.measuredHeights[width] { return CGSize(width: width, height: height) }
        // Measurement is read-only: changing the live text container during a SwiftUI
        // layout proposal feeds another layout invalidation back into the hosting view.
        let height = max(20, ceil((nsView.string as NSString).boundingRect(with: NSSize(width: width, height: 1_000_000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: nsView.font ?? NSFont.systemFont(ofSize: 14)]).height) + 2)
        nsView.measuredHeights[width] = height
        return CGSize(width: width, height: height)
    }
    final class CopyTextView: NSTextView {
        var didCopy: (() -> Void)?
        var measuredHeights: [CGFloat: CGFloat] = [:]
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
