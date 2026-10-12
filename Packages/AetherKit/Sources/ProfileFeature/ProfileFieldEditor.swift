import AppKit
import SwiftUI

/// Reuses native table cells instead of constructing a SwiftUI input/picker for every field.
struct ProfileFieldEditor: NSViewRepresentable {
    @Binding var fields: [ProfileField]
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.rowHeight = 28; table.intercellSpacing = NSSize(width: 6, height: 2)
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .controlBackgroundColor
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        for (id, title, width) in [("label", "字段", 130.0), ("precision", "精度", 64.0), ("value", "内容（双击编辑）", 400.0), ("delete", "", 28.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width
            column.minWidth = id == "value" ? 100 : width
            if id != "value" { column.maxWidth = width }
            table.addTableColumn(column)
        }
        table.delegate = context.coordinator; table.dataSource = context.coordinator
        context.coordinator.table = table
        let scroll = NSScrollView(); scroll.documentView = table
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.rendered != fields {
            context.coordinator.rendered = fields
            // Keep the active field editor intact while a text edit publishes a new model.
            if let editor = view.window?.firstResponder as? NSTextView, let cell = editor.delegate as? NSTextField, let table = context.coordinator.table, cell.isDescendant(of: table) { return }
            context.coordinator.table?.reloadData()
        }
    }
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
        var parent: ProfileFieldEditor
        var rendered: [ProfileField] = []
        weak var table: NSTableView?
        init(_ parent: ProfileFieldEditor) { self.parent = parent }
        func numberOfRows(in tableView: NSTableView) -> Int { parent.fields.count }
        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard row < parent.fields.count, let id = column?.identifier else { return nil }
            let field = parent.fields[row]
            if id.rawValue == "precision" {
                let popup = (tableView.makeView(withIdentifier: id, owner: self) as? NSPopUpButton) ?? NSPopUpButton(frame: .zero)
                popup.identifier = id; popup.removeAllItems(); popup.addItems(withTitles: ["文本", "年", "月", "日"])
                popup.selectItem(withTitle: field.precision); popup.tag = row; popup.target = self; popup.action = #selector(precisionChanged(_:)); popup.font = .systemFont(ofSize: 12)
                return popup
            }
            if id.rawValue == "delete" {
                let button = (tableView.makeView(withIdentifier: id, owner: self) as? NSButton) ?? NSButton()
                button.identifier = id; button.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "删除字段")
                button.isBordered = false; button.tag = row; button.target = self; button.action = #selector(remove(_:))
                return button
            }
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTextField) ?? NSTextField()
            cell.identifier = id; cell.tag = row; cell.delegate = self
            cell.isEditable = true; cell.isSelectable = true; cell.isBordered = false; cell.drawsBackground = false
            cell.font = .systemFont(ofSize: 13); cell.textColor = id.rawValue == "label" ? .secondaryLabelColor : .labelColor
            cell.cell?.isScrollable = true; cell.cell?.wraps = false; cell.cell?.usesSingleLineMode = true
            cell.stringValue = id.rawValue == "label" ? field.label : field.value
            cell.toolTip = id.rawValue == "label" ? "编辑字段名称" : "双击编辑完整内容"
            return cell
        }
        func controlTextDidChange(_ notification: Notification) {
            guard let cell = notification.object as? NSTextField, cell.tag < parent.fields.count else { return }
            if cell.identifier?.rawValue == "label" { parent.fields[cell.tag].label = cell.stringValue }
            else { parent.fields[cell.tag].value = cell.stringValue }
        }
        func controlTextDidEndEditing(_ notification: Notification) { table?.reloadData() }
        @objc func precisionChanged(_ sender: NSPopUpButton) {
            guard sender.tag < parent.fields.count else { return }
            parent.fields[sender.tag].precision = sender.titleOfSelectedItem ?? "文本"
        }
        @objc func remove(_ sender: NSButton) {
            guard sender.tag < parent.fields.count else { return }
            table?.window?.makeFirstResponder(table)
            parent.fields.remove(at: sender.tag); table?.reloadData()
        }
    }
}
