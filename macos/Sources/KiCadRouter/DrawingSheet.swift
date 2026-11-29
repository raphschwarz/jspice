// Ported from KiCad 10.0.8: common/plotters/common_plot_functions.cpp (PlotDrawingSheet: a page's frame and title
// block drawn into a plotter), common/drawing_sheet/drawing_sheet_default_description.cpp (KiCad's default drawing
// sheet), common/drawing_sheet/ds_data_item.cpp (DS_DATA_ITEM: where an item is from the page's corners, its repeats
// kept to the page, its pen; DS_DATA_ITEM_TEXT: its text, size and pen), common/drawing_sheet/ds_data_model.cpp
// (SetupDrawEnvironment), common/drawing_sheet/ds_draw_item.cpp (BuildDrawItemsList), common/drawing_sheet/
// ds_painter.cpp (BuildFullText: what a title block's ${…} stand for), common/title_block.cpp
// (TITLE_BLOCK::TextVarResolver) and common/eda_text.cpp (GetEffectiveTextPenWidth).
// Copyright (C) 1992-2018 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// KiCad's drawing sheet: the frame round a page with its title block, as PlotDrawingSheet draws KiCad's default one
public enum DrawingSheet {
    /// What the sheet's texts are made of (DS_DRAW_ITEM_LIST's settings and the board's TITLE_BLOCK)
    public struct Context {
        public var page = PlotPage()
        /// LAYER, SHEETNAME and SHEETPATH
        public var layerName = ""
        public var sheetName = ""
        public var sheetPath = ""
        public var pageNumber = "1"
        public var pageCount = 1
        /// The board file's name
        public var fileName = ""
        public var title = ""
        public var date = ""
        public var revision = ""
        public var company = ""
        /// COMMENT1 to COMMENT9
        public var comments = [String](repeating: "", count: 9)
        /// The project's text variables
        public var variables: [String: String] = [:]
        /// GetBaseVersion
        public var version = "10.0.8"
        /// What the texts have that the port does not make as KiCad does
        var unsupported: Set<String> = []

        /// The board's title block and its project's variables
        public init(_ board: PlotBoard) {
            fileName = board.fileName
            page = board.page
            if let block = board.board.root["title_block"] {
                title = block.value("title") ?? ""
                date = block.value("date") ?? ""
                revision = block.value("rev") ?? ""
                company = block.value("company") ?? ""
                for c in block.all("comment") {
                    if let n = c.number(at: 0).map({ Int($0) }), n >= 1, n <= 9 { comments[n - 1] = c.text(at: 1) ?? "" }
                }
            }
            if let vars = board.project?["text_variables"] as? [String: Any] {
                for (k, v) in vars { variables[k] = v as? String ?? "" }
            }
            let pro = board.project
            if let pcbnew = pro?["pcbnew"] as? [String: Any], let file = pcbnew["page_layout_descr_file"] as? String, !file.isEmpty {
                unsupported.insert("a drawing sheet of the project's own")
            }
        }

        /// BuildFullText: a text of the sheet with what its ${…} stand for
        func fullText(_ base: String) -> (text: String, unsupported: String?) {
            func resolve(_ token: [Unicode.Scalar], _ titleBlock: Bool) throws -> [Unicode.Scalar] {
                let name = String(String.UnicodeScalarView(token))
                var value: String?
                switch name {
                case "KICAD_VERSION": value = "KiCad E.D.A. " + version
                case "#": value = pageNumber
                case "##": value = String(pageCount)
                case "SHEETNAME": value = sheetName
                case "SHEETPATH": value = sheetPath
                case "FILENAME": value = (fileName as NSString).lastPathComponent
                case "PAPER": value = page.type
                case "LAYER": value = layerName
                case "VARIANT", "VARIANT_DESC": value = ""
                case "FILEPATH", "CURRENT_DATE", "CURRENT_TIME_HH_MM_SS", "CURRENT_TIME_LOCALE":
                    throw BoardText.Unsupported(reason: "a title block with the file's path or the day's date")
                default:
                    if titleBlock {
                        var own: String?
                        switch name {
                        case "ISSUE_DATE": own = date
                        case "REVISION": own = revision
                        case "TITLE": own = title
                        case "COMPANY": own = company
                        default:
                            if name.hasPrefix("COMMENT"), name.count == 8, let n = Int(name.suffix(1)), n >= 1 { own = comments[n - 1] }
                        }
                        if let own {
                            // (what the title block holds may have variables of its own: the project's, then the sheet's)
                            var text = try BoardText.expandTextVars(Array(own.unicodeScalars), depth: 0) { t in
                                let n = String(String.UnicodeScalarView(t))
                                if let v = variables[n] { return Array(v.unicodeScalars) }
                                return Array("${\(n)}".unicodeScalars)
                            }
                            if text == Array("${\(name)}".unicodeScalars) { return text }
                            text = try BoardText.expandTextVars(text, depth: 0) { try resolve($0, false) }
                            return text
                        }
                    }
                }
                if let value {
                    return try BoardText.expandTextVars(Array(value.unicodeScalars), depth: 0) { t in
                        let n = String(String.UnicodeScalarView(t))
                        if let v = variables[n] { return Array(v.unicodeScalars) }
                        return Array("${\(n)}".unicodeScalars)
                    }
                }
                if let v = variables[name] { return Array(v.unicodeScalars) }
                return Array("${\(name)}".unicodeScalars)
            }
            do {
                let out = try BoardText.expandTextVars(Array(base.unicodeScalars), depth: 0) { try resolve($0, true) }
                return (String(String.UnicodeScalarView(out)), nil)
            } catch let e as BoardText.Unsupported {
                return (base, e.reason)
            } catch {
                return (base, "a title block text")
            }
        }
    }

    enum Corner { case rb, rt, lb, lt }

    struct Point {
        var x: Double, y: Double
        var corner = Corner.rb
        init(_ x: Double, _ y: Double, _ corner: Corner = .rb) { (self.x, self.y, self.corner) = (x, y, corner) }
    }

    enum Kind { case line, rect, text(String) }

    /// An item of a drawing sheet's description (DS_DATA_ITEM): millimetres from a corner of the page inside its
    /// margins
    struct Item {
        var kind: Kind
        var start: Point
        var end = Point(0, 0)
        var repeatCount = 1
        var incrX = 0.0, incrY = 0.0
        /// A text's size (none: the sheet's own), and whether it is bold, italic and centred
        var size: DPoint?
        var bold = false, italic = false
        var centered = false
    }

    /// KiCad's default drawing sheet (defaultDrawingSheet): a text 1.5 mm high, lines and texts' lines 0.15 mm wide,
    /// margins of 10 mm
    static let defaultItems: [Item] = {
        func line(_ a: Point, _ b: Point, _ n: Int = 1, incrX: Double = 0, incrY: Double = 0) -> Item {
            Item(kind: .line, start: a, end: b, repeatCount: n, incrX: incrX, incrY: incrY)
        }
        func text(_ t: String, _ p: Point, size: DPoint? = nil, bold: Bool = false, italic: Bool = false, centered: Bool = false,
                  _ n: Int = 1, incrX: Double = 0, incrY: Double = 0) -> Item {
            Item(kind: .text(t), start: p, repeatCount: n, incrX: incrX, incrY: incrY, size: size, bold: bold, italic: italic,
                 centered: centered)
        }
        let small = DPoint(1.3, 1.3)
        return [
            Item(kind: .rect, start: Point(110, 34), end: Point(2, 2)),
            Item(kind: .rect, start: Point(0, 0, .lt), end: Point(0, 0), repeatCount: 2, incrX: 2, incrY: 2),
            line(Point(50, 2, .lt), Point(50, 0, .lt), 30, incrX: 50),
            text("1", Point(25, 1, .lt), size: small, 100, incrX: 50),
            line(Point(50, 2, .lb), Point(50, 0, .lb), 30, incrX: 50),
            text("1", Point(25, 1, .lb), size: small, 100, incrX: 50),
            line(Point(0, 50, .lt), Point(2, 50, .lt), 30, incrY: 50),
            text("A", Point(1, 25, .lt), size: small, centered: true, 100, incrY: 50),
            line(Point(0, 50, .rt), Point(2, 50, .rt), 30, incrY: 50),
            text("A", Point(1, 25, .rt), size: small, centered: true, 100, incrY: 50),
            text("Date: ${ISSUE_DATE}", Point(87, 6.9)),
            line(Point(110, 5.5), Point(2, 5.5)),
            text("${KICAD_VERSION}", Point(109, 4.1)),
            line(Point(110, 8.5), Point(2, 8.5)),
            text("Rev: ${REVISION}", Point(24, 6.9), bold: true),
            text("Size: ${PAPER}", Point(109, 6.9)),
            text("Id: ${#}/${##}", Point(24, 4.1)),
            line(Point(110, 12.5), Point(2, 12.5)),
            text("Title: ${TITLE}", Point(109, 10.7), size: DPoint(2, 2), bold: true, italic: true),
            text("File: ${FILENAME}", Point(109, 14.3)),
            line(Point(110, 18.5), Point(2, 18.5)),
            text("Sheet: ${SHEETPATH}", Point(109, 17)),
            text("${COMPANY}", Point(109, 20), bold: true),
            text("${COMMENT1}", Point(109, 23)),
            text("${COMMENT2}", Point(109, 26)),
            text("${COMMENT3}", Point(109, 29)),
            text("${COMMENT4}", Point(109, 32)),
            line(Point(90, 8.5), Point(90, 5.5)),
            line(Point(26, 8.5), Point(26, 2)),
        ]
    }()

    /// IncrementLabel: a repeated label's text, `n` on from its first ("1", "2"… or "A", "B"…)
    static func incremented(_ base: String, _ n: Int) -> String {
        if let v = Int(base) { return String(v + n) }
        if base.unicodeScalars.count == 1, let c = base.unicodeScalars.first, c.value >= 65, c.value <= 90 {
            // (letters go on to two after the last: z, aa, ab…)
            var index = Int(c.value) - 65 + n
            var out = ""
            repeat {
                out = String(UnicodeScalar(UInt8(65 + index % 26))) + out
                index = index / 26 - 1
            } while index >= 0
            return out
        }
        return base
    }

    /// PlotDrawingSheet: the default drawing sheet drawn into `plotter` (set for the page, not mirrored) with the
    /// title block's texts of `context`, in `color` (black where the plot has no colours)
    static func plot(_ plotter: Plotter, _ context: Context, color: PlotColor, unsupported: ((String) -> Void)? = nil) {
        for u in context.unsupported { unsupported?(u) }
        let iusPerMil = plotter.iusPerDecimil * 10.0
        var plotColor = plotter.colorMode ? color : PlotColor.black
        if plotColor == .unspecified { plotColor = PlotColor(132.0 / 255.0, 0, 0) }
        let defaultPen = plotter.defaultPenWidth
        // SetupDrawEnvironment
        let milsToMM = 25.4 / 1000
        let unitsToIU = iusPerMil / milsToMM
        let lt = DPoint(10, 10)
        let rb = DPoint(context.page.sizeMils.x * milsToMM - 10, context.page.sizeMils.y * milsToMM - 10)
        func position(_ p: Point, _ item: Item, _ ii: Int) -> DPoint {
            let pos = DPoint(p.x + item.incrX * Double(ii), p.y + item.incrY * Double(ii))
            switch p.corner {
            case .rb: return DPoint(rb.x - pos.x, rb.y - pos.y)
            case .rt: return DPoint(rb.x - pos.x, lt.y + pos.y)
            case .lb: return DPoint(lt.x + pos.x, rb.y - pos.y)
            case .lt: return DPoint(lt.x + pos.x, lt.y + pos.y)
            }
        }
        func iu(_ p: DPoint) -> IPoint { IPoint(KiMath.round(p.x * unitsToIU), KiMath.round(p.y * unitsToIU)) }
        /// IsInsidePage: a repeat kept while it is on the page (the page inside its margins, grown to hold the first)
        func insidePage(_ item: Item, _ ii: Int) -> Bool {
            var minX = min(lt.x, rb.x), minY = min(lt.y, rb.y), maxX = max(lt.x, rb.x), maxY = max(lt.y, rb.y)
            func merge(_ p: DPoint) {
                minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
            }
            func contains(_ p: DPoint) -> Bool { p.x >= minX && p.y >= minY && p.x <= maxX && p.y <= maxY }
            merge(position(item.start, item, 0))
            if case .text = item.kind {} else {
                merge(position(item.end, item, 0))
                if !contains(position(item.end, item, ii)) { return false }
            }
            return contains(position(item.start, item, ii))
        }
        let linePen = KiMath.round(0.15 * unitsToIU)
        for item in defaultItems {
            switch item.kind {
            case .line, .rect:
                let pen = linePen == 0 ? defaultPen : linePen
                for j in 0..<item.repeatCount {
                    if j > 0 && !insidePage(item, j) { continue }
                    let start = iu(position(item.start, item, j)), end = iu(position(item.end, item, j))
                    plotter.setColor(plotColor)
                    plotter.setCurrentLineWidth(max(pen, defaultPen))
                    plotter.moveTo(start)
                    if case .rect = item.kind {
                        plotter.lineTo(IPoint(end.x, start.y))
                        plotter.lineTo(IPoint(end.x, end.y))
                        plotter.lineTo(IPoint(start.x, end.y))
                        plotter.finishTo(start)
                    } else {
                        plotter.finishTo(end)
                    }
                }
            case .text(let base):
                var (full, problem) = context.fullText(base)
                if let problem { unsupported?(problem) }
                if full.contains("\\") || full.contains("\n") { unsupported?("a title block text of several lines") }
                let sizeMM = item.size ?? DPoint(1.5, 1.5)
                let size = IPoint(KiMath.round(sizeMM.x * unitsToIU), KiMath.round(sizeMM.y * unitsToIU))
                var pen = KiMath.round(0.15 * unitsToIU)
                if pen == 0 { pen = defaultPen }
                if item.bold { pen = KiMath.round(Double(min(size.x, size.y)) / 5.0) }
                for j in 0..<item.repeatCount {
                    if j > 0 && !insidePage(item, j) { continue }
                    let pos = iu(position(item.start, item, j))
                    // GetEffectiveTextPenWidth
                    var effective = pen
                    if effective <= 1 { effective = KiMath.round(Double(size.x) / (item.bold ? 5.0 : 8.0)) }
                    effective = min(effective, KiMath.round(Double(min(abs(size.x), abs(size.y))) * 0.25))
                    plotter.setColor(plotColor)
                    plotter.text(pos, color: plotColor, full, angle: .zero, size: size, hAlign: item.centered ? 0 : -1, vAlign: 0,
                                 penWidth: max(effective, defaultPen), italic: item.italic, bold: item.bold)
                    if item.repeatCount > 1 { full = incremented(base, j + 1) }
                }
            }
        }
    }
}
