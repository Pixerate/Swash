//
//  InteractiveTableView.swift
//  Swash
//
//  Created by Jack James on 31/07/2026.
//

import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PixerateMarkdown

extension Notification.Name {
    static let applyCellFormatting = Notification.Name("applyCellFormatting")
    static let tableCellSelectionDidChange = Notification.Name("tableCellSelectionDidChange")
}

/// Point size of table cell text. The table sets it for its cells from `InteractiveTableView`'s
/// `fontSize`, which the editors and preview take from `EditorTypography.tableFontSize` (#83).
private struct TableFontSizeKey: EnvironmentKey {
    static let defaultValue: CGFloat = CellTextField.defaultFontSize
}

extension EnvironmentValues {
    var tableFontSize: CGFloat {
        get { self[TableFontSizeKey.self] }
        set { self[TableFontSizeKey.self] = newValue }
    }
}

struct InteractiveTableView: View {
    let initialData: MarkdownTableData
    let flavor: MarkdownFlavor
    var isEditable: Bool = true
    /// Whether the table keeps room for its editing controls (the column menus and the Add Row /
    /// Add Column footer) when it isn't editable. The editors' tables do, so a document moving from
    /// reading into writing doesn't resize them (READING_AND_WRITING_PLAN.md section 3); the
    /// preview's read-only tables don't.
    var reservesEditingSpace: Bool = true
    var onChange: ((MarkdownTableData) -> Void)? = nil
    /// Called when a cell starts editing, so the editor can end its own selection.
    var onBeginEditing: (() -> Void)? = nil
    /// Asked when a cell is tapped while the table isn't editable (a document being read): returns
    /// whether the document entered writing, in which case the cell starts editing. Nil keeps the
    /// table read-only (READING_AND_WRITING_PLAN.md section 1.2).
    var onRequestEditing: (() -> Bool)? = nil
    /// Cell text size; follows Settings › Text Size (`EditorTypography.tableFontSize`).
    var fontSize: CGFloat = CellTextField.defaultFontSize
    /// Width the table has to fit in (the Mac editor's text container). When the columns' natural
    /// widths add up to more, the widest columns narrow and their cells wrap (`fittedColumnWidths`).
    /// Nil keeps every column at its natural width, scrolling sideways when that's too wide.
    var availableWidth: CGFloat? = nil
    /// Called when the table's partial cell selection changes.
    var onSelectionChange: ((Set<CellIndex>) -> Void)? = nil

    @State private var headers: [String]
    @State private var alignments: [TableAlignment]
    @State private var rows: [[String]]
    
    @State private var editingCell: CellIndex? = nil
    @State private var selectedCells: Set<CellIndex> = []
    @State private var selectionAnchor: CellIndex? = nil
    @State private var tableID = UUID()
    @State private var isHovered: Bool = false
    @State private var hoveredColumn: Int? = nil
    @State private var hoveredRow: Int? = nil

    struct CellIndex: Hashable {
        let row: Int // -1 for header, 0...N for rows
        let col: Int
    }

    init(tableData: MarkdownTableData, flavor: MarkdownFlavor, isEditable: Bool = true, reservesEditingSpace: Bool? = nil,
         fontSize: CGFloat = CellTextField.defaultFontSize, availableWidth: CGFloat? = nil,
         onChange: ((MarkdownTableData) -> Void)? = nil, onBeginEditing: (() -> Void)? = nil,
         onRequestEditing: (() -> Bool)? = nil, onSelectionChange: ((Set<CellIndex>) -> Void)? = nil) {
        self.initialData = tableData
        self.flavor = flavor
        self.isEditable = isEditable
        self.reservesEditingSpace = reservesEditingSpace ?? isEditable
        self.fontSize = fontSize
        self.availableWidth = availableWidth
        self.onChange = onChange
        self.onBeginEditing = onBeginEditing
        self.onRequestEditing = onRequestEditing
        self.onSelectionChange = onSelectionChange
        
        _headers = State(initialValue: tableData.headers)
        _alignments = State(initialValue: tableData.alignments)
        _rows = State(initialValue: tableData.rows)
    }

    var body: some View {
        let widths = columnWidths
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: true) {
                // Main Table Container
                VStack(spacing: 0) {
                    // Header Row
                    headerView(widths: widths)
                    
                    Divider()
                        .background(Color.secondary.opacity(0.3))

                    // Data Rows
                    ForEach(0..<rows.count, id: \.self) { rowIndex in
                        rowView(for: rowIndex, widths: widths)
                        
                        if rowIndex < rows.count - 1 {
                            Divider()
                                .background(Color.secondary.opacity(0.15))
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .cornerRadius(6)
            }

            // Table Controls Footer (visible while a cell is being edited; laid out whenever the
            // table keeps room for editing, so it doesn't resize as editing becomes possible)
            if reservesEditingSpace {
                let isFocused = isEditable && editingCell != nil
                HStack(spacing: 12) {
                    Button(action: { addRow() }) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("Add Row")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.08))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Button(action: { addColumn() }) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("Add Column")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.08))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    
                    Spacer()
                }
                .opacity(isFocused ? 1.0 : 0.0)
                .allowsHitTesting(isFocused)
                .animation(.easeInOut(duration: 0.15), value: isFocused)
                .padding(.top, 2)
            }
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .onChange(of: initialData) { _, newData in
            headers = newData.headers
            alignments = newData.alignments
            rows = newData.rows
            let valid = selectedCells.filter { isValidCell($0, headers: newData.headers, rows: newData.rows) }
            if valid != selectedCells {
                setSelection(valid, anchor: selectionAnchor.flatMap { isValidCell($0, headers: newData.headers, rows: newData.rows) ? $0 : nil })
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tableCellSelectionDidChange)) { notification in
            if let sourceID = notification.userInfo?["tableID"] as? UUID, sourceID == tableID {
                return
            }
            if !selectedCells.isEmpty {
                setSelection([], anchor: nil)
            }
        }
        .environment(\.tableFontSize, fontSize)
    }

    // MARK: - Column Sizing
    /// Narrowest a column gets when the table is fitted to `availableWidth`.
    static let minimumFittedColumnWidth: CGFloat = 80
    /// Widest a column's longest word keeps it when the table is fitted (a long URL still wraps).
    static let maximumWordColumnWidth: CGFloat = 200

    private var columnWidths: [CGFloat] {
        let (natural, words) = measuredColumns
        // Each column but the last is followed by a 1 pt divider
        let dividers = CGFloat(max(0, headers.count - 1))
        return Self.fittedColumnWidths(natural, available: availableWidth.map { $0 - dividers },
                                       wordWidths: words, minimum: Self.minimumFittedColumnWidth)
    }

    /// Column widths that fit in `available`: when the natural widths add up to more, the widest
    /// columns narrow first, to a common width, and columns narrower than that keep their width.
    /// A column keeps room for its longest word (`wordWidths`) while that fits, so words don't
    /// break; past that, none goes below `minimum`, and when even that doesn't fit, the table
    /// scrolls sideways.
    static func fittedColumnWidths(_ natural: [CGFloat], available: CGFloat?, wordWidths: [CGFloat] = [],
                                   minimum: CGFloat) -> [CGFloat] {
        guard let available, natural.reduce(0, +) > available else { return natural }
        let flatFloors = natural.map { min($0, minimum) }
        let wordFloors = natural.indices.map { i in
            min(natural[i], max(minimum, min(i < wordWidths.count ? wordWidths[i] : 0, maximumWordColumnWidth)))
        }
        guard let floors = [wordFloors, flatFloors].first(where: { $0.reduce(0, +) < available }) else {
            return flatFloors
        }
        func total(cappedAt cap: CGFloat) -> CGFloat {
            natural.indices.reduce(0) { $0 + min(natural[$1], max(cap, floors[$1])) }
        }
        // The widest cap that fits, in whole points
        var low: CGFloat = 0, high = natural.max() ?? 0
        while high - low > 0.5 {
            let mid = (low + high) / 2
            if total(cappedAt: mid) <= available { low = mid } else { high = mid }
        }
        let cap = total(cappedAt: floor(high)) <= available ? floor(high) : floor(low)
        return natural.indices.map { min(natural[$0], max(cap, floors[$0])) }
    }

    /// Each column's natural width (its widest cell on one line) and the width its longest word
    /// needs, both with the cell's padding.
    private var measuredColumns: (natural: [CGFloat], words: [CGFloat]) {
        let headerFont = PlatformFont.systemFont(ofSize: fontSize, weight: .bold)
        let rowFont = PlatformFont.systemFont(ofSize: fontSize, weight: .regular)
        let cellPadding: CGFloat = 24 // 12 pt leading + 12 pt trailing
        let menuWidth: CGFloat = reservesEditingSpace ? 18 : 0 // 14 pt menu button + 4 pt spacing
        let minColWidth: CGFloat = 110

        func width(_ text: String, _ font: PlatformFont) -> CGFloat {
            ceil((text as NSString).size(withAttributes: [.font: font]).width)
        }
        /// The longest word as shown: link targets and emphasis markers take no room.
        func longestWord(_ text: String, _ font: PlatformFont) -> CGFloat {
            let shown = text.replacingOccurrences(of: "\\]\\([^)]*\\)", with: "", options: .regularExpression)
                .replacingOccurrences(of: "[*_`\\[\\]~]", with: "", options: .regularExpression)
            return shown.split(whereSeparator: \.isWhitespace).reduce(0) { max($0, width(String($1), font)) }
        }

        var natural: [CGFloat] = [], words: [CGFloat] = []
        for colIndex in 0..<headers.count {
            let headerText = headers[colIndex]
            var maxContentWidth = width(headerText, headerFont) + menuWidth
            var maxWordWidth = longestWord(headerText, headerFont) + menuWidth
            for row in rows where colIndex < row.count && !row[colIndex].isEmpty {
                maxContentWidth = max(maxContentWidth, width(row[colIndex], rowFont))
                maxWordWidth = max(maxWordWidth, longestWord(row[colIndex], rowFont))
            }
            natural.append(max(minColWidth, maxContentWidth + cellPadding))
            words.append(maxWordWidth + cellPadding)
        }
        return (natural, words)
    }

    // MARK: - Header View
    private func headerView(widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<headers.count, id: \.self) { colIndex in
                let alignment = colIndex < alignments.count ? alignments[colIndex] : .defaultAlignment
                let colWidth = colIndex < widths.count ? widths[colIndex] : 110
                let headerIndex = CellIndex(row: -1, col: colIndex)
                let isSelected = selectedCells.contains(headerIndex)
                
                // Top-aligned, so the menu stays on the first line of a wrapped header
                HStack(alignment: .top, spacing: 4) {
                    cellContent(text: headers[colIndex], index: headerIndex, isHeader: true)
                    
                    if reservesEditingSpace {
                        let showsMenu = isEditable && (hoveredColumn == colIndex || editingCell?.col == colIndex)
                        Menu {
                            Button("Select Row") { selectRow(-1) }
                            Button("Select Column") { selectColumn(colIndex) }
                            Button("Copy") { copySelectionOrCell(headerIndex) }
                            Divider()
                            Button("Align Left") { setAlignment(.left, for: colIndex) }
                            Button("Align Center") { setAlignment(.center, for: colIndex) }
                            Button("Align Right") { setAlignment(.right, for: colIndex) }
                            Divider()
                            Button("Insert Column Left") { insertColumn(at: colIndex) }
                            Button("Insert Column Right") { insertColumn(at: colIndex + 1) }
                            if headers.count > 1 {
                                Divider()
                                Button("Delete Column", role: .destructive) { deleteColumn(at: colIndex) }
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        #if os(macOS)
                        .menuStyle(.borderlessButton)
                        #endif
                        .menuIndicator(.hidden)
                        .frame(width: 14, height: CellTextField.lineHeight(fontSize))
                        // Always laid out, so showing it doesn't reflow the header
                        .opacity(showsMenu ? 1 : 0)
                        .allowsHitTesting(showsMenu)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(width: colWidth, alignment: frameAlignment(for: alignment))
                // A row is as tall as its tallest cell; the others fill it, top-aligned
                .frame(maxHeight: .infinity, alignment: .top)
                .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                .overlay(isSelected ? Rectangle().stroke(Color.accentColor.opacity(0.45), lineWidth: 1) : nil)
                .onHover { hovering in
                    if hovering { hoveredColumn = colIndex }
                }
                .contextMenu {
                    Button("Select Row") { selectRow(-1) }
                    Button("Select Column") { selectColumn(colIndex) }
                    Button("Copy") { copySelectionOrCell(headerIndex) }
                    if isEditable {
                        Divider()
                        Button("Insert Column Left") { insertColumn(at: colIndex) }
                        Button("Insert Column Right") { insertColumn(at: colIndex + 1) }
                        if headers.count > 1 {
                            Button("Delete Column", role: .destructive) { deleteColumn(at: colIndex) }
                        }
                        Divider()
                        Menu("Alignment") {
                            Button("Left") { setAlignment(.left, for: colIndex) }
                            Button("Center") { setAlignment(.center, for: colIndex) }
                            Button("Right") { setAlignment(.right, for: colIndex) }
                        }
                    }
                }

                if colIndex < headers.count - 1 {
                    Divider()
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.secondary.opacity(0.12))
    }

    // MARK: - Row View
    private func rowView(for rowIndex: Int, widths: [CGFloat]) -> some View {
        HStack(spacing: 0) {
            let row = rowIndex < rows.count ? rows[rowIndex] : []
            
            ForEach(0..<headers.count, id: \.self) { colIndex in
                let cellText = colIndex < row.count ? row[colIndex] : ""
                let alignment = colIndex < alignments.count ? alignments[colIndex] : .defaultAlignment
                let colWidth = colIndex < widths.count ? widths[colIndex] : 110
                let cellIndex = CellIndex(row: rowIndex, col: colIndex)
                let isSelected = selectedCells.contains(cellIndex)

                cellContent(text: cellText, index: cellIndex, isHeader: false)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(width: colWidth, alignment: frameAlignment(for: alignment))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                    .overlay(isSelected ? Rectangle().stroke(Color.accentColor.opacity(0.45), lineWidth: 1) : nil)
                    .contextMenu {
                        Button("Select Row") { selectRow(rowIndex) }
                        Button("Select Column") { selectColumn(colIndex) }
                        Button("Copy") { copySelectionOrCell(cellIndex) }
                        if isEditable {
                            Divider()
                            Button("Insert Row Above") { insertRow(at: rowIndex) }
                            Button("Insert Row Below") { insertRow(at: rowIndex + 1) }
                            if rows.count > 1 {
                                Button("Delete Row", role: .destructive) { deleteRow(at: rowIndex) }
                            }
                            Divider()
                            Button("Insert Column Left") { insertColumn(at: colIndex) }
                            Button("Insert Column Right") { insertColumn(at: colIndex + 1) }
                            if headers.count > 1 {
                                Button("Delete Column", role: .destructive) { deleteColumn(at: colIndex) }
                            }
                        }
                    }

                if colIndex < headers.count - 1 {
                    Divider()
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(rowIndex % 2 == 1 ? Color.secondary.opacity(0.04) : Color.clear)
    }

    // MARK: - Cell Content
    @ViewBuilder
    private func cellContent(text: String, index: CellIndex, isHeader: Bool) -> some View {
        if isEditable && editingCell == index {
            CellTextField(
                text: Binding(
                    get: { text },
                    set: { newText in updateCellText(newText, at: index) }
                ),
                flavor: flavor,
                isHeader: isHeader,
                alignment: index.col < alignments.count ? alignments[index.col] : .defaultAlignment,
                onCommit: {
                    editingCell = nil
                },
                onNextCell: {
                    moveFocus(from: index, forward: true)
                },
                onPrevCell: {
                    moveFocus(from: index, forward: false)
                }
            )
        } else {
            InlineMarkdownText(text: text.isEmpty ? " " : text, flavor: flavor)
                .equatable()
                .font(.system(size: fontSize, weight: isHeader ? .bold : .regular))
                .foregroundColor(.primary)
                // Wraps within its column; at least one line tall, like the edit cell
                .multilineTextAlignment(textAlignment(for: index.col < alignments.count ? alignments[index.col] : .defaultAlignment))
                .frame(minHeight: CellTextField.lineHeight(fontSize), alignment: .top)
                .contentShape(Rectangle())
                .onTapGesture {
                    #if os(macOS)
                    let modifiers = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    if modifiers.contains(.shift) {
                        selectRange(to: index)
                        return
                    }
                    if modifiers.contains(.command) {
                        toggleCellSelection(index)
                        return
                    }
                    #endif
                    if !selectedCells.isEmpty {
                        clearSelection()
                    }
                    // Editing a cell while reading enters writing as the cell takes focus
                    if isEditable || onRequestEditing?() == true {
                        beginEditing(index)
                    }
                }
        }
    }

    private func beginEditing(_ index: CellIndex) {
        if !selectedCells.isEmpty {
            clearSelection()
        }
        if editingCell == nil { onBeginEditing?() }
        editingCell = index
    }

    // MARK: - Selection & Copy
    private var currentData: MarkdownTableData {
        MarkdownTableData(headers: headers, alignments: alignments, rows: rows)
    }

    private func isValidCell(_ index: CellIndex, headers: [String], rows: [[String]]) -> Bool {
        index.col >= 0 && index.col < headers.count && index.row >= -1 && index.row < rows.count
    }

    private func setSelection(_ cells: Set<CellIndex>, anchor: CellIndex?) {
        selectedCells = cells
        selectionAnchor = anchor
        onSelectionChange?(cells)
        if !cells.isEmpty {
            NotificationCenter.default.post(name: .tableCellSelectionDidChange, object: nil, userInfo: ["tableID": tableID])
        }
    }

    private func clearSelection() {
        setSelection([], anchor: nil)
    }

    private func selectRange(to index: CellIndex) {
        let anchor = selectionAnchor ?? editingCell ?? index
        editingCell = nil
        let rect = MarkdownTableData.rectangularCells(from: anchor, to: index)
        setSelection(rect, anchor: anchor)
    }

    private func toggleCellSelection(_ index: CellIndex) {
        editingCell = nil
        var next = selectedCells
        if next.contains(index) {
            next.remove(index)
            setSelection(next, anchor: next.isEmpty ? nil : selectionAnchor)
        } else {
            next.insert(index)
            setSelection(next, anchor: index)
        }
    }

    private func selectColumn(_ col: Int) {
        editingCell = nil
        let cells = MarkdownTableData.columnCells(col, rowCount: rows.count)
        setSelection(cells, anchor: CellIndex(row: -1, col: col))
    }

    private func selectRow(_ row: Int) {
        editingCell = nil
        let cells = MarkdownTableData.rowCells(row, colCount: headers.count)
        setSelection(cells, anchor: CellIndex(row: row, col: 0))
    }

    private func copySelectionOrCell(_ index: CellIndex) {
        let cells = selectedCells.isEmpty ? [index] : selectedCells
        _ = TableClipboard.copy(cells, from: currentData, flavor: flavor)
    }

    // MARK: - Helpers & Data Operations
    private func updateCellText(_ text: String, at index: CellIndex) {
        if index.row == -1 {
            if index.col < headers.count {
                headers[index.col] = text
            }
        } else {
            if index.row < rows.count {
                var row = rows[index.row]
                while row.count <= index.col { row.append("") }
                row[index.col] = text
                rows[index.row] = row
            }
        }
        notifyChange()
    }

    private func addRow() {
        let newRow = [String](repeating: "", count: headers.count)
        rows.append(newRow)
        editingCell = CellIndex(row: rows.count - 1, col: 0)
        notifyChange()
    }

    private func insertRow(at index: Int) {
        let newRow = [String](repeating: "", count: headers.count)
        let clampedIndex = min(max(0, index), rows.count)
        rows.insert(newRow, at: clampedIndex)
        notifyChange()
    }

    private func deleteRow(at index: Int) {
        guard rows.count > 1 && index < rows.count else { return }
        rows.remove(at: index)
        notifyChange()
    }

    private func addColumn() {
        headers.append("Header \(headers.count + 1)")
        alignments.append(.defaultAlignment)
        for i in 0..<rows.count {
            rows[i].append("")
        }
        editingCell = CellIndex(row: -1, col: headers.count - 1)
        notifyChange()
    }

    private func insertColumn(at colIndex: Int) {
        let clampedIndex = min(max(0, colIndex), headers.count)
        headers.insert("Header \(clampedIndex + 1)", at: clampedIndex)
        alignments.insert(.defaultAlignment, at: min(clampedIndex, alignments.count))
        for i in 0..<rows.count {
            if clampedIndex <= rows[i].count {
                rows[i].insert("", at: clampedIndex)
            } else {
                rows[i].append("")
            }
        }
        notifyChange()
    }

    private func deleteColumn(at colIndex: Int) {
        guard headers.count > 1 && colIndex < headers.count else { return }
        headers.remove(at: colIndex)
        if colIndex < alignments.count {
            alignments.remove(at: colIndex)
        }
        for i in 0..<rows.count {
            if colIndex < rows[i].count {
                rows[i].remove(at: colIndex)
            }
        }
        notifyChange()
    }

    private func setAlignment(_ alignment: TableAlignment, for colIndex: Int) {
        while alignments.count < headers.count {
            alignments.append(.defaultAlignment)
        }
        alignments[colIndex] = alignment
        notifyChange()
    }

    private func moveFocus(from current: CellIndex, forward: Bool) {
        let totalRows = rows.count
        let totalCols = headers.count
        
        if forward {
            if current.col + 1 < totalCols {
                editingCell = CellIndex(row: current.row, col: current.col + 1)
            } else if current.row + 1 < totalRows {
                editingCell = CellIndex(row: current.row + 1, col: 0)
            } else {
                addRow()
                editingCell = CellIndex(row: totalRows, col: 0)
            }
        } else {
            if current.col - 1 >= 0 {
                editingCell = CellIndex(row: current.row, col: current.col - 1)
            } else if current.row > -1 {
                editingCell = CellIndex(row: current.row - 1, col: totalCols - 1)
            }
        }
    }

    private func notifyChange() {
        let updatedData = MarkdownTableData(headers: headers, alignments: alignments, rows: rows)
        onChange?(updatedData)
    }

    private func frameAlignment(for alignment: TableAlignment) -> Alignment {
        switch alignment {
        case .left, .defaultAlignment: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func textAlignment(for alignment: TableAlignment) -> TextAlignment {
        switch alignment {
        case .left, .defaultAlignment: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func alignmentIcon(for alignment: TableAlignment) -> String {
        switch alignment {
        case .left, .defaultAlignment: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .right: return "text.alignright"
        }
    }
}

// MARK: - Cell Text Field
struct CellTextField: View {
    @Binding var text: String
    var flavor: MarkdownFlavor
    var isHeader: Bool = false
    var alignment: TableAlignment = .defaultAlignment
    var onCommit: () -> Void
    var onNextCell: () -> Void
    var onPrevCell: () -> Void
    
    @Environment(\.tableFontSize) private var fontSize

    /// Cell text size at the default Text Size (the Mac's 13 pt).
    static let defaultFontSize: CGFloat = 13

    /// Height of one line of cell text at `fontSize`. Display and edit cells both use it, so
    /// clicking into a cell doesn't change the row height.
    static func lineHeight(_ fontSize: CGFloat) -> CGFloat {
        #if os(macOS)
        ceil(NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: fontSize)))
        #else
        ceil(UIFont.systemFont(ofSize: fontSize).lineHeight)
        #endif
    }

    var body: some View {
        #if os(macOS)
        CellTextView(
            text: $text,
            flavor: flavor,
            isHeader: isHeader,
            alignment: alignment,
            fontSize: fontSize,
            onCommit: onCommit,
            onNextCell: onNextCell,
            onPrevCell: onPrevCell
        )
        // As tall as its wrapped text (`CellTextView.sizeThatFits`)
        #else
        IOSCellTextView(
            text: $text,
            isHeader: isHeader,
            alignment: alignment,
            fontSize: fontSize,
            onCommit: onCommit,
            onNextCell: onNextCell,
            onPrevCell: onPrevCell
        )
        .frame(height: Self.lineHeight(fontSize))
        #endif
    }
}

// MARK: - Cell Markdown Styling

/// Styles a table cell's Markdown while it's edited, as the Edit Text editor does: inline code,
/// bold, italic and links are shown formatted and their syntax is hidden. The Mac and iOS cell
/// editors share it.
enum CellMarkdownStyler {
    static func style(_ textStorage: NSTextStorage, isHeader: Bool, alignment: TableAlignment, fontSize: CGFloat = CellTextField.defaultFontSize) {
        let fullRange = NSRange(location: 0, length: textStorage.length)
        guard fullRange.length > 0 else { return }
        let string = textStorage.string

        textStorage.beginEditing()
        defer { textStorage.endEditing() }
        // Same weight and alignment as the cell shows when it isn't being edited
        let paragraph = NSMutableParagraphStyle()
        switch alignment {
        case .center: paragraph.alignment = .center
        case .right: paragraph.alignment = .right
        case .left, .defaultAlignment: paragraph.alignment = .left
        }
        let baseFont = PlatformFont.systemFont(ofSize: fontSize, weight: isHeader ? .bold : .regular)
        #if os(macOS)
        let codeColor = NSColor.labelColor
        let linkColor = NSColor.linkColor
        #else
        let codeColor = UIColor.label
        let linkColor = UIColor.link
        #endif
        textStorage.setAttributes([
            .font: baseFont,
            .foregroundColor: PlatformColor.textColor,
            .paragraphStyle: paragraph
        ], range: fullRange)

        func hideRange(_ range: NSRange) {
            let valid = NSIntersectionRange(range, fullRange)
            if valid.length > 0 {
                textStorage.addAttribute(.font, value: PlatformFont.systemFont(ofSize: 0.01), range: valid)
                textStorage.addAttribute(.foregroundColor, value: PlatformColor.clear, range: valid)
            }
        }

        func matches(_ pattern: String) -> [NSTextCheckingResult] {
            (try? NSRegularExpression(pattern: pattern))?.matches(in: string, range: fullRange) ?? []
        }

        // Inline code pills: `code`
        for match in matches("`([^`]+)`") {
            let contentRange = match.range(at: 1)
            textStorage.addAttribute(.font, value: PlatformFont.monospacedSystemFont(ofSize: fontSize - 1, weight: .regular), range: contentRange)
            textStorage.addAttribute(.foregroundColor, value: codeColor, range: contentRange)
            textStorage.addAttribute(.backgroundColor, value: PlatformColor.textColor.withAlphaComponent(0.06), range: match.range)
            hideRange(NSRange(location: match.range.location, length: 1))
            hideRange(NSRange(location: match.range.location + match.range.length - 1, length: 1))
        }

        // Bold: **text**
        for match in matches("\\*\\*([^*]+)\\*\\*") {
            textStorage.addAttribute(.font, value: PlatformFont.systemFont(ofSize: fontSize, weight: .bold), range: match.range(at: 1))
            hideRange(NSRange(location: match.range.location, length: 2))
            hideRange(NSRange(location: match.range.location + match.range.length - 2, length: 2))
        }

        // Italics: *text* or _text_
        for match in matches("(?<!\\*)\\*([^*]+)\\*(?!\\*)|(?<!_)_([^_]+)_(?!_)") {
            let contentRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            textStorage.addAttribute(.font, value: PlatformFont.italicVariant(of: baseFont), range: contentRange)
            hideRange(NSRange(location: match.range.location, length: 1))
            hideRange(NSRange(location: match.range.location + match.range.length - 1, length: 1))
        }

        // Links: [text](url)
        for match in matches("\\[([^\\]]+)\\]\\(([^\\)]+)\\)") {
            let textRange = match.range(at: 1)
            textStorage.addAttribute(.foregroundColor, value: linkColor, range: textRange)
            textStorage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: textRange)
            hideRange(NSRange(location: match.range.location, length: 1))
            let urlPartStart = textRange.location + textRange.length
            hideRange(NSRange(location: urlPartStart, length: NSMaxRange(match.range) - urlPartStart))
        }
    }
}

#if os(iOS)
/// iOS cell editor: a small UITextView that styles the cell's inline Markdown as it's edited, like
/// the Mac's `CellTextView`. It's focused as soon as it appears; Return commits, Tab / Shift-Tab
/// move between cells on a hardware keyboard, and the keyboard toolbar offers the same moves.
private struct IOSCellTextView: UIViewRepresentable {
    @Binding var text: String
    var isHeader: Bool
    var alignment: TableAlignment
    var fontSize: CGFloat
    var onCommit: () -> Void
    var onNextCell: () -> Void
    var onPrevCell: () -> Void

    func makeUIView(context: Context) -> CellUITextView {
        let textView = CellUITextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = true
        textView.showsVerticalScrollIndicator = false
        textView.autocorrectionType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.dataDetectorTypes = []
        textView.returnKeyType = .done
        textView.inputAccessoryView = makeToolbar(context.coordinator)
        textView.text = text
        context.coordinator.style(textView)
        DispatchQueue.main.async {
            textView.becomeFirstResponder()
        }
        return textView
    }

    func updateUIView(_ textView: CellUITextView, context: Context) {
        context.coordinator.parent = self
        if textView.text != text, textView.markedTextRange == nil {
            textView.text = text
            context.coordinator.style(textView)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CellUITextView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 120, height: proposal.height ?? CellTextField.lineHeight(fontSize))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func makeToolbar(_ coordinator: Coordinator) -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.autoresizingMask = .flexibleWidth
        let previous = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), primaryAction: UIAction(title: "Previous Cell") { [weak coordinator] _ in
            coordinator?.parent.onPrevCell()
        })
        previous.accessibilityLabel = "Previous Cell"
        let next = UIBarButtonItem(image: UIImage(systemName: "chevron.right"), primaryAction: UIAction(title: "Next Cell") { [weak coordinator] _ in
            coordinator?.parent.onNextCell()
        })
        next.accessibilityLabel = "Next Cell"
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak coordinator] _ in
            coordinator?.parent.onCommit()
        })
        bar.items = [previous, next, .flexibleSpace(), done]
        bar.sizeToFit()
        return bar
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSCellTextView

        init(_ parent: IOSCellTextView) {
            self.parent = parent
        }

        /// Restyles the whole cell (it's one short line). Skipped while the keyboard is composing
        /// (marked text), which replacing attributes would cancel.
        func style(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            let selection = textView.selectedRange
            CellMarkdownStyler.style(textView.textStorage, isHeader: parent.isHeader, alignment: parent.alignment, fontSize: parent.fontSize)
            textView.typingAttributes = [
                .font: UIFont.systemFont(ofSize: parent.fontSize, weight: parent.isHeader ? .bold : .regular),
                .foregroundColor: UIColor.label,
            ]
            textView.selectedRange = selection
        }

        func textViewDidChange(_ textView: UITextView) {
            style(textView)
            parent.text = textView.text
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            // A cell is one line: Return commits, and pasted line breaks become spaces
            if text == "\n" {
                parent.onCommit()
                return false
            }
            if text.contains(where: \.isNewline) {
                let flattened = text.components(separatedBy: .newlines).joined(separator: " ")
                if let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                   let end = textView.position(from: start, offset: range.length),
                   let textRange = textView.textRange(from: start, to: end) {
                    textView.replace(textRange, withText: flattened)
                }
                return false
            }
            return true
        }
    }
}

/// The cell editor's text view, with Tab / Shift-Tab bound to the next and previous cell.
private final class CellUITextView: UITextView {
    weak var coordinator: IOSCellTextView.Coordinator?

    override var keyCommands: [UIKeyCommand]? {
        let next = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(nextCell))
        let previous = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(previousCell))
        next.wantsPriorityOverSystemBehavior = true
        previous.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [next, previous]
    }

    @objc private func nextCell() { coordinator?.parent.onNextCell() }
    @objc private func previousCell() { coordinator?.parent.onPrevCell() }
}
#endif


#if os(macOS)

// MARK: - CellTextView with Live Inline Markdown Formatting
struct CellTextView: NSViewRepresentable {
    @Binding var text: String
    var flavor: MarkdownFlavor
    var isHeader: Bool = false
    var alignment: TableAlignment = .defaultAlignment
    var fontSize: CGFloat = CellTextField.defaultFontSize
    var onCommit: () -> Void
    var onNextCell: () -> Void
    var onPrevCell: () -> Void

    func makeNSView(context: Context) -> NSTextView {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        
        let textContainer = NSTextContainer(containerSize: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)
        
        let textView = SwashNSTextView(frame: .zero, textContainer: textContainer)
        textView.isStyled = true
        textView.flavor = flavor
        textView.drawsBackground = false
        // SwiftUI sizes it (`sizeThatFits`), so it doesn't resize itself as text wraps
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.font = NSFont.systemFont(ofSize: fontSize, weight: isHeader ? .bold : .regular)
        textView.textColor = NSColor.textColor
        textView.textContainerInset = NSSize(width: 0, height: 0)
        textView.focusRingType = .none
        switch alignment {
        case .center: textView.alignment = .center
        case .right: textView.alignment = .right
        case .left, .defaultAlignment: textView.alignment = .left
        }
        textView.delegate = context.coordinator
        
        textView.string = text
        context.coordinator.highlightCellText(in: textView)
        
        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
        }
        return textView
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        context.coordinator.parent = self
        if let swashTextView = textView as? SwashNSTextView {
            swashTextView.isStyled = true
            swashTextView.flavor = flavor
        }
        if textView.string != text {
            textView.string = text
            context.coordinator.highlightCellText(in: textView)
        }
    }

    /// The cell's text wraps at the column's width: as tall as its laid-out lines, and at least
    /// one line, like the display cell (`CellTextField.lineHeight`).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView textView: NSTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? (textView.bounds.width > 0 ? textView.bounds.width : 120)
        let lineHeight = CellTextField.lineHeight(fontSize)
        guard let layoutManager = textView.layoutManager, let textContainer = textView.textContainer else {
            return CGSize(width: width, height: lineHeight)
        }
        if textContainer.containerSize.width != width {
            textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = ceil(layoutManager.usedRect(for: textContainer).height)
        return CGSize(width: width, height: max(lineHeight, used))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CellTextView
        weak var currentTextView: NSTextView? = nil

        init(_ parent: CellTextView) {
            self.parent = parent
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(handleApplyCellFormatting(_:)), name: .applyCellFormatting, object: nil)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            self.currentTextView = textView
            parent.text = textView.string
            highlightCellText(in: textView)
            // A line more or less: SwiftUI asks `sizeThatFits` again
            textView.invalidateIntrinsicContentSize()
        }

        func textDidEndEditing(_ notification: Notification) {
            postSelection(nil)
            parent.onCommit()
        }
        
        /// The last selection posted, so caret moves and typing don't repost an unchanged one
        /// (each post updates `ContentView` state).
        private var lastPosted: (rect: NSRect, formats: Set<FormatAction>)?? = nil
        
        private func postSelection(_ selection: (rect: NSRect, formats: Set<FormatAction>, range: NSRange, text: String)?) {
            let posted = selection.map { (rect: $0.rect, formats: $0.formats) }
            if let last = lastPosted, last?.rect == posted?.rect, last?.formats == posted?.formats { return }
            lastPosted = .some(posted)
            if let selection = selection {
                NotificationCenter.default.post(name: .cellSelectionDidChange, object: nil, userInfo: [
                    "range": selection.range,
                    "rect": selection.rect,
                    "text": selection.text,
                    "formats": selection.formats
                ])
            } else {
                NotificationCenter.default.post(name: .cellSelectionDidChange, object: nil, userInfo: [:])
            }
        }

        private func findMainScrollView(from view: NSView) -> NSScrollView? {
            var curr: NSView? = view.superview
            while let v = curr {
                if let sv = v as? NSScrollView, sv.documentView is NSTextView {
                    return sv
                }
                curr = v.superview
            }
            return nil
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            self.currentTextView = textView
            let range = textView.selectedRange()
            if range.length > 0 {
                if let layoutManager = textView.layoutManager, let textContainer = textView.textContainer {
                    let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                    
                    let origin = textView.textContainerOrigin
                    rect.origin.x += origin.x
                    rect.origin.y += origin.y
                    
                    if let mainScrollView = findMainScrollView(from: textView) {
                        let rectInClipView = textView.convert(rect, to: mainScrollView.contentView)
                        let scrollOffset = mainScrollView.contentView.bounds.origin
                        let swiftUIRect = NSRect(
                            x: rectInClipView.origin.x - scrollOffset.x,
                            y: rectInClipView.origin.y - scrollOffset.y,
                            width: rectInClipView.width,
                            height: rectInClipView.height
                        )
                        
                        let activeFormats = detectActiveFormats(in: textView, range: range)
                        postSelection((swiftUIRect, activeFormats, range, textView.string))
                    }
                }
            } else {
                postSelection(nil)
            }
        }

        private func detectActiveFormats(in textView: NSTextView, range: NSRange) -> Set<FormatAction> {
            var formats: Set<FormatAction> = [.table]
            let fullText = textView.string as NSString
            guard range.location != NSNotFound, range.location + range.length <= fullText.length else { return formats }
            
            let selectedSubstring = range.length > 0 ? fullText.substring(with: range) : ""
            
            let font = textView.textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            
            let isMonospaced = font?.fontName.contains("Mono") == true
            let hasSurroundingCode = range.location >= 1 && range.location + range.length + 1 <= fullText.length &&
                fullText.substring(with: NSRange(location: range.location - 1, length: 1)) == "`" &&
                fullText.substring(with: NSRange(location: range.location + range.length, length: 1)) == "`"
            let isCode = isMonospaced || hasSurroundingCode || (selectedSubstring.hasPrefix("`") && selectedSubstring.hasSuffix("`"))
            
            if isCode {
                formats.insert(.code)
                return formats
            }
            
            let hasSurroundingBold = range.location >= 2 && range.location + range.length + 2 <= fullText.length &&
                fullText.substring(with: NSRange(location: range.location - 2, length: 2)) == "**" &&
                fullText.substring(with: NSRange(location: range.location + range.length, length: 2)) == "**"
            let isBold = traits.contains(.boldFontMask) || hasSurroundingBold || (selectedSubstring.hasPrefix("**") && selectedSubstring.hasSuffix("**"))
            if isBold {
                formats.insert(.bold)
            }
            
            let hasSurroundingItalic = !hasSurroundingBold && range.location >= 1 && range.location + range.length + 1 <= fullText.length &&
                (fullText.substring(with: NSRange(location: range.location - 1, length: 1)) == "*" || fullText.substring(with: NSRange(location: range.location - 1, length: 1)) == "_") &&
                (fullText.substring(with: NSRange(location: range.location + range.length, length: 1)) == "*" || fullText.substring(with: NSRange(location: range.location + range.length, length: 1)) == "_")
            let isItalic = (traits.contains(.italicFontMask) && !isBold) || hasSurroundingItalic || ((selectedSubstring.hasPrefix("*") && selectedSubstring.hasSuffix("*")) || (selectedSubstring.hasPrefix("_") && selectedSubstring.hasSuffix("_"))) && !isBold
            if isItalic {
                formats.insert(.italic)
            }
            
            let hasSurroundingStrikethrough = range.location >= 2 && range.location + range.length + 2 <= fullText.length &&
                fullText.substring(with: NSRange(location: range.location - 2, length: 2)) == "~~" &&
                fullText.substring(with: NSRange(location: range.location + range.length, length: 2)) == "~~"
            if hasSurroundingStrikethrough || (selectedSubstring.hasPrefix("~~") && selectedSubstring.hasSuffix("~~")) {
                formats.insert(.strikethrough)
            }
            
            return formats
        }

        @objc func handleApplyCellFormatting(_ notification: Notification) {
            guard let textView = currentTextView, textView.window?.firstResponder == textView else { return }
            guard let action = notification.userInfo?["action"] as? FormatAction else { return }
            let range = textView.selectedRange()
            guard range.location != NSNotFound, range.length > 0 else { return }
            
            let fullText = textView.string as NSString
            let selectedText = fullText.substring(with: range)
            
            var replaceRange = range
            var replacement: String = ""
            var newSelectionRange = range
            
            switch action {
            case .bold:
                if selectedText.hasPrefix("**") && selectedText.hasSuffix("**") && selectedText.count >= 4 {
                    replaceRange = range
                    replacement = String(selectedText.dropFirst(2).dropLast(2))
                    newSelectionRange = NSRange(location: range.location, length: max(0, range.length - 4))
                } else if range.location >= 2 && range.location + range.length + 2 <= fullText.length &&
                            fullText.substring(with: NSRange(location: range.location - 2, length: 2)) == "**" &&
                            fullText.substring(with: NSRange(location: range.location + range.length, length: 2)) == "**" {
                    replaceRange = NSRange(location: range.location - 2, length: range.length + 4)
                    replacement = selectedText
                    newSelectionRange = NSRange(location: range.location - 2, length: range.length)
                } else {
                    replaceRange = range
                    replacement = "**\(selectedText)**"
                    newSelectionRange = NSRange(location: range.location, length: range.length + 4)
                }
                
            case .italic:
                if (selectedText.hasPrefix("*") && selectedText.hasSuffix("*") || selectedText.hasPrefix("_") && selectedText.hasSuffix("_")) && selectedText.count >= 2 {
                    replaceRange = range
                    replacement = String(selectedText.dropFirst(1).dropLast(1))
                    newSelectionRange = NSRange(location: range.location, length: max(0, range.length - 2))
                } else if range.location >= 1 && range.location + range.length + 1 <= fullText.length &&
                            (fullText.substring(with: NSRange(location: range.location - 1, length: 1)) == "*" || fullText.substring(with: NSRange(location: range.location - 1, length: 1)) == "_") &&
                            (fullText.substring(with: NSRange(location: range.location + range.length, length: 1)) == "*" || fullText.substring(with: NSRange(location: range.location + range.length, length: 1)) == "_") {
                    replaceRange = NSRange(location: range.location - 1, length: range.length + 2)
                    replacement = selectedText
                    newSelectionRange = NSRange(location: range.location - 1, length: range.length)
                } else {
                    replaceRange = range
                    replacement = "*\(selectedText)*"
                    newSelectionRange = NSRange(location: range.location, length: range.length + 2)
                }
                
            case .code:
                if selectedText.hasPrefix("`") && selectedText.hasSuffix("`") && selectedText.count >= 2 {
                    replaceRange = range
                    replacement = String(selectedText.dropFirst(1).dropLast(1))
                    newSelectionRange = NSRange(location: range.location, length: max(0, range.length - 2))
                } else if range.location >= 1 && range.location + range.length + 1 <= fullText.length &&
                            fullText.substring(with: NSRange(location: range.location - 1, length: 1)) == "`" &&
                            fullText.substring(with: NSRange(location: range.location + range.length, length: 1)) == "`" {
                    replaceRange = NSRange(location: range.location - 1, length: range.length + 2)
                    replacement = selectedText
                    newSelectionRange = NSRange(location: range.location - 1, length: range.length)
                } else {
                    replaceRange = range
                    replacement = "`\(selectedText)`"
                    newSelectionRange = NSRange(location: range.location, length: range.length + 2)
                }
                
            case .strikethrough:
                if selectedText.hasPrefix("~~") && selectedText.hasSuffix("~~") && selectedText.count >= 4 {
                    replaceRange = range
                    replacement = String(selectedText.dropFirst(2).dropLast(2))
                    newSelectionRange = NSRange(location: range.location, length: max(0, range.length - 4))
                } else if range.location >= 2 && range.location + range.length + 2 <= fullText.length &&
                            fullText.substring(with: NSRange(location: range.location - 2, length: 2)) == "~~" &&
                            fullText.substring(with: NSRange(location: range.location + range.length, length: 2)) == "~~" {
                    replaceRange = NSRange(location: range.location - 2, length: range.length + 4)
                    replacement = selectedText
                    newSelectionRange = NSRange(location: range.location - 2, length: range.length)
                } else {
                    replaceRange = range
                    replacement = "~~\(selectedText)~~"
                    newSelectionRange = NSRange(location: range.location, length: range.length + 4)
                }
                
            default:
                return
            }
            
            if textView.shouldChangeText(in: replaceRange, replacementString: replacement) {
                textView.replaceCharacters(in: replaceRange, with: replacement)
                textView.didChangeText()
                parent.text = textView.string
                highlightCellText(in: textView)
                textView.setSelectedRange(newSelectionRange)
            }
        }


        func highlightCellText(in textView: NSTextView) {
            guard let textStorage = textView.textStorage else { return }
            CellMarkdownStyler.style(textStorage, isHeader: parent.isHeader, alignment: parent.alignment, fontSize: parent.fontSize)
        }


        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onCommit()
                return true
            } else if commandSelector == #selector(NSResponder.insertTab(_:)) {
                parent.onNextCell()
                return true
            } else if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
                parent.onPrevCell()
                return true
            }
            return false
        }
    }
}

// MARK: - Custom NSHostingView for Scroll Wheel Passthrough
final class TableHostingView<Content: View>: NSHostingView<Content> {
    var onCopySelection: (() -> Bool)?
    var onClearSelection: (() -> Void)?

    @objc func copy(_ sender: Any?) {
        if onCopySelection?() == true { return }
        nextResponder?.tryToPerform(#selector(NSText.copy(_:)), with: sender)
    }

    override func cancelOperation(_ sender: Any?) {
        onClearSelection?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let currentEvent = NSApp.currentEvent, currentEvent.type == .scrollWheel {
            if abs(currentEvent.deltaY) >= abs(currentEvent.deltaX) {
                return self
            }
        }
        return super.hitTest(point)
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.deltaY) >= abs(event.deltaX) {
            var current: NSView? = self.superview
            var parentScrollView: NSScrollView? = nil
            while current != nil {
                if let sv = current as? NSScrollView, sv !== self {
                    parentScrollView = sv
                    break
                }
                current = current?.superview
            }
            if let sv = parentScrollView {
                sv.scrollWheel(with: event)
            } else {
                self.nextResponder?.scrollWheel(with: event)
            }
        } else {
            super.scrollWheel(with: event)
        }
    }
}

// MARK: - NSTextAttachment & Cell for TextKit 1 NSTextView Formatted Mode
final class TableAttachmentCell: NSTextAttachmentCell {
    var hostingView: TableHostingView<InteractiveTableView>?
    var tableData: MarkdownTableData
    var flavor: MarkdownFlavor
    var onUpdate: ((MarkdownTableData) -> Void)?
    let fontSize: CGFloat
    var selectedCells: Set<InteractiveTableView.CellIndex> = []
    /// Follows the text view's `isEditable`: a document being read has read-only tables, laid out
    /// at the same size (`reservesEditingSpace`), so entering writing doesn't move the text.
    var isTableEditable = true {
        didSet {
            guard isTableEditable != oldValue, let hostingView else { return }
            MainActor.assumeIsolated { hostingView.rootView = makeRootView() }
        }
    }
    
    init(tableData: MarkdownTableData, flavor: MarkdownFlavor, fontSize: CGFloat = CellTextField.defaultFontSize, onUpdate: ((MarkdownTableData) -> Void)?) {
        self.tableData = tableData
        self.flavor = flavor
        self.fontSize = fontSize
        self.onUpdate = onUpdate
        super.init(textCell: "")
    }
    
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    /// Height of the table view at `width`, measured from its SwiftUI content. Reused until the
    /// table's data or the width changes, since layout asks for it often.
    private var measured: (data: MarkdownTableData, width: CGFloat, height: CGFloat)?
    
    nonisolated override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: CGPoint, characterIndex charIndex: Int) -> NSRect {
        let width = lineFrag.width > 0 ? lineFrag.width : 500
        let height = MainActor.assumeIsolated { self.height(forWidth: width) }
        return NSRect(x: 0, y: 0, width: width, height: height)
    }
    
    /// The text container's width the table was last measured at; the table fits its columns to it.
    private var layoutWidth: CGFloat?

    @MainActor private func height(forWidth width: CGFloat) -> CGFloat {
        if let measured = measured, measured.data == tableData, measured.width == width { return measured.height }
        if layoutWidth != width {
            // The window resized (or this is the first layout): refit the columns
            layoutWidth = width
            hostingView?.rootView = makeRootView()
        }
        let fitting: CGFloat
        if let hostingView {
            hostingView.frame.size.width = width
            fitting = hostingView.fittingSize.height
        } else {
            // Not drawn yet: measure in the shared view, so a document's tables don't each keep
            // a SwiftUI view from layout alone. Only the tables that are drawn get one.
            fitting = TableMeasurer.height(of: makeRootView(), width: width)
        }
        let height = ceil(max(44, fitting))
        measured = (tableData, width, height)
        return height
    }
    
    /// The table's view, created on first use. It is added to the text view when first drawn.
    @MainActor private func makeHostingView() -> TableHostingView<InteractiveTableView> {
        if let hv = hostingView { return hv }
        let hv = TableHostingView(rootView: makeRootView())
        hv.onCopySelection = { [weak self] in
            self?.copySelectedCells() ?? false
        }
        hv.onClearSelection = { [weak self] in
            self?.clearSelection()
        }
        hostingView = hv
        return hv
    }

    @MainActor func copySelectedCells(pasteboard: NSPasteboard = .general) -> Bool {
        guard !selectedCells.isEmpty else { return false }
        return TableClipboard.copy(selectedCells, from: tableData, flavor: flavor, to: pasteboard)
    }

    @MainActor func clearSelection() {
        guard !selectedCells.isEmpty else { return }
        selectedCells = []
        NotificationCenter.default.post(name: .tableCellSelectionDidChange, object: nil, userInfo: [:])
    }

    /// The table's SwiftUI view, on the current data. Replacing the hosting view's root with a new
    /// one keeps its state (the cell being edited).
    @MainActor private func makeRootView() -> InteractiveTableView {
        InteractiveTableView(
            tableData: tableData,
            flavor: flavor,
            isEditable: isTableEditable,
            reservesEditingSpace: true,
            fontSize: fontSize,
            availableWidth: layoutWidth,
            onChange: { [weak self] newTableData in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.tableData = newTableData
                    self.onUpdate?(newTableData)
                    // Rows or columns may have been added or removed: measure and lay out again
                    if let parentView = self.parentView, let location = self.characterLocation(in: parentView) {
                        let range = NSRange(location: location, length: 1)
                        parentView.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                        parentView.layoutManager?.invalidateDisplay(forCharacterRange: range)
                    }
                }
            },
            onBeginEditing: { [weak self] in
                // Editing a cell ends the editor's own selection (its highlight and bubble menu)
                guard let self = self, let parentView = self.parentView,
                      let location = self.characterLocation(in: parentView) else { return }
                if parentView.selectedRange() != NSRange(location: location, length: 0) {
                    parentView.setSelectedRange(NSRange(location: location, length: 0))
                }
            },
            onRequestEditing: { [weak self] in
                // A cell tapped while reading: the document enters writing, which makes this
                // table editable (`isTableEditable`) before the cell starts editing
                guard let parentView = self?.parentView as? SwashNSTextView else { return false }
                return parentView.enterWriting(.tableCell, placingCaret: false)
            },
            onSelectionChange: { [weak self] cells in
                guard let self else { return }
                self.selectedCells = cells
                if !cells.isEmpty, let parentView = self.parentView,
                   let location = self.characterLocation(in: parentView),
                   parentView.selectedRange() != NSRange(location: location, length: 0) {
                    parentView.setSelectedRange(NSRange(location: location, length: 0))
                }
            }
        )
    }
    
    /// The text view the table is drawn in.
    private weak var parentView: NSTextView?
    
    /// Storage location of this table's attachment character.
    @MainActor private func characterLocation(in textView: NSTextView) -> Int? {
        guard let storage = textView.textStorage else { return nil }
        var found: Int? = nil
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, range, stop in
            if (value as? TableTextAttachment)?.cell === self {
                found = range.location
                stop.pointee = true
            }
        }
        return found
    }
    
    nonisolated override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        guard let parentView = controlView as? NSTextView else { return }
        
        MainActor.assumeIsolated {
            self.parentView = parentView
            if self.isTableEditable != parentView.isEditable { self.isTableEditable = parentView.isEditable }
            let hv = self.makeHostingView()
            if hv.superview != parentView {
                parentView.addSubview(hv, positioned: .above, relativeTo: nil)
            }
            if hv.frame != cellFrame {
                hv.frame = cellFrame
            }
        }
    }
}

/// Measures tables that haven't been drawn, in one hosting view. Laying out a document asks every
/// table for its height; when each built its own SwiftUI view for that, a file with hundreds of
/// tables held hundreds of views it might never show (Quick Look took 3 s and 465 MB for a 272 KB
/// file with about 450 tables, GOTCHAS #161). Each table gets a new identity (`id`), so the
/// `@State` the table copies its rows into isn't carried over from the one measured before.
@MainActor private enum TableMeasurer {
    private static let view = NSHostingView(rootView: AnyView(EmptyView()))
    private static var generation = 0

    static func height(of table: InteractiveTableView, width: CGFloat) -> CGFloat {
        generation += 1
        // A document's layout measures every table in one pass: drain what each leaves behind
        return autoreleasepool {
            view.rootView = AnyView(table.id(generation))
            view.frame.size.width = width
            let height = view.fittingSize.height
            view.rootView = AnyView(EmptyView())
            return height
        }
    }
}

final class TableTextAttachment: NSTextAttachment, RawMarkdownAttachment {
    static let fileTypeIdentifier = "com.pixerate.swash.table"
    
    var tableData: MarkdownTableData {
        didSet { cachedRawMarkdown = nil }
    }
    var flavor: MarkdownFlavor
    var onUpdate: ((MarkdownTableData) -> Void)?
    var cell: TableAttachmentCell
    /// The exact source the table was parsed from, and the data parsed from it. While the table is
    /// unedited, the original source is written back verbatim so untouched tables never churn.
    let originalMarkdown: String?
    private let originalTableData: MarkdownTableData

    /// Serialised once per change of `tableData`: it is read for every raw-Markdown rebuild and
    /// offset map, several times per keystroke.
    private var cachedRawMarkdown: String?
    
    var rawMarkdown: String {
        if let cached = cachedRawMarkdown { return cached }
        let markdown: String
        if let original = originalMarkdown, tableData == originalTableData {
            markdown = original
        } else {
            markdown = MarkdownParser.tableToMarkdown(headers: tableData.headers, alignments: tableData.alignments, rows: tableData.rows)
        }
        cachedRawMarkdown = markdown
        return markdown
    }

    init(tableData: MarkdownTableData, flavor: MarkdownFlavor, originalMarkdown: String? = nil, fontSize: CGFloat = CellTextField.defaultFontSize,
         onUpdate: ((MarkdownTableData) -> Void)?) {
        self.tableData = tableData
        self.flavor = flavor
        self.onUpdate = onUpdate
        self.originalMarkdown = originalMarkdown
        self.originalTableData = tableData
        
        let cell = TableAttachmentCell(tableData: tableData, flavor: flavor, fontSize: fontSize, onUpdate: onUpdate)
        self.cell = cell
        
        super.init(data: nil, ofType: Self.fileTypeIdentifier)
        self.attachmentCell = cell
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
#endif

// MARK: - Partial Table Selection & Clipboard Export

extension MarkdownTableData {
    static func columnCells(_ col: Int, rowCount: Int) -> Set<InteractiveTableView.CellIndex> {
        var cells: Set<InteractiveTableView.CellIndex> = [InteractiveTableView.CellIndex(row: -1, col: col)]
        for r in 0..<rowCount {
            cells.insert(InteractiveTableView.CellIndex(row: r, col: col))
        }
        return cells
    }

    static func rowCells(_ row: Int, colCount: Int) -> Set<InteractiveTableView.CellIndex> {
        var cells: Set<InteractiveTableView.CellIndex> = []
        for c in 0..<colCount {
            cells.insert(InteractiveTableView.CellIndex(row: row, col: c))
        }
        return cells
    }

    static func rectangularCells(from a: InteractiveTableView.CellIndex, to b: InteractiveTableView.CellIndex) -> Set<InteractiveTableView.CellIndex> {
        let minRow = min(a.row, b.row)
        let maxRow = max(a.row, b.row)
        let minCol = min(a.col, b.col)
        let maxCol = max(a.col, b.col)
        var cells: Set<InteractiveTableView.CellIndex> = []
        for r in minRow...maxRow {
            for c in minCol...maxCol {
                cells.insert(InteractiveTableView.CellIndex(row: r, col: c))
            }
        }
        return cells
    }

    private func normalizedSelection(_ cells: Set<InteractiveTableView.CellIndex>) -> (rows: [Int], cols: [Int], valid: Set<InteractiveTableView.CellIndex>)? {
        let valid = cells.filter { $0.col >= 0 && $0.col < headers.count && $0.row >= -1 && $0.row < rows.count }
        guard !valid.isEmpty else { return nil }
        let sortedRows = Array(Set(valid.map(\.row))).sorted()
        let sortedCols = Array(Set(valid.map(\.col))).sorted()
        return (sortedRows, sortedCols, valid)
    }

    private func selectedCellValue(row: Int, col: Int, in valid: Set<InteractiveTableView.CellIndex>) -> String {
        guard valid.contains(InteractiveTableView.CellIndex(row: row, col: col)) else { return "" }
        if row == -1 {
            return col < headers.count ? headers[col] : ""
        }
        guard row < rows.count, col < rows[row].count else { return "" }
        return rows[row][col]
    }

    /// Extracts a valid `MarkdownTableData` for the selected cells. If the header row (`-1`) is not
    /// included, the first selected row becomes the subtable's header so the result is valid GFM.
    func subtableData(for cells: Set<InteractiveTableView.CellIndex>) -> MarkdownTableData? {
        guard let (sortedRows, sortedCols, valid) = normalizedSelection(cells) else { return nil }
        let subAlignments = sortedCols.map { $0 < alignments.count ? alignments[$0] : .defaultAlignment }
        let headerRowIndex = sortedRows[0]
        let subHeaders = sortedCols.map { selectedCellValue(row: headerRowIndex, col: $0, in: valid) }
        let subRows = sortedRows.dropFirst().map { r in
            sortedCols.map { selectedCellValue(row: r, col: $0, in: valid) }
        }
        return MarkdownTableData(headers: subHeaders, alignments: subAlignments, rows: subRows)
    }

    /// Formats the selected cells as a valid GFM Markdown subtable.
    func markdownSubtable(for cells: Set<InteractiveTableView.CellIndex>) -> String? {
        guard let sub = subtableData(for: cells) else { return nil }
        return MarkdownParser.tableToMarkdown(headers: sub.headers, alignments: sub.alignments, rows: sub.rows)
    }

    /// Formats the selected cells as Tab-Separated Values (TSV) for spreadsheet apps like Numbers and Excel.
    func tsvString(for cells: Set<InteractiveTableView.CellIndex>) -> String? {
        guard let (sortedRows, sortedCols, valid) = normalizedSelection(cells) else { return nil }
        return sortedRows.map { r in
            sortedCols.map { c in
                Self.tsvEscaped(selectedCellValue(row: r, col: c, in: valid))
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    static func tsvEscaped(_ value: String) -> String {
        if value.contains("\t") || value.contains("\n") || value.contains("\r") || value.contains("\"") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

@MainActor
enum TableClipboard {
    #if os(macOS)
    @discardableResult
    static func copy(_ cells: Set<InteractiveTableView.CellIndex>, from data: MarkdownTableData,
                     flavor: MarkdownFlavor = .github,
                     to pasteboard: NSPasteboard = .general) -> Bool {
        guard let markdown = data.markdownSubtable(for: cells),
              let tsv = data.tsvString(for: cells) else { return false }

        pasteboard.clearContents()
        let item = NSPasteboardItem()

        let html = DocumentExporter.clipboardHTML(for: DocumentExporter.Source(text: markdown, flavor: flavor, fileURL: nil, title: ""))
        item.setString(html, forType: .html)
        if let attributed = DocumentExporter.attributedString(fromHTML: html) {
            if let rtfData = DocumentExporter.rtfData(from: attributed) {
                item.setData(rtfData, forType: .rtf)
            }
            if let rtfdData = DocumentExporter.rtfdData(from: attributed) {
                item.setData(rtfdData, forType: .rtfd)
            }
        }
        item.setString(tsv, forType: .tabularText)
        item.setString(markdown, forType: .swashMarkdown)
        item.setString(markdown, forType: .string)

        return pasteboard.writeObjects([item])
    }
    #else
    @discardableResult
    static func copy(_ cells: Set<InteractiveTableView.CellIndex>, from data: MarkdownTableData,
                     flavor: MarkdownFlavor = .github,
                     to pasteboard: UIPasteboard = .general) -> Bool {
        guard let markdown = data.markdownSubtable(for: cells),
              let tsv = data.tsvString(for: cells) else { return false }

        var item: [String: Any] = [:]
        item[EditorClipboard.swashMarkdownType] = Data(markdown.utf8)
        item[UTType.utf8PlainText.identifier] = markdown
        item[UTType.tabSeparatedText.identifier] = tsv
        let html = DocumentExporter.clipboardHTML(for: markdown, flavor: flavor)
        if let htmlData = html.data(using: .utf8) {
            item[UTType.html.identifier] = htmlData
        }
        if let rtfData = DocumentExporter.rtfData(from: html) {
            item[UTType.rtf.identifier] = rtfData
        }

        pasteboard.setItems([item])
        return true
    }
    #endif
}

// MARK: - Previews

#Preview("Interactive Table - Live Editing") {
    @Previewable @State var tableData = MarkdownTableData(
        headers: ["Product", "Category", "Price"],
        alignments: [.left, .center, .right],
        rows: [
            ["Laptop", "Electronics", "$999"],
            ["Coffee Mug", "Home", "$15"],
            ["Notebook", "Stationery", "$8"]
        ]
    )
    InteractiveTableView(
        tableData: tableData,
        flavor: .github,
        isEditable: true,
        onChange: { updated in
            tableData = updated
        }
    )
    .padding()
}

/// A table in a document being read: read-only, at the size it has while editable (its column
/// menus and footer keep their room), so entering writing doesn't move the text. Clicking a cell
/// moves the document into writing (`onRequestEditing`) and starts editing that cell.
#Preview("Interactive Table - Reading", traits: .sizeThatFitsLayout) {
    @Previewable @State var isEditable = false
    VStack(alignment: .leading) {
        Toggle("Writing", isOn: $isEditable)
        InteractiveTableView(
            tableData: MarkdownTableData(
                headers: ["Product", "Price"],
                alignments: [.left, .right],
                rows: [["Laptop", "$999"], ["Coffee Mug", "$15"]]
            ),
            flavor: .github,
            isEditable: isEditable,
            reservesEditingSpace: true,
            onRequestEditing: {
                isEditable = true
                return true
            }
        )
    }
    .padding()
}

/// A table wider than the space it has, as in a narrow Mac editor: the widest columns narrow and
/// their cells wrap. Drag the slider to see the columns re-fit, as they do when the window resizes.
#Preview("Interactive Table - Fitted to Width", traits: .sizeThatFitsLayout) {
    @Previewable @State var width: CGFloat = 420
    VStack(alignment: .leading) {
        Slider(value: $width, in: 260...900) { Text("Width") }
        InteractiveTableView(
            tableData: MarkdownTableData(
                headers: ["Feature", "Description", "Status"],
                alignments: [.left, .left, .center],
                rows: [
                    ["Wrapping", "Cells wrap their text instead of scrolling sideways when the table is wider than the window", "Done"],
                    ["Tab", "Moves to the next cell", "Done"]
                ]
            ),
            flavor: .github,
            availableWidth: width
        )
        .frame(width: width, alignment: .leading)
    }
    .padding()
}

#Preview("Interactive Table - Dark Mode") {
    InteractiveTableView(
        tableData: MarkdownTableData(
            headers: ["Feature", "Status"],
            alignments: [.left, .center],
            rows: [["Dynamic Previews", "Adopted"]]
        ),
        flavor: .github
    )
    .padding()
    .preferredColorScheme(.dark)
}
