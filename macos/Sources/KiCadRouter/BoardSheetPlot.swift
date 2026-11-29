// Ported from KiCad 10.0.8: pcbnew/pcb_plotter.cpp (PCB_PLOTTER::Plot: the page fitted to the board, a layer plotted
// with the layers that go on every plot, a PDF's pages), pcbnew/plot_board_layers.cpp (PlotBoardLayers,
// initializePlotter, StartPlotBoard, setupPlotterNewPDFPage, plotPdfBackground and FillNegativeKnockout for the
// formats that are not Gerber), pcbnew/plot_brditems_plotter.cpp (BRDITEMS_PLOTTER::PlotDrillMarks and
// plotOneDrillMark), pcbnew/pcbnew_jobs_handler.cpp (JobExportSvg and JobExportPdf, as `kicad-cli pcb export svg` and
// `pdf` run them), common/page_info.cpp with include/page_info.h (PAGE_INFO: the page's size), pcbnew/pcb_io/
// kicad_sexpr/pcb_io_kicad_sexpr_parser.cpp (parsePAGE_INFO and parseTITLE_BLOCK), common/settings/
// builtin_color_themes.h (the colours of KiCad's default theme) and common/advanced_config.cpp (the size of a small
// drill mark).
// Copyright (C) 1992-2023 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// The colours a board's layers are plotted in (COLOR_SETTINGS, as far as plotting asks): by KiCad's layer id
public struct PlotColors: Sendable {
    public var layers: [Int: PlotColor] = [:]
    /// LAYER_DRAWINGSHEET: the page's frame and title block
    public var drawingSheet = PlotColor.css(200, 114, 171)

    /// COLOR_SETTINGS::GetColor: a layer's colour, none where the theme has none for it
    public func color(_ layer: Int) -> PlotColor { layers[layer] ?? .unspecified }

    /// KiCad's default theme (s_defaultTheme of builtin_color_themes.h: "KiCad Default"), which `kicad-cli` plots with
    /// where it is given no other
    public static let kicadDefault: PlotColors = {
        var c = PlotColors()
        let copper: [(Int, Int, Int)] = [
            (127, 200, 127), (206, 125, 44), (79, 203, 203), (219, 98, 139), (167, 165, 198), (40, 204, 217), (232, 178, 167),
            (242, 237, 161), (141, 203, 129), (237, 124, 51), (91, 195, 235), (247, 111, 142), (167, 165, 198), (40, 204, 217),
            (232, 178, 167), (242, 237, 161), (237, 124, 51), (91, 195, 235), (247, 111, 142), (167, 165, 198), (40, 204, 217),
            (232, 178, 167), (242, 237, 161), (237, 124, 51), (91, 195, 235), (247, 111, 142), (167, 165, 198), (40, 204, 217),
            (232, 178, 167), (242, 237, 161)]
        c.layers[0] = .css(200, 52, 52)
        for (i, rgb) in copper.enumerated() { c.layers[4 + 2 * i] = .css(rgb.0, rgb.1, rgb.2) }
        c.layers[2] = .css(77, 127, 196)
        c.layers[11] = .css(0, 0, 132)
        c.layers[9] = .css(132, 0, 132)
        c.layers[15] = .css(0, 194, 194, 0.9)
        c.layers[13] = .css(180, 160, 154, 0.9)
        c.layers[7] = .css(232, 178, 167)
        c.layers[5] = .css(242, 237, 161)
        c.layers[3] = .css(2, 255, 238, 0.4)
        c.layers[1] = .css(216, 100, 255, 0.4)
        c.layers[17] = .css(194, 194, 194)
        c.layers[19] = .css(89, 148, 220)
        c.layers[21] = .css(180, 219, 210)
        c.layers[23] = .css(216, 200, 82)
        c.layers[25] = .css(208, 210, 205)
        c.layers[27] = .css(255, 38, 226)
        c.layers[29] = .css(38, 233, 255)
        c.layers[31] = .css(255, 38, 226)
        c.layers[33] = .css(88, 93, 132)
        c.layers[35] = .css(175, 175, 175)
        // (User.1 to User.45: four colours in turn, but for User.9)
        let user: [(Int, Int, Int)] = [(194, 194, 194), (89, 148, 220), (180, 219, 210), (216, 200, 82)]
        for n in 1...45 {
            let rgb = n == 9 ? (232, 178, 167) : user[(n - 1) % 4]
            c.layers[37 + 2 * n] = .css(rgb.0, rgb.1, rgb.2)
        }
        return c
    }()
}

/// The page a board is drawn on (PAGE_INFO): its size in mils, as KiCad keeps it
public struct PlotPage: Sendable, Equatable {
    /// "A4", "A3"… "User"
    public var type = "A4"
    public var sizeMils = DPoint(11693, 8268)
    public var portrait = false

    public init() {}

    /// The standard sizes, on their sides (standardPageSizes; the metric ones' millimetres as whole mils)
    static func standardSize(_ type: String) -> (name: String, size: DPoint)? {
        func mm(_ x: Double, _ y: Double) -> DPoint {
            DPoint(Double(KiMath.round(x * 1000.0 / 25.4)), Double(KiMath.round(y * 1000.0 / 25.4)))
        }
        let sizes: [(String, DPoint)] = [
            ("A5", mm(210, 148)), ("A4", mm(297, 210)), ("A3", mm(420, 297)), ("A2", mm(594, 420)), ("A1", mm(841, 594)),
            ("A0", mm(1189, 841)), ("A", DPoint(11000, 8500)), ("B", DPoint(17000, 11000)), ("C", DPoint(22000, 17000)),
            ("D", DPoint(34000, 22000)), ("E", DPoint(44000, 34000)), ("GERBER", DPoint(32000, 32000)),
            ("User", DPoint(17000, 11000)), ("USLetter", DPoint(11000, 8500)), ("USLegal", DPoint(14000, 8500)),
            ("USLedger", DPoint(17000, 11000))]
        return sizes.first { $0.0.lowercased() == type.lowercased() }.map { (name: $0.0, size: $0.1) }
    }

    /// parsePAGE_INFO: (paper "A4"), (paper "A3" portrait), (paper "User" 150 100)
    init?(_ node: SExpr?) {
        guard let node else { return }
        guard let name = node.text(at: 0), let standard = Self.standardSize(name) else { return nil }
        type = standard.name
        sizeMils = standard.size
        portrait = sizeMils.y > sizeMils.x
        if type == "User" {
            let width = min(max(node.number(at: 1) ?? 0, 25.4), 48000 * 0.0254)
            let height = min(max(node.number(at: 2) ?? 0, 25.4), 48000 * 0.0254)
            setWidthMils(width * 1000 / 25.4)
            setHeightMils(height * 1000 / 25.4)
        }
        if node.arguments.contains(where: { $0.kind == .symbol && $0.text == "portrait" }), !portrait {
            swap(&sizeMils.x, &sizeMils.y)
            portrait = true
        }
    }

    public mutating func setWidthMils(_ width: Double) {
        guard sizeMils.x != width else { return }
        sizeMils.x = max(width, 10)
        type = "User"
        portrait = sizeMils.y > sizeMils.x
    }

    public mutating func setHeightMils(_ height: Double) {
        guard sizeMils.y != height else { return }
        sizeMils.y = max(height, 10)
        type = "User"
        portrait = sizeMils.y > sizeMils.x
    }

    /// GetSizeIU( pcbIUScale.IU_PER_MILS ): the size in the board's units, cut to whole ones
    var sizeIU: IPoint { IPoint(Int(25400.0 * sizeMils.x), Int(25400.0 * sizeMils.y)) }
}

extension PlotBoard {
    /// The board's page (BOARD::GetPageSettings): A4 where its file names none
    var page: PlotPage {
        if let page = PlotPage(board.root["paper"] ?? board.root["page"]) { return page }
        unsupported.insert("a page size the port does not know")
        return PlotPage()
    }

    /// GetBoardPolygonOutlines( outlines, false ): the box round the board's outline, nil where it has none that can
    /// be made
    func outlineBox() -> IBox? {
        var outlines = PolySet()
        var errors: [BoardDRC.OutlineError]?
        guard drc.buildBoardPolygonOutlines(drc.edgeCuts(), maxError: maxError, &outlines, &errors) else { return nil }
        outlines.simplify()
        var box: IBox?
        for polygon in outlines.polygons {
            for chain in polygon where chain.pointCount > 0 {
                if box == nil { box = chain.bbox } else { box!.merge(chain.bbox) }
            }
        }
        return box
    }
}

extension BoardItemsPlotter {
    /// plotOneDrillMark
    func plotOneDrillMark(oblong: Bool, _ pos: IPoint, drill: IPoint, padSize: IPoint, orientation: EDAAngle, smallDrill: Int) {
        var drillSize = drill
        if smallDrill != 0 && !oblong { drillSize.x = min(smallDrill, drillSize.x) }
        // (std::clamp of a value between 1 and one less than the pad)
        func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int { v < lo ? lo : hi < v ? hi : v }
        drillSize.x = clamp(drillSize.x, 1, padSize.x - 1)
        if oblong {
            drillSize.y = clamp(drillSize.y, 1, padSize.y - 1)
            plotter.flashPadOval(pos, size: drillSize, orient: orientation, nil)
        } else {
            plotter.flashPadCircle(pos, diameter: drillSize.x, nil)
        }
    }

    /// PlotDrillMarks: the holes of the vias and pads drawn in white over what was plotted (or in black where a pad is
    /// no bigger than its hole on the layers plotted)
    func plotDrillMarks() {
        // (ADVANCED_CFG's m_SmallDrillMarkSize: 0.35 mm)
        let smallDrill = options.drillMarks == .small ? BoardWorld.iuScaled(0.35) : 0
        plotter.setColor(.white)
        for via in board.tracks where via.kind == .via {
            if via.layerSet.isDisjoint(with: layerMask) { continue }
            plotOneDrillMark(oblong: false, via.start, drill: IPoint(via.drill, 0), padSize: IPoint(via.width, 0),
                             orientation: .zero, smallDrill: smallDrill)
        }
        for fp in board.footprints {
            for pad in fp.pads {
                let p = pad.pad
                if p.drill.x == 0 { continue }
                plotter.setColor(.black)
                // (in the order of the layers' ids, as an LSET goes through them)
                for layer in layerMask.sorted() where pad.layerSet.contains(layer) {
                    if p.size.x > p.drill.x || p.size.y > p.drill.y {
                        plotter.setColor(.white)
                        break
                    }
                }
                plotOneDrillMark(oblong: p.drill.x != p.drill.y, p.pos, drill: p.drill, padSize: p.size,
                                 orientation: p.orientation, smallDrill: smallDrill)
            }
        }
        plotter.setColor(.black)
    }
}

extension BoardPlot {
    /// DEFAULT_SMALL_DRILL and the rest of initializePlotter: the plotter's page, viewport and colours set for a board
    static func initializePlotter(_ plotter: Plotter, _ board: PlotBoard, page: PlotPage, auxOrigin: IPoint,
                                  options: BoardPlotOptions, mirror: Bool) {
        let offset = options.useAuxOrigin ? auxOrigin : IPoint.zero
        plotter.pageSizeMils = page.sizeMils
        plotter.setViewport(offset: offset, iusPerDecimil: 2540, scale: 1, mirror: mirror)
        plotter.creator = "PCBNEW"
        plotter.colorMode = !options.blackAndWhite
    }

    /// PlotBoardLayers: the layers one after another, then the marks where holes are
    static func plotBoardLayers(_ board: PlotBoard, _ plotter: Plotter, _ layers: [Int], _ options: BoardPlotOptions) {
        guard !layers.isEmpty else { return }
        var options = options
        if plotter.isGerber { options.drillMarks = .none }
        var items = BoardItemsPlotter(plotter, board, options)
        for layer in layers { items.plotOneBoardLayer(layer, isPrimaryLayer: layer == layers[0]) }
        if options.drillMarks != .none {
            items.layerMask = Set(layers)
            items.plotDrillMarks()
        }
    }

    /// The page and origin a plot is made with (PCB_PLOTTER::Plot): the board's page, or for an SVG file fitted to
    /// the board one the size of its outline, drawn from the outline's corner
    static func pageAndOrigin(_ board: PlotBoard, _ options: inout BoardPlotOptions, svg: Bool) -> (page: PlotPage, origin: IPoint) {
        var page = board.page
        var origin = board.auxOrigin
        if svg && options.svgFitPageToBoard {
            if let box = board.outlineBox() {
                page.setWidthMils(Double(box.width) / 25400.0)
                page.setHeightMils(Double(box.height) / 25400.0)
                options.useAuxOrigin = true
                origin = IPoint(box.minX, box.minY)
            } else {
                // (ComputeBoundingBox of everything on the board, which the port does not make)
                board.unsupported.insert("a page fitted to a board with no outline")
            }
        }
        return (page, origin)
    }

    /// The layers plotted of those asked for (their names in the board's file), in the order given: the first, then
    /// the others once each (getPlotSequence); none where the first is a copper layer the board does not have
    static func plotSequence(_ board: PlotBoard, _ layers: [Int]) -> [Int] {
        guard let first = layers.first else { return [] }
        if PlotBoard.isCopper(first) && !board.enabledLayers.contains(first) { return [] }
        var out = [first]
        for layer in layers.dropFirst() where !out.contains(layer) { out.append(layer) }
        return out
    }

    /// One SVG file of `layers` (KiCad's ids, the first plotted first and the others over it) as `kicad-cli pcb export
    /// svg --mode-single --layers` writes it to a file named `fileName` (StartPlotBoard, PlotBoardLayers, EndPlot);
    /// nil where there is nothing to plot
    static func svg(_ board: PlotBoard, layers: [Int], options aOptions: BoardPlotOptions, fileName: String, date: Date,
                    timeZone: TimeZone, sheet: DrawingSheet.Context? = nil) -> String? {
        var options = aOptions
        let sequence = plotSequence(board, layers)
        guard let layer = sequence.first else { return nil }
        let (page, origin) = pageAndOrigin(board, &options, svg: true)
        let plotter = SVGPlotter()
        plotter.date = date
        plotter.timeZone = timeZone
        plotter.fileName = fileName
        // (the page's frame is not mirrored: the plotter set without, then again as asked)
        initializePlotter(plotter, board, page: page, auxOrigin: origin, options: options,
                          mirror: options.plotFrameRef ? false : options.mirror)
        plotter.startPlot()
        if options.plotFrameRef {
            var context = sheet ?? DrawingSheet.Context(board)
            context.page = page
            context.layerName = board.shownNames[layer] ?? ""
            context.sheetName = context.layerName
            context.pageNumber = "1"
            context.pageCount = 1
            DrawingSheet.plot(plotter, context, color: options.colors.drawingSheet)
            if options.mirror {
                initializePlotter(plotter, board, page: page, auxOrigin: origin, options: options, mirror: options.mirror)
            }
        }
        plotBoardLayers(board, plotter, sequence, options)
        plotter.endPlot()
        return plotter.output
    }

    /// The page's frame and title block (PlotDrawingSheet), drawn unmirrored: the plotter set without mirror for it
    /// where the plot is mirrored, and set back after
    static func plotFrame(_ plotter: Plotter, _ board: PlotBoard, page: PlotPage, origin: IPoint, options: BoardPlotOptions,
                          sheet: DrawingSheet.Context?, layer: Int, pageNumber: Int, pageCount: Int) {
        var context = sheet ?? DrawingSheet.Context(board)
        context.page = page
        context.layerName = board.shownNames[layer] ?? ""
        context.sheetName = context.layerName
        context.pageNumber = String(pageNumber)
        context.pageCount = pageCount
        if options.mirror {
            initializePlotter(plotter, board, page: page, auxOrigin: origin, options: options, mirror: false)
        }
        DrawingSheet.plot(plotter, context, color: options.colors.drawingSheet) { board.unsupported.insert($0) }
        if options.mirror {
            initializePlotter(plotter, board, page: page, auxOrigin: origin, options: options, mirror: true)
        }
    }

    /// A PDF file of `layers` as `kicad-cli pcb export pdf --layers` writes it (PCB_PLOTTER::Plot): with `multipage`
    /// (--mode-multipage) a page for each layer with `common` (--common-layers) plotted over it, else (--mode-single)
    /// one page, the first layer and the others over it; property popups and bookmarks left out
    /// (--no-property-popups). nil where there is nothing to plot.
    static func pdf(_ board: PlotBoard, layers: [Int], common: [Int] = [], multipage: Bool = false, options aOptions: BoardPlotOptions,
                    fileName: String, date: Date, timeZone: TimeZone, compressed: Bool = true,
                    sheet: DrawingSheet.Context? = nil) -> [UInt8]? {
        let options = aOptions
        let toPlot = multipage ? layers : Array(layers.prefix(1))
        let commonLayers = multipage ? common : Array(layers.dropFirst())
        func skipped(_ layer: Int) -> Bool { PlotBoard.isCopper(layer) && !board.enabledLayers.contains(layer) }
        let pages = toPlot.filter { !skipped($0) }
        guard !pages.isEmpty else { return nil }
        let page = board.page
        let origin = board.auxOrigin
        let plotter = PDFPlotter()
        plotter.compressed = compressed
        plotter.date = date
        plotter.timeZone = timeZone
        plotter.fileName = fileName
        if let project = board.project, let vars = project["text_variables"] as? [String: Any] {
            plotter.author = vars["AUTHOR"] as? String ?? ""
            plotter.subject = vars["SUBJECT"] as? String ?? ""
        }
        let title = DrawingSheet.Context(board).title
        if title.contains("${") { board.unsupported.insert("a title with text variables") }
        for (n, layer) in pages.enumerated() {
            let pageNumber = n + 1
            let sequence = plotSequence(board, [layer] + commonLayers)
            let layerName = board.shownNames[layer] ?? ""
            if n == 0 {
                // StartPlotBoard
                initializePlotter(plotter, board, page: page, auxOrigin: origin, options: options,
                                  mirror: options.plotFrameRef ? false : options.mirror)
                plotter.startPlot(pageNumber: String(pageNumber), pageName: layerName)
                if options.plotFrameRef {
                    var unmirrored = options
                    unmirrored.mirror = false
                    plotFrame(plotter, board, page: page, origin: origin, options: unmirrored, sheet: sheet, layer: layer,
                              pageNumber: pageNumber, pageCount: pages.count)
                    if options.mirror {
                        initializePlotter(plotter, board, page: page, auxOrigin: origin, options: options, mirror: true)
                    }
                }
            } else {
                // setupPlotterNewPDFPage
                plotter.closePage()
                plotter.startPage(pageNumber: String(pageNumber), pageName: layerName)
                if options.plotFrameRef {
                    plotFrame(plotter, board, page: page, origin: origin, options: options, sheet: sheet, layer: layer,
                              pageNumber: pageNumber, pageCount: pages.count)
                }
            }
            plotter.title = title
            plotBoardLayers(board, plotter, sequence, options)
        }
        plotter.endPlot()
        return plotter.file
    }
}
