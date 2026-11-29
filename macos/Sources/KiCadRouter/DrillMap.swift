// Ported from KiCad 10.0.8: pcbnew/exporters/gendrill_writer_base.cpp (GENDRILL_WRITER_BASE::CreateMapFilesSet,
// genDrillMapFile and plotDrillMarks: a drill map, the board's outline with a mark for each hole by its tool and the
// list of tools under it, as `kicad-cli pcb export drill --generate-map` writes it), pcbnew/board.cpp
// (BOARD::ComputeBoundingBox of the board's edges) and common/eda_shape.cpp (EDA_SHAPE::getBoundingBox and
// computeArcBBox).
// Copyright (C) 1992-2017 Jean_Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation

extension ExcellonWriter {
    /// The format of a drill map (--map-format)
    public enum MapFormat: String, Sendable { case pdf, svg }

    /// EDA_SHAPE::getBoundingBox: a drawing's box, half its pen out; nil for a curve, whose box the port does not make
    static func shapeBox(_ s: PlotBoard.ShapeItem) -> IBox? {
        let d = s.drawing
        var box: IBox
        switch d.kind {
        case .rect, .segment:
            box = IBox(d.start, d.end)
        case .circle:
            let r = d.radius
            box = IBox(minX: d.start.x - r, minY: d.start.y - r, maxX: d.start.x + r, maxY: d.start.y + r)
        case .arc:
            // computeArcBBox: its ends, the centre where it is filled, and the circle's extremes it passes
            box = IBox(d.start, d.end)
            if d.filled || s.hatchedFill { box.merge(d.center) }
            let r = KiMath.round(min(d.center.distance(d.start), Double(Int32.max) / 2))
            let radius = max(1, r)
            var t1 = EDAAngle(DPoint(d.start - d.center)), t2 = EDAAngle(DPoint(d.end - d.center))
            if t2 == t1 { t2 = t1 + .a360 }
            while t2 < t1 { t2 += .a360 }
            t1 = t1.normalized
            t2 = t2.normalized
            let c = d.center
            let right = IPoint(c.x + radius, c.y), down = IPoint(c.x, c.y + radius)
            let left = IPoint(c.x - radius, c.y), up = IPoint(c.x, c.y - radius)
            if t2 > t1 {
                if t1 < .zero && t2 > .zero { box.merge(right) }
                if t1 < .a90 && t2 > .a90 { box.merge(down) }
                if t1 < .a180 && t2 > .a180 { box.merge(left) }
                if t1 < .a270 && t2 > .a270 { box.merge(up) }
            } else {
                if t1 < .zero || t2 > .zero { box.merge(right) }
                if t1 < .a90 || t2 > .a90 { box.merge(down) }
                if t1 < .a180 || t2 > .a180 { box.merge(left) }
                if t1 < .a270 || t2 > .a270 { box.merge(up) }
            }
        case .poly:
            let points = d.chain?.points ?? d.poly
            guard let b = IBox(points: points) else { return IBox(.zero, .zero).inflated(max(0, d.width) / 2) }
            box = b
        case .bezier:
            return nil
        }
        return box.inflated(max(0, d.width) / 2)
    }

    /// The board's drawings on Edge.Cuts and its footprints', board's first (what GetBoardEdgesBoundingBox and the
    /// map draw)
    static func edgeShapes(_ board: PlotBoard) -> [(shape: PlotBoard.ShapeItem, footprint: PlotBoard.Footprint?)] {
        var out: [(shape: PlotBoard.ShapeItem, footprint: PlotBoard.Footprint?)] = []
        for item in board.drawings {
            if case .shape(let s) = item, s.layer == 25 { out.append((s, nil)) }
        }
        for fp in board.footprints {
            for item in fp.graphics {
                if case .shape(let s) = item, s.layer == 25 { out.append((s, fp)) }
            }
        }
        return out
    }

    /// The name of a span's drill map: its drill file's, "-drl_map" after it
    func mapFileName(_ board: PlotBoard, _ span: Span, npth: Bool, format: MapFormat) -> String {
        let drill = fileName(board, span, npth: npth)
        return String(drill.dropLast(4)) + "-drl_map." + format.rawValue
    }

    /// genDrillMapFile: one span's drill map on an A4 page, the board scaled to fit 60% of its height, its outline,
    /// each hole's mark (its tool's), each slot's outline, and the list of tools below. The SVG's text, or the PDF's
    /// bytes.
    func drillMap(_ board: PlotBoard, _ span: Span, npth: Bool, format: MapFormat, fileName: String, compressed: Bool = true)
        -> (svg: String?, pdf: [UInt8]?) {
        let (holes, tools) = self.holes(board, span, npth: npth)
        let edges = Self.edgeShapes(board)
        var bbox: IBox?
        for e in edges {
            guard let b = Self.shapeBox(e.shape) else {
                board.unsupported.insert("a curve on the board's edge, in a drill map")
                continue
            }
            if bbox == nil { bbox = b } else { bbox!.merge(b) }
        }
        let box = bbox ?? IBox(.zero, .zero)
        let page = PlotPage()
        let pageSizeIU = page.sizeIU
        let margin = 10_000_000
        let xScale = Double(pageSizeIU.x - 2 * margin) / Double(box.width)
        let yPageSize = KiMath.round(Double(pageSizeIU.y) * 0.6)
        let yScale = Double(yPageSize - margin) / Double(box.height)
        var scale = min(xScale, yScale)
        scale = min(scale, 3.0)
        let centre = box.center
        let offset = IPoint(KiMath.round(Double(centre.x) - (Double(pageSizeIU.x) / 2.0) / scale),
                            KiMath.round(Double(centre.y) - (Double(yPageSize) / 2.0) / scale))
        let bottomLimit = Int(Double(pageSizeIU.y - margin) / min(scale, 1.0))
        let plotter: Plotter
        var svg: SVGPlotter?, pdf: PDFPlotter?
        switch format {
        case .svg:
            let p = SVGPlotter()
            p.date = date
            p.timeZone = timeZone
            svg = p
            plotter = p
        case .pdf:
            let p = PDFPlotter()
            p.date = date
            p.timeZone = timeZone
            p.compressed = compressed
            pdf = p
            plotter = p
        }
        plotter.fileName = fileName
        plotter.pageSizeMils = page.sizeMils
        plotter.setViewport(offset: offset, iusPerDecimil: 2540, scale: scale, mirror: false)
        plotter.creator = "PCBNEW"
        plotter.colorMode = false
        plotter.defaultPenWidth = 200_000
        plotter.startPlot(pageNumber: "1")
        // (the edges' drawings as drawings on User.Drawings, with the plot's default options)
        var items = BoardItemsPlotter(plotter, board, BoardPlotOptions())
        items.layerMask = [17]
        for e in edges {
            var s = e.shape
            s.layer = 17
            s.layerSet = [17]
            items.plotShape(s, footprint: e.footprint)
        }
        let textMargin = 2_000_000
        plotter.setCurrentLineWidth(-1)
        // plotDrillMarks
        func markerPen(_ diameter: Int) -> Int { max(diameter / 10, 100_000) }
        for hole in holes {
            plotter.setCurrentLineWidth(markerPen(hole.diameter))
            plotter.marker(hole.position, diameter: hole.diameter, shapeID: hole.toolReference - 1)
            if hole.shape != 0 { plotter.thickOval(hole.position, size: hole.size, orient: hole.orientation, width: 100_000, nil) }
        }
        plotter.setCurrentLineWidth(Plotter.useDefaultLineWidth)
        // the list of tools
        let charSize = 2_000_000
        let charScale = min(1.0, 1.0 / scale)
        let textWidth = KiMath.round(Double(charSize) * charScale / 10.0)
        var intervalle = KiMath.round(Double(charSize) * charScale) + textWidth
        var plotX = KiMath.round(Double(box.minX) + Double(textMargin) * charScale)
        var plotY = box.maxY + intervalle
        var attrs = StrokeFont.Attributes()
        attrs.strokeWidth = textWidth
        attrs.size = IPoint(KiMath.round(Double(charSize) * charScale), KiMath.round(Double(charSize) * charScale))
        attrs.hAlign = -1
        attrs.vAlign = 0
        plotter.plotText(IPoint(plotX, plotY), Array("Drill Map:".unicodeScalars), attrs, nil, color: .unspecified)
        var maxLineLength = 0
        for (ii, tool) in tools.enumerated() {
            let total = holes.filter { $0.toolReference == ii + 1 }.count
            let ovals = holes.filter { $0.toolReference == ii + 1 && $0.shape != 0 }.count
            if total == 0 { continue }
            plotY += intervalle
            if bottomLimit != 0 && plotY + intervalle > bottomLimit {
                plotY = box.maxY + intervalle
                plotX += maxLineLength + 10_000_000
                maxLineLength = 0
            }
            var plotDiam = tool.diameter
            plotDiam = min(plotDiam, KiMath.round(Double(charSize) * charScale))
            let x = KiMath.round(Double(plotX) - Double(textMargin) * charScale - Double(plotDiam) / 2.0)
            let y = KiMath.round(Double(plotY) + Double(charSize) * charScale)
            plotter.setCurrentLineWidth(markerPen(plotDiam))
            plotter.marker(IPoint(x, y), diameter: plotDiam, shapeID: ii)
            plotter.setCurrentLineWidth(-1)
            var msg = String(format: "%3.3fmm / %2.4f\" ", Double(tool.diameter) / 1_000_000.0, Double(tool.diameter) * 0.001 / 25_400.0)
            var extra = ""
            if tool.attribute == .padCastellated {
                extra += ", castellated"
            } else if tool.attribute == .padPressFit {
                extra += ", press-fit"
            }
            if total == 1 && ovals == 0 {
                msg += "(1 hole\(extra))"
            } else if total == 1 {
                msg += "(1 slot\(extra))"
            } else if ovals == 0 {
                msg += "(\(total) holes\(extra))"
            } else if ovals == 1 {
                msg += "(\(total - 1) holes + 1 slot\(extra))"
            } else {
                msg += "(\(total - ovals) holes + \(ovals) slots\(extra))"
            }
            if tool.notPlated { msg += " (not plated)" }
            plotter.plotText(IPoint(plotX, y), Array(msg.unicodeScalars), attrs, nil, color: .unspecified)
            intervalle = KiMath.round((Double(charSize) * charScale + Double(textWidth)) * 1.2)
            let least = Double(plotDiam) + 1_000_000.0 / scale + Double(textWidth)
            if Double(intervalle) < least { intervalle = Int(least) }
            let textLength = Int(Double(msg.unicodeScalars.count) * (Double(charSize) * charScale + Double(textWidth)))
            maxLineLength = max(maxLineLength, textLength + plotDiam)
        }
        plotter.endPlot()
        return (svg?.output, pdf?.file)
    }

    /// CreateMapFilesSet: a drill map for each drill file, each one's name and its SVG's text or PDF's bytes
    public func mapFiles(_ board: PlotBoard, format: MapFormat, compressed: Bool = true) -> [(name: String, data: Data)] {
        var spans = Self.uniqueLayerPairs(board)
        if !mergePTHNPTH { spans.append(Span(top: 0, bottom: 2, nonPlatedFile: true)) }
        var out: [(name: String, data: Data)] = []
        for span in spans {
            let npth = mergePTHNPTH ? false : span.nonPlatedFile
            let (holes, _) = self.holes(board, span, npth: npth)
            guard !holes.isEmpty || npth || span.isThrough else { continue }
            let name = mapFileName(board, span, npth: npth, format: format)
            let made = drillMap(board, span, npth: npth, format: format, fileName: name, compressed: compressed)
            if let text = made.svg { out.append((name, Data(text.utf8))) }
            if let bytes = made.pdf { out.append((name, Data(bytes))) }
        }
        return out
    }
}
