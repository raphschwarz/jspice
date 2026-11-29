// Ported from KiCad 10.0.8: pcbnew/plot_brditems_plotter.cpp (BRDITEMS_PLOTTER: pads, texts, drawings, dimensions and
// zones drawn into a plotter, each with what it says of itself to a Gerber file), pcbnew/plot_board_layers.cpp
// (PlotBoardLayers, PlotOneBoardLayer, PlotStandardLayer, PlotSolderMaskLayer, GenerateLayerPoly, initializePlotter and
// StartPlotBoard: a layer plotted, its pads with their solder mask and paste margins, its vias, tracks and zones'
// fills), pcbnew/pcbplot.cpp (GetGerberProtelExtension, GetGerberFileFunctionAttribute, GetGerberFilePolarityAttribute,
// AddGerberX2Header and AddGerberX2Attribute: a Gerber file's name and header), pcbnew/pcb_plotter.cpp
// (PCB_PLOTTER::BuildPlotFileName and PlotJobToPlotOpts), pcbnew/pcb_plot_params.h (PCB_PLOT_PARAMS and its
// defaults), common/eda_text.cpp (EDA_TEXT::GetLinePositions), common/stroke_params.cpp (STROKE_PARAMS::Stroke: dashed
// and dotted lines), common/render_settings.cpp (the dashes', dots' and gaps' lengths), libs/kimath/src/geometry/
// geometry_utils.cpp (ClipLine), common/eda_shape.cpp (MakeEffectiveShapesForStroking) and
// pcbnew/pcbnew_jobs_handler.cpp (JobExportGerbers: the layers plotted, each to a file of its own, as `kicad-cli pcb
// export gerbers` plots them).
// Copyright (C) 1992-2023 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation
import KiCadKit

/// KiCad's plot options (PCB_PLOT_PARAMS), as `kicad-cli pcb export gerbers` sets them where it is told nothing else
public struct BoardPlotOptions: Sendable {
    public var plotReference = true
    public var plotValue = true
    public var plotFootprintText = true
    /// --subtract-soldermask
    public var subtractMaskFromSilk = false
    /// The extensions board houses know layers by (.gtl, .gbl…); KiCad's own (.gbr) with --no-protel-ext
    public var useProtelExtensions = true
    public var useX2Format = true
    public var includeNetlistInfo = true
    public var disableApertureMacros = false
    public var gerberPrecision = 6
    public var useAuxOrigin = false
    public var sketchPadsOnFabLayers = false
    public var hideDNPFootprintsOnFabLayers = false
    public var sketchDNPFootprintsOnFabLayers = false
    public var crossoutDNPFootprintsOnFabLayers = false
    public var sketchPadLineWidth = BoardWorld.iuScaled(0.1)
    /// Unplated holes' pads no bigger than their holes left off copper (set for a copper layer)
    var skipNPTHPads = false

    // What the drawings' formats (SVG and PDF) take, which a Gerber file has none of
    /// --mirror
    public var mirror = false
    /// --black-and-white
    public var blackAndWhite = false
    /// The page's frame and title block drawn (GetPlotFrameRef)
    public var plotFrameRef = false
    /// --drill-shape-opt: no marks where holes are, small ones, or the holes as they are (KiCad's own choice for
    /// these formats; a Gerber file never has them)
    public enum DrillMarks: Int, Sendable { case none = 0, small, full }
    public var drillMarks = DrillMarks.none
    /// --fit-page-to-board (SVG)
    public var svgFitPageToBoard = false
    /// The colours layers are drawn in (the colour theme)
    public var colors = PlotColors.kicadDefault

    public init() {}
}

/// KiCad's BRDITEMS_PLOTTER and the functions of plot_board_layers.cpp: a board's items of a layer drawn into a plotter
struct BoardItemsPlotter {
    let plotter: Plotter
    let board: PlotBoard
    var options: BoardPlotOptions
    var layerMask: Set<Int> = []

    var gerber: GerberPlotter? { plotter as? GerberPlotter }

    init(_ plotter: Plotter, _ board: PlotBoard, _ options: BoardPlotOptions) {
        (self.plotter, self.board, self.options) = (plotter, board, options)
    }

    func onLayerMask(_ layer: Int) -> Bool { layerMask.contains(layer) }
    var onCopperLayer: Bool { layerMask.contains(where: PlotBoard.isCopper) }
    var onExternalCopperLayer: Bool { layerMask.contains(0) || layerMask.contains(2) }
    var onSolderMaskLayer: Bool { layerMask.contains(1) || layerMask.contains(3) }
    var onSolderPasteLayer: Bool { layerMask.contains(13) || layerMask.contains(15) }

    /// BRDITEMS_PLOTTER::getColor: a layer's colour, light grey where it is white (which white paper would not show)
    func getColor(_ layer: Int) -> PlotColor {
        let color = options.colors.color(layer)
        return color == .white ? .lightGray : color
    }

    static func isFab(_ layer: Int) -> Bool { layer == 33 || layer == 35 }
    func hideDNPItems(_ layer: Int) -> Bool { options.hideDNPFootprintsOnFabLayers && Self.isFab(layer) }
    func crossoutDNPItems(_ layer: Int) -> Bool { options.crossoutDNPFootprintsOnFabLayers && Self.isFab(layer) }

    // MARK: - Pads (PlotPad)

    /// A pad as PlotStandardLayer changes it for a layer before it is plotted: its shape and size with the layer's
    /// margin, and, where it has become a polygon, the polygon in the pad's own coordinates
    struct PadShape {
        var pad: BoardWorld.Pad
        /// A round rectangle's corner radius where the plot sets it
        var cornerRadius: Int?
        /// The custom pad's pieces (its primitives' polygons, in the pad's own coordinates)
        var pieces: PolySet?

        /// PAD::SetRoundRectCornerRadius then GetRoundRectCornerRadius: the radius kept as a ratio of the shorter side
        mutating func setCornerRadius(_ radius: Int) {
            let minR = min(pad.size.x, pad.size.y)
            if minR > 0 { pad.roundRatio = min(max(Double(radius) / Double(minR), 0), 0.5) }
        }
    }

    func plotPad(_ shape: PadShape, _ source: PlotBoard.Pad, _ fp: PlotBoard.Footprint, layer: Int, color: PlotColor) {
        let p = shape.pad
        let shapePos = p.shapePos
        var metadata = PlotMetadata()
        metadata.componentReference = fp.reference
        if onCopperLayer {
            metadata.netAttributeType = PlotMetadata.netInfoPad | PlotMetadata.netInfoNet | PlotMetadata.netInfoComponent
            metadata.isCopper = true
            metadata.apertureAttribute = .conductor
            metadata.padName = source.number
            if !source.number.isEmpty { metadata.padPinFunction = source.pinFunction }
            metadata.netName = source.netName
            if p.attribute == .npth || source.number.isEmpty { metadata.notInNet = true }
            if !onExternalCopperLayer { metadata.netAttributeType = PlotMetadata.netInfoNet | PlotMetadata.netInfoComponent }
            switch p.attribute {
            case .npth: metadata.apertureAttribute = .washerPad
            case .pth: metadata.apertureAttribute = .componentPad
            case .conn: if onExternalCopperLayer { metadata.apertureAttribute = .connectorPad }
            case .smd: if onExternalCopperLayer { metadata.apertureAttribute = .smdPadCuDef }
            }
            switch source.property {
            case "pad_prop_bga": if onExternalCopperLayer { metadata.apertureAttribute = .bgaPadCuDef }
            case "pad_prop_fiducial_glob": metadata.apertureAttribute = .fiducialGlobal
            case "pad_prop_fiducial_loc": metadata.apertureAttribute = .fiducialLocal
            case "pad_prop_testpoint": if onExternalCopperLayer { metadata.apertureAttribute = .testPoint }
            case "pad_prop_heatsink": metadata.apertureAttribute = .heatsinkPad
            case "pad_prop_castellated": metadata.apertureAttribute = .castellatedPad
            default: break
            }
            if p.attribute == .npth { metadata.apertureAttribute = .washerPad }
        } else {
            metadata.netAttributeType = PlotMetadata.netInfoComponent
        }
        plotter.setColor(color != .white ? color : .lightGray)
        switch p.kind {
        case .circle:
            plotter.flashPadCircle(shapePos, diameter: p.size.x, metadata)
        case .oval:
            plotter.flashPadOval(shapePos, size: p.size, orient: p.orientation, metadata)
        case .rect:
            plotter.flashPadRect(shapePos, size: p.size, orient: p.orientation, metadata)
        case .roundrect:
            plotter.flashPadRoundRect(shapePos, size: p.size, cornerRadius: p.cornerRadius, orient: p.orientation, metadata)
        case .trapezoid:
            let half = p.size.divided(by: 2), delta = p.delta.divided(by: 2)
            let coord = [IPoint(-half.x - delta.y, half.y + delta.x), IPoint(half.x + delta.y, half.y - delta.x),
                         IPoint(half.x - delta.y, -half.y + delta.x), IPoint(-half.x + delta.y, -half.y - delta.x)]
            plotter.flashPadTrapez(shapePos, corners: coord, orient: p.orientation, metadata)
        case .chamferedRect:
            if let g = gerber {
                g.flashPadChamferRoundRect(shapePos, size: p.size, cornerRadius: p.cornerRadius, chamferRatio: p.chamferRatio,
                                           chamferPositions: p.chamfers, orient: p.orientation, metadata)
            } else if let poly = board.world.padPolygon(p, primitives: [], errorLocation: .inside), !poly.polygons.isEmpty {
                plotter.flashPadCustom(shapePos, size: p.size, orient: p.orientation, polygons: poly, metadata)
            }
        case .custom:
            // (GetEffectivePolygon( ERROR_INSIDE ): its anchor and pieces merged, turned and moved with the pad)
            guard let pieces = shape.pieces else { return }
            var poly = board.mergedPrimitives(anchorRect: p.anchorRect, size: p.size, pieces: pieces, errorLocation: .inside)
            poly.rotate(p.orientation)
            poly.move(shapePos)
            if !poly.polygons.isEmpty {
                plotter.flashPadCustom(shapePos, size: p.size, orient: p.orientation, polygons: poly, metadata)
            }
        }
    }

    /// PlotStandardLayer's plotPadLayer: a pad on a layer, grown or shrunk by the layer's margin
    func plotPadLayer(_ source: PlotBoard.Pad, _ fp: PlotBoard.Footprint, layer: Int, color: PlotColor) {
        let pad = source.pad
        let maxError = board.maxError
        var margin = IPoint.zero
        if onSolderMaskLayer {
            let m = board.solderMaskExpansion(source, fp, layer: layer)
            margin = IPoint(m, m)
        }
        if onSolderPasteLayer { margin = board.solderPasteMargin(source, fp, layer: layer) }
        let maskClearance = margin.x
        let sameXY = margin.x == margin.y
        let plotSize = IPoint(pad.size.x + margin.x * 2, pad.size.y + margin.y * 2)
        if pad.kind != .custom && (plotSize.x <= 0 || plotSize.y <= 0) { return }
        var shape = PadShape(pad: pad)

        /// A polygon made a pad of its own: a custom one with a round anchor of no size, the polygon its one piece
        func polygonPad(_ outline: PolySet, anchorSize: IPoint = .zero, anchorRect: Bool = false) -> PadShape {
            var dummy = PadShape(pad: pad)
            dummy.pad.kind = .custom
            dummy.pad.anchorRect = anchorRect
            dummy.pad.size = anchorSize
            var o = outline
            if o.polygons.contains(where: { $0.count > 1 }) { o.fracture() }
            dummy.pieces = PolySet(o.polygons.map { [$0[0]] })
            return dummy
        }

        switch pad.kind {
        case .circle, .oval:
            shape.pad.size = plotSize
            if options.skipNPTHPads && options.drillMarks == .none && shape.pad.size == pad.drill && pad.attribute == .npth { return }
            plotPad(shape, source, fp, layer: layer, color: color)
        case .rect:
            shape.pad.size = plotSize
            if maskClearance > 0 {
                shape.pad.kind = .roundrect
                shape.setCornerRadius(maskClearance)
            }
            plotPad(shape, source, fp, layer: layer, color: color)
        case .trapezoid:
            if maskClearance == 0 {
                plotPad(shape, source, fp, layer: layer, color: color)
            } else {
                let dx = pad.size.x / 2, dy = pad.size.y / 2, ddx = pad.delta.x / 2, ddy = pad.delta.y / 2
                var outline = PolySet([[LineChain([IPoint(-dx - ddy, dy + ddx), IPoint(dx + ddy, dy - ddx),
                                                   IPoint(dx - ddy, -dy + ddx), IPoint(-dx + ddy, -dy - ddx)], closed: true)]])
                outline.inflateWithLinkedHoles(maskClearance, .roundAllCorners, maxError: maxError)
                plotPad(polygonPad(outline), source, fp, layer: layer, color: color)
            }
        case .roundrect:
            if sameXY {
                let newRadius = max(0, pad.cornerRadius + maskClearance)
                shape.pad.size = plotSize
                shape.setCornerRadius(newRadius)
            } else {
                shape.pad.size = plotSize
            }
            plotPad(shape, source, fp, layer: layer, color: color)
        case .chamferedRect:
            if maskClearance <= 0 {
                shape.pad.size = plotSize
                plotPad(shape, source, fp, layer: layer, color: color)
            } else {
                var local = pad
                local.pos = .zero
                local.offset = .zero
                local.orientation = .zero
                if !sameXY { local.size = plotSize }
                guard var outline = board.world.padPolygon(local, primitives: [], errorLocation: .inside) else { return }
                if sameXY { outline.inflateWithLinkedHoles(maskClearance, .roundAllCorners, maxError: maxError) }
                plotPad(polygonPad(outline), source, fp, layer: layer, color: color)
            }
        case .custom:
            guard let pieces = board.primitivePieces(source, errorLocation: .inside) else {
                board.unsupported.insert("a custom pad's curve or old arc")
                return
            }
            var merged = board.mergedPrimitives(anchorRect: pad.anchorRect, size: pad.size, pieces: pieces, errorLocation: .inside)
            merged.inflateWithLinkedHoles(maskClearance, .roundAllCorners, maxError: maxError)
            var dummy = polygonPad(merged, anchorSize: pad.size, anchorRect: pad.anchorRect)
            if maskClearance < 0 { dummy.pad.size = IPoint(max(0, plotSize.x), max(0, plotSize.y)) }
            plotPad(dummy, source, fp, layer: layer, color: color)
        }
    }

    // MARK: - Texts

    func plotFootprintTextItems(_ fp: PlotBoard.Footprint) {
        guard options.plotFootprintText else { return }
        let dnp = fp.dnp
        if let reference = fp.referenceText, options.plotReference, onLayerMask(reference.layer), reference.text.visible,
           !(dnp && hideDNPItems(reference.layer)) {
            plotText(reference, strikeout: dnp && crossoutDNPItems(reference.layer))
        }
        if let value = fp.valueText, options.plotValue, onLayerMask(value.layer), value.text.visible,
           !(dnp && hideDNPItems(value.layer)) {
            plotText(value)
        }
        for text in fp.texts {
            let layer = text.layer
            var strikeout = false
            if layer == 25 { continue }
            if dnp && hideDNPItems(layer) { continue }
            if !onLayerMask(layer) || fp.privateLayers.contains(layer) { continue }
            if text.raw == "${REFERENCE}" {
                if !options.plotReference { continue }
                strikeout = dnp && crossoutDNPItems(layer)
            }
            if text.raw == "${VALUE}" && !options.plotValue { continue }
            plotText(text, strikeout: strikeout)
        }
    }

    /// EDA_TEXT::GetLinePositions: where each of a text's lines is drawn from
    static func linePositions(_ t: BoardText, count: Int) -> [IPoint] {
        var pos = t.position
        var offset = IPoint(0, KiMath.round(StrokeFont.interline(Double(t.attributes.size.y)) * t.attributes.lineSpacing))
        if count > 1 {
            switch t.attributes.vAlign {
            case 0: pos.y -= (count - 1) * offset.y / 2
            case 1: pos.y -= (count - 1) * offset.y
            default: break
            }
        }
        let rotation = t.drawRotation
        pos = KiMath.rotate(pos, around: t.position, rotation)
        offset = KiMath.rotate(offset, rotation)
        var out: [IPoint] = []
        for _ in 0..<count {
            out.append(pos)
            pos = pos + offset
        }
        return out
    }

    func plotText(_ item: PlotBoard.TextItem, strikeout: Bool = false) {
        let t = item.text
        if item.shown.isEmpty { return }
        guard onLayerMask(item.layer) else { return }
        var metadata = PlotMetadata()
        if PlotBoard.isCopper(item.layer) { metadata.apertureAttribute = .nonConductor }
        let color = getColor(item.layer)
        plotter.setColor(color)
        var attrs = t.attributes
        attrs.strokeWidth = t.penWidth
        attrs.angle = t.drawRotation
        plotter.setCurrentLineWidth(attrs.strokeWidth)
        if strikeout { board.unsupported.insert("a footprint not to be fitted, its reference struck out") }
        // (PCB_TEXT allows several lines: each drawn by itself, from where GetLinePositions puts it)
        var lines: [[Unicode.Scalar]] = [[]]
        for c in item.shown {
            if c == "\n" { lines.append([]) } else { lines[lines.count - 1].append(c) }
        }
        let positions = Self.linePositions(t, count: lines.count)
        for (line, pos) in zip(lines, positions) {
            plotter.plotText(pos, line, attrs, plotter.isGerber ? metadata : nil, color: color)
        }
    }

    // MARK: - Drawings

    func plotBoardGraphicItem(_ item: PlotBoard.Item) {
        switch item {
        case .shape(let s): plotShape(s, footprint: nil)
        case .text(let t): plotText(t)
        case .dimension(let d): plotDimension(d)
        case .none: break
        }
    }

    func plotDimension(_ d: PlotBoard.DimensionItem) {
        guard onLayerMask(d.layer) else { return }
        let color = options.colors.color(d.layer)
        plotter.setColor(color != .white ? color : .lightGray)
        if let t = d.text { plotText(t) }
        for shape in d.dimension.shapes {
            var s = PlotBoard.ShapeItem(drawing: BoardWorld.Drawing(kind: .segment))
            s.layer = d.layer
            s.layerSet = [d.layer]
            s.drawing.width = d.dimension.lineThickness
            switch shape {
            case .segment(let a, let b):
                s.drawing.start = a
                s.drawing.end = b
            case .circle(let center, let radius):
                s.drawing.kind = .circle
                s.drawing.start = center
                s.drawing.end = IPoint(center.x + radius, center.y)
            }
            plotShape(s, footprint: nil)
        }
    }

    func plotFootprintGraphicItems(_ fp: PlotBoard.Footprint) {
        let dnp = fp.dnp
        for item in fp.graphics {
            guard case .shape(let s) = item else { continue }
            if fp.privateLayers.contains(s.layer) { continue }
            if dnp && hideDNPItems(s.layer) { continue }
            if layerMask.isDisjoint(with: s.layerSet) { continue }
            plotShape(s, footprint: fp)
        }
    }

    func plotShape(_ s: PlotBoard.ShapeItem, footprint fp: PlotBoard.Footprint?) {
        guard !layerMask.isDisjoint(with: s.layerSet) else { return }
        let d = s.drawing
        var thickness = d.width
        var margin = thickness
        var solidFill = s.solidFill
        var hatchedFill = s.hatchedFill
        if onSolderMaskLayer && s.hasSolderMask && PlotBoard.isExternalCopper(s.layer) {
            margin += 2 * board.solderMaskExpansion(s)
            thickness = max(margin, 0)
            if hatchedFill {
                solidFill = true
                hatchedFill = false
            }
        }
        plotter.setColor(getColor(s.layer))
        var metadata = PlotMetadata()
        if let fp {
            metadata.componentReference = fp.reference
            metadata.netAttributeType = PlotMetadata.netInfoComponent
            if fp.dnp && options.sketchDNPFootprintsOnFabLayers && Self.isFab(s.layer) {
                thickness = options.sketchPadLineWidth
                solidFill = false
                hatchedFill = false
            }
        }
        if s.layer == 25 {
            metadata.apertureAttribute = .edgeCut
        } else if onCopperLayer {
            if fp != nil {
                metadata.apertureAttribute = .etchedComponent
                metadata.isCopper = true
            } else if !s.netName.isEmpty {
                metadata.isCopper = true
                metadata.apertureAttribute = .conductor
                metadata.netAttributeType = PlotMetadata.netInfoNet
                metadata.netName = s.netName
            } else {
                metadata.apertureAttribute = .nonConductor
            }
        }
        let data: PlotMetadata? = plotter.isGerber ? metadata : nil
        if s.lineStyle == 0 {
            switch d.kind {
            case .segment:
                plotter.thickSegment(d.start, d.end, width: thickness, data)
            case .circle:
                if solidFill {
                    var diameter = d.radius * 2 + thickness
                    if margin < 0 { diameter = max(diameter + margin, 0) }
                    plotter.filledCircle(d.start, diameter: diameter, data)
                } else {
                    plotter.thickCircle(d.start, diameter: d.radius * 2, width: thickness, data)
                }
            case .arc:
                if abs(d.arcAngle.degrees) == 360 {
                    plotter.thickCircle(d.center, diameter: d.radius * 2, width: thickness, data)
                } else {
                    let mid = s.arcMid ?? KiMath.rotate(d.start, around: d.center, .zero - d.arcAngle / 2.0)
                    plotter.thickArc(center: DPoint(d.center), start: DPoint(d.start), mid: DPoint(mid), end: DPoint(d.end),
                                     width: thickness, data)
                }
            case .bezier:
                plotter.bezierCurve(d.start, s.bezierC1, s.bezierC2, d.end, tolerance: 0, width: thickness)
            case .poly:
                // (the outline as the parser appends its points: closed, a point the same as the one before left out)
                let outline = d.chain ?? {
                    var c = LineChain()
                    c.setClosed(true)
                    for p in d.poly { c.append(p) }
                    return c
                }()
                guard outline.pointCount > 2 else { break }
                plotter.setCurrentLineWidth(thickness, data)
                if thickness > 0 { plotter.plotPoly(chain: outline, fill: .noFill, width: thickness, data) }
                if !solidFill { break }
                var tmp = PolySet([[outline]])
                tmp.fracture()
                if margin < 0 { tmp.inflate(margin / 2, .roundAllCorners, maxError: board.maxError) }
                for poly in tmp.polygons {
                    guard var chain = poly.first else { continue }
                    chain.setClosed(true)
                    if let g = gerber {
                        g.plotPolyAsRegion(chain, fill: .filled, width: 0, metadata)
                    } else {
                        plotter.plotPoly(chain: chain, fill: .filled, width: 0, data)
                    }
                }
            case .rect:
                var radius = d.cornerRadius
                var minX = min(d.start.x, d.end.x), minY = min(d.start.y, d.end.y)
                var maxX = max(d.start.x, d.end.x), maxY = max(d.start.y, d.end.y)
                if margin < 0 {
                    // (BOX2I::Inflate by a negative amount: no smaller than nothing, about its centre)
                    func shrink(_ lo: inout Int, _ hi: inout Int) {
                        if hi - lo < -2 * margin {
                            lo += (hi - lo) / 2
                            hi = lo
                        } else {
                            lo -= margin
                            hi += margin
                        }
                    }
                    shrink(&minX, &maxX)
                    shrink(&minY, &maxY)
                    radius += margin
                }
                // (SHAPE_RECT::Outline: its corners, one the same as the one before left out and a last one the same
                // as the first, or with round corners ROUNDRECT's outline, its corners arcs)
                var chain: GerberPlotter.Chain
                if radius > 0 {
                    let outline = BoardWorld.roundRect(start: IPoint(minX, minY), width: maxX - minX, height: maxY - minY,
                                                       radius: radius, maxError: 5000)
                    chain = GerberPlotter.Chain(outline)
                } else {
                    var pts: [IPoint] = []
                    for p in [IPoint(minX, minY), IPoint(maxX, minY), IPoint(maxX, maxY), IPoint(minX, maxY)] where pts.last != p { pts.append(p) }
                    if pts.count > 1 && pts.first == pts.last { pts.removeLast() }
                    chain = GerberPlotter.Chain(LineChain(pts, closed: true))
                    chain.points = pts
                    chain.arcIndex = Array(repeating: -1, count: pts.count)
                }
                guard !chain.points.isEmpty else { break }
                if let g = gerber {
                    g.plotPolyAsRegion(chain, fill: solidFill ? .filled : .noFill, width: thickness, metadata)
                } else {
                    // (the outline's points, its corners' arcs cut as ROUNDRECT::TransformToPolygon cuts them: to a
                    // fifth of SHAPE_ARC::DefaultAccuracyForPCB)
                    var outline = LineChain(chain.points, closed: true)
                    if radius > 0 {
                        outline = BoardWorld.roundRect(start: IPoint(minX, minY), width: maxX - minX, height: maxY - minY,
                                                       radius: radius, maxError: 1000).lineChain
                    }
                    plotter.plotPoly(chain: outline, fill: solidFill ? .filled : .noFill, width: thickness, data)
                }
            }
        } else {
            // (a dashed or dotted line: the drawing's outline, its fill left out, each dash a segment of its own)
            let stroke = { (a: IPoint, b: IPoint) in self.plotter.thickSegment(a, b, width: thickness, data) }
            if d.kind == .bezier {
                let points = Outlines.bezierPoints(d.start, s.bezierC1, s.bezierC2, d.end, maxError: board.maxError)
                Self.strokeChain(points, style: s.lineStyle, width: d.width, stroke)
            } else {
                var edge = d
                edge.filled = false
                for shape in board.world.effectiveShapes(edge) ?? [] {
                    switch shape {
                    case .segment(let seg, _): Self.strokeSegment(seg.a, seg.b, style: s.lineStyle, width: d.width, stroke)
                    case .arc(let arc): Self.strokeArc(arc, style: s.lineStyle, width: d.width, stroke)
                    default: break
                    }
                }
            }
        }
        if hatchedFill { board.unsupported.insert("a hatched drawing") }
    }

    // MARK: - Dashed lines (STROKE_PARAMS::Stroke)

    /// The lengths of a line style's dashes, dots and gaps for a line `width` wide (RENDER_SETTINGS::GetDashLength,
    /// GetDotLength and GetGapLength, with KiCad's plot ratios of 12 and 3), and how many make its pattern
    static func strokePattern(_ style: Int, _ width: Int) -> (strokes: [Double], wrapAround: Int) {
        let w = Double(width)
        let dash = max(12.0 - 1.0, 1.0) * w, dot = max(1.0 - 1.0, 0.2) * w, gap = max(3.0 + 1.0, 1.0) * w
        switch style {
        case 1: return ([dash, gap, w, w, w, w], 2)
        case 2: return ([dot, gap, w, w, w, w], 2)
        case 3: return ([dash, gap, dot, gap, w, w], 4)
        default: return ([dash, gap, dot, gap, dot, gap], 6)
        }
    }

    /// ClipLine: a line cut to a box (Cohen and Sutherland's way); true where it is wholly outside
    static func clipLine(_ minX: Int, _ minY: Int, _ maxX: Int, _ maxY: Int, _ a: inout IPoint, _ b: inout IPoint) -> Bool {
        func code(_ p: IPoint) -> Int {
            var c = p.y < minY ? 2 : p.y > maxY ? 1 : 0
            if p.x < minX { c |= 4 } else if p.x > maxX { c |= 8 }
            return c
        }
        var c1 = code(a), c2 = code(b)
        while c1 != 0 || c2 != 0 {
            if c1 & c2 != 0 { return true }
            let this = c1 != 0 ? c1 : c2
            var x = 0, y = 0
            if this & 1 != 0 {
                y = maxY
                x = a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)
            } else if this & 2 != 0 {
                y = minY
                x = a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)
            } else if this & 8 != 0 {
                x = maxX
                y = a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
            } else {
                x = minX
                y = a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
            }
            if this == c1 {
                a = IPoint(x, y)
                c1 = code(a)
            } else {
                b = IPoint(x, y)
                c2 = code(b)
            }
        }
        return false
    }

    static func strokeSegment(_ from: IPoint, _ to: IPoint, style: Int, width: Int, _ stroker: (IPoint, IPoint) -> Void) {
        let (strokes, wrap) = strokePattern(style, width)
        var start = DPoint(from)
        let end = DPoint(to)
        let minX = min(from.x, to.x), maxX = max(from.x, to.x), minY = min(from.y, to.y), maxY = max(from.y, to.y)
        let theta = atan2(end.y - start.y, end.x - start.x)
        for i in 0..<10000 {
            let next = DPoint(start.x + strokes[i % wrap] * cos(theta), start.y + strokes[i % wrap] * sin(theta))
            var a = start.rounded, b = next.rounded
            if clipLine(minX, minY, maxX, maxY, &a, &b) { break } else if i % 2 == 0 { stroker(a, b) }
            start = next
        }
    }

    static func strokeArc(_ arc: ShapeArc, style: Int, width: Int, _ stroker: (IPoint, IPoint) -> Void) {
        let (strokes, wrap) = strokePattern(style, width)
        let r = arc.radius
        let c = 2.0 * Double.pi * r
        let center = arc.center
        var startAngle = EDAAngle(DPoint(arc.start - center))
        var arcEndAngle = EDAAngle(DPoint(arc.end - center))
        if arcEndAngle == startAngle { arcEndAngle = startAngle + .a360 }
        if startAngle > arcEndAngle {
            if arcEndAngle < .zero { arcEndAngle = arcEndAngle.normalized } else { startAngle = startAngle.normalized - .a360 }
        }
        let increment = EDAAngle(degrees: 0.5)
        func at(_ angle: EDAAngle) -> IPoint { IPoint(center.x + KiMath.round(r * angle.cos), center.y + KiMath.round(r * angle.sin)) }
        var i = 0
        while i < 10000 && startAngle < arcEndAngle {
            let theta = (EDAAngle.a360 * strokes[i % wrap]) / c
            let endAngle = min(startAngle + theta, arcEndAngle)
            if i % 2 == 0 {
                if ((style == 3 || style == 4) && i % wrap == 0) || style == 1 {
                    var current = startAngle
                    while current < endAngle {
                        var next = current + increment
                        if next > endAngle { next = endAngle }
                        stroker(at(current), at(next))
                        current += increment
                    }
                } else {
                    stroker(at(startAngle), at(endAngle))
                }
            }
            startAngle = endAngle
            i += 1
        }
    }

    /// A chain of lines (a curve's) dashed, the pattern carried on from each line to the next
    static func strokeChain(_ points: [IPoint], style: Int, width: Int, _ stroker: (IPoint, IPoint) -> Void) {
        let (strokes, wrap) = strokePattern(style, width)
        guard strokes[0..<wrap].reduce(0, +) > 0, points.count > 1 else { return }
        var element = 0
        var remaining = strokes[0]
        for ii in 0..<(points.count - 1) {
            let a = points[ii], b = points[ii + 1]
            let vec = DPoint(b - a)
            let length = vec.norm
            if length == 0 { continue }
            let step = vec / length
            var start = DPoint(a)
            var walked = 0.0
            while walked < length {
                let l = min(remaining, length - walked)
                let next = start + step * l
                if element % 2 == 0 { stroker(start.rounded, next.rounded) }
                walked += l
                remaining -= l
                start = next
                if remaining <= 0 {
                    element += 1
                    remaining = strokes[element % wrap]
                }
            }
        }
    }

    // MARK: - Zones

    func plotZone(_ zone: PlotBoard.Zone, netName: String, layer: Int, _ polys: [LineChain]) {
        if polys.isEmpty { return }
        var metadata = PlotMetadata()
        if zone.isCopper {
            metadata.netName = netName
            metadata.isCopper = true
            if netName.isEmpty {
                metadata.apertureAttribute = .nonConductor
            } else {
                metadata.apertureAttribute = .conductor
                metadata.netAttributeType = PlotMetadata.netInfoNet
            }
        }
        plotter.setColor(getColor(layer))
        plotter.startBlock()
        for outline in polys {
            if let g = gerber {
                g.plotGerberRegion(chain: outline, metadata)
            } else {
                plotter.plotPoly(chain: outline, fill: .filled, width: 0, nil)
            }
        }
        plotter.endBlock()
    }

    // MARK: - Layers (plot_board_layers.cpp)

    /// PlotStandardLayer: any layer but a solder mask with a minimum web width
    mutating func plotStandardLayer(_ mask: Set<Int>) {
        layerMask = mask
        let onCopper = onCopperLayer, onMask = onSolderMaskLayer
        for item in board.drawings { plotBoardGraphicItem(item) }
        for fp in board.footprints { plotFootprintTextItems(fp) }
        for fp in board.footprints { plotFootprintGraphicItems(fp) }
        // (the layers of the mask in the order they are plotted: SeqStackupForPlotting)
        let layers = BoardPlot.stackupForPlotting(mask, board)
        for fp in board.footprints {
            plotter.startBlock()
            for pad in fp.pads {
                if pad.layerSet.isDisjoint(with: mask) { continue }
                if onCopper && !board.isOnCopperLayer(pad) { continue }
                if onCopper && pad.flashed.isDisjoint(with: mask) { continue }
                // (one layer at a time is plotted: its colour)
                let color = mask.count == 1 ? options.colors.color(mask.first!) : PlotColor.black
                for layer in layers { plotPadLayer(pad, fp, layer: layer, color: color) }
            }
            if fp.dnp && !options.hideDNPFootprintsOnFabLayers && options.crossoutDNPFootprintsOnFabLayers
                && ((mask.contains(35) && fp.layer == 0) || (mask.contains(33) && fp.layer == 2)) {
                board.unsupported.insert("a footprint not to be fitted, crossed out on a fabrication layer")
            }
            plotter.endBlock()
        }
        var metadata = PlotMetadata()
        if onCopper {
            metadata.apertureAttribute = .viaPad
            metadata.netAttributeType = PlotMetadata.netInfoNet
        }
        plotter.startBlock()
        for via in board.tracks where via.kind == .via {
            if via.layerSet.isDisjoint(with: mask) { continue }
            let margin = onMask ? board.solderMaskExpansion(via) : 0
            if onCopper && via.flashed.isDisjoint(with: mask) { continue }
            let diameter = via.width + 2 * margin
            if diameter <= 0 { continue }
            metadata.notInNet = via.netName.isEmpty
            metadata.netName = via.netName
            var color = mask.count == 1 ? options.colors.color(mask.first!) : PlotColor.unspecified
            if color == .unspecified || color == .white { color = .lightGray }
            plotter.setColor(color)
            plotter.flashPadCircle(via.start, diameter: diameter, plotter.isGerber ? metadata : nil)
        }
        plotter.endBlock()
        plotter.startBlock()
        if onCopper {
            metadata.apertureAttribute = .conductor
            metadata.netAttributeType = PlotMetadata.netInfoNet
        } else {
            metadata.apertureAttribute = .none
            metadata.netAttributeType = 0
        }
        for track in board.tracks where track.kind != .via {
            if track.layerSet.isDisjoint(with: mask) { continue }
            metadata.notInNet = track.netName.isEmpty
            metadata.netName = track.netName
            let margin = onMask ? board.solderMaskExpansion(track) : 0
            let width = track.width + 2 * margin
            let data: PlotMetadata? = plotter.isGerber ? metadata : nil
            plotter.setColor(getColor(track.layer))
            if track.kind == .arc {
                let center = KiMath.arcCenter(track.start, track.mid, track.end)
                let radius = min(center.distance(track.start), Double(Int32.max) / 2.0)
                let degenerated = radius >= Double(Int32.max) / 2.0
                    || (track.mid.distance(track.start) < 10 && track.mid.distance(track.end) < 10)
                if !degenerated {
                    let c = DPoint(center)
                    let angle1 = EDAAngle(DPoint(track.mid) - c) - EDAAngle(DPoint(track.start) - c)
                    let angle2 = EDAAngle(DPoint(track.end) - c) - EDAAngle(DPoint(track.mid) - c)
                    let angle = angle1.normalized180 + angle2.normalized180
                    let start = EDAAngle(DPoint(track.start) - c).normalized
                    plotter.thickArc(center: c, start: start, angle: angle, radius: radius, width: width, data)
                } else {
                    plotter.thickSegment(track.start, track.end, width: width, data)
                }
            } else {
                plotter.thickSegment(track.start, track.end, width: width, data)
            }
        }
        plotter.endBlock()
        plotter.startBlock()
        for zone in board.zones where !zone.isRuleArea {
            for layer in zone.layers.sorted() where mask.contains(layer) {
                let fills = zone.fills[layer] ?? []
                let islands = zone.islands[layer] ?? []
                let main = fills.enumerated().filter { !islands.contains($0.offset) }.map(\.element)
                // (the islands taken from the last to the first, each put after those before it)
                let alone = fills.enumerated().filter { islands.contains($0.offset) }.map(\.element).reversed()
                plotZone(zone, netName: zone.netName, layer: layer, main)
                if !alone.isEmpty { plotZone(zone, netName: "", layer: layer, Array(alone)) }
            }
        }
        plotter.endBlock()
    }

    /// PlotSolderMaskLayer: a solder mask layer, its openings merged where the board asks a minimum web between them
    mutating func plotSolderMaskLayer(_ mask: Set<Int>) {
        if board.solderMaskMinWidth == 0 {
            plotStandardLayer(mask)
            return
        }
        board.unsupported.insert("a minimum solder mask web width")
        plotStandardLayer(mask)
    }

    /// PlotOneBoardLayer
    mutating func plotOneBoardLayer(_ layer: Int, isPrimaryLayer: Bool) {
        let saved = options
        defer { options = saved }
        plotter.setColor(.black)
        if PlotBoard.isCopper(layer) {
            options.skipNPTHPads = true
            plotStandardLayer([layer])
            return
        }
        switch layer {
        case 1, 3:
            plotSolderMaskLayer([layer])
        case 9, 11, 13, 15:
            // (glue and paste: no marks where holes are)
            options.drillMarks = .none
            plotStandardLayer([layer])
        case 5, 7:
            if options.subtractMaskFromSilk {
                if plotter.isGerber && isPrimaryLayer {
                    plotStandardLayer([layer])
                    plotter.setLayerPolarity(false)
                    options.drillMarks = .none
                    plotSolderMaskLayer([layer == 5 ? 1 : 3])
                    plotter.setLayerPolarity(true)
                } else {
                    board.unsupported.insert("silkscreen clipped by the solder mask on a layer that is not the first")
                    plotStandardLayer([layer])
                }
            } else {
                plotStandardLayer([layer])
            }
        default:
            plotStandardLayer([layer])
        }
    }
}

/// A board's layers plotted as KiCad plots them
public enum BoardPlot {
    /// LSET::SeqStackupForPlotting of a set of layers: the back's technical layers, the copper from the bottom up, the
    /// front's technical layers, the user's, then the margin and the edge
    static func stackupForPlotting(_ layers: Set<Int>, _ board: PlotBoard) -> [Int] {
        var order: [Int] = [2, 3, 15, 7, 11, 29, 33]
        order += (1...30).reversed().map { 2 + 2 * $0 }
        order += [0, 1, 13, 5, 9, 31, 35, 17, 19, 21, 23]
        order += (1...45).map { 37 + 2 * $0 }
        order += [27, 25]
        return order.filter { layers.contains($0) }
    }

    /// LSET::UIOrder of a set of layers: the copper from the top down, then the technical and user layers in the order
    /// KiCad lists them
    static func uiOrder(_ layers: Set<Int>, _ board: PlotBoard) -> [Int] {
        var order: [Int] = [0] + (1...30).map { 2 + 2 * $0 } + [2]
        order += [9, 11, 13, 15, 5, 7, 1, 3, 17, 19, 21, 23, 25, 27, 31, 29, 35, 33]
        order += (1...45).map { 37 + 2 * $0 }
        return order.filter { layers.contains($0) }
    }

    /// GetGerberProtelExtension
    static func protelExtension(_ layer: Int) -> String {
        if PlotBoard.isCopper(layer) {
            if layer == 0 { return "gtl" }
            if layer == 2 { return "gbl" }
            return "g\((layer - 2) / 2)"
        }
        switch layer {
        case 11: return "gba"
        case 9: return "gta"
        case 15: return "gbp"
        case 13: return "gtp"
        case 7: return "gbo"
        case 5: return "gto"
        case 3: return "gbs"
        case 1: return "gts"
        case 25: return "gm1"
        default: return "gbr"
        }
    }

    /// GetGerberFileFunctionAttribute's attribute: "Copper,L1,Top"…
    static func fileFunction(_ layer: Int, _ board: PlotBoard) -> String {
        switch layer {
        case 9: return "Glue,Top"
        case 11: return "Glue,Bot"
        case 5: return "Legend,Top"
        case 7: return "Legend,Bot"
        case 1: return "Soldermask,Top"
        case 3: return "Soldermask,Bot"
        case 13: return "Paste,Top"
        case 15: return "Paste,Bot"
        case 25: return "Profile,NP"
        case 17: return "OtherDrawing,Comment"
        case 19: return "Other,Comment"
        case 21: return "Other,ECO1"
        case 23: return "Other,ECO2"
        case 33: return "AssemblyDrawing,Bot"
        case 35: return "AssemblyDrawing,Top"
        case 2: return "Copper,L\(board.copperLayerCount),Bot"
        case 0: return "Copper,L1,Top"
        default:
            if PlotBoard.isCopper(layer) { return "Copper,L\((layer - 2) / 2 + 1),Inr" }
            return "Other,User"
        }
    }

    /// GetGerberFilePolarityAttribute: 1 positive, -1 negative, 0 a layer with no polarity
    static func filePolarity(_ layer: Int) -> Int {
        switch layer {
        case 9, 11, 5, 7, 13, 15: return 1
        case 1, 3: return -1
        default: return PlotBoard.isCopper(layer) ? 1 : 0
        }
    }

    /// replaceReservedCharsField
    static func replaceReservedChars(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: "_").replacingOccurrences(of: "*", with: "\\u002A").replacingOccurrences(of: "%", with: "\\u0025")
    }

    /// wxString::ToAscii: what is not ASCII made an underscore
    static func toASCII(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { $0.value < 0x80 ? $0 : "_" }))
    }

    /// BuildPlotFileName: the board's name, a dash, and the layer's name with what a file's name cannot hold made
    /// underscores
    static func plotFileName(_ board: PlotBoard, suffix: String, ext: String) -> String {
        var s = suffix.trimmingCharacters(in: .whitespaces)
        for c in "\\/:\"<>|?*%." { s = s.replacingOccurrences(of: String(c), with: "_") }
        return board.baseName + (s.isEmpty ? "" : "-" + s) + "." + ext
    }

    /// One layer's Gerber file as `kicad-cli pcb export gerbers` writes it (StartPlotBoard, PlotBoardLayers, EndPlot)
    static func gerber(_ board: PlotBoard, layer: Int, options: BoardPlotOptions, version: String, date: Date,
                       timeZone: TimeZone) -> String {
        let plotter = GerberPlotter()
        plotter.buildVersion = version
        plotter.date = date
        plotter.timeZone = timeZone
        // initializePlotter
        let offset = options.useAuxOrigin ? board.auxOrigin : IPoint.zero
        plotter.setViewport(offset: offset, iusPerDecimil: 2540, scale: 1, mirror: false)
        plotter.setCoordinatesFormat(options.gerberPrecision)
        plotter.creator = "PCBNEW"
        plotter.disableApertureMacros = options.disableApertureMacros
        plotter.useX2Format = options.useX2Format
        plotter.useNetAttributes = options.includeNetlistInfo
        // AddGerberX2Attribute
        let x1 = !options.useX2Format
        func compat(_ text: String) -> String { x1 ? "G04 #@! " + text.replacingOccurrences(of: "%", with: "") : text }
        plotter.addLineToHeader(compat("%TF.GenerationSoftware,KiCad,Pcbnew,\(version)*%"))
        let created = GerberPlotter.creationDate(date, timeZone)
        plotter.addLineToHeader(x1 ? "G04 #@! TF.CreationDate,\(created)*" : "%TF.CreationDate,\(created)*%")
        let guid = GerberPlotter.projectGUID(board.fileName)
        let name = toASCII(replaceReservedChars(board.baseName))
        var rev = replaceReservedChars(board.revision)
        if rev.isEmpty { rev = "rev?" }
        plotter.addLineToHeader(compat("%TF.ProjectId,\(name),\(guid),\(toASCII(rev))*%"))
        plotter.addLineToHeader(compat("%TF.SameCoordinates,Original*%"))
        plotter.addLineToHeader(compat("%TF.FileFunction,\(fileFunction(layer, board))*%"))
        let polarity = filePolarity(layer)
        if polarity != 0 { plotter.addLineToHeader(compat("%TF.FilePolarity,\(polarity > 0 ? "Positive" : "Negative")*%")) }
        plotter.startPlot()
        var items = BoardItemsPlotter(plotter, board, options)
        items.plotOneBoardLayer(layer, isPrimaryLayer: true)
        plotter.endPlot()
        return plotter.output
    }
}
