// Ported from KiCad 10.0.8: common/plotters/plotter.cpp and include/plotters/plotter.h (PLOTTER: the pen, the
// viewport, arcs and ovals made of lines, thick segments, arcs, rectangles and circles, texts drawn stroke by stroke
// through the stroke font), common/callback_gal.cpp (a text's strokes handed over segment by segment) and
// include/gbr_metadata.h with include/gbr_netlist_metadata.h (GBR_METADATA: what an item says of itself to a Gerber
// plotter, which other plotters leave unread).
// Copyright (C) 2017-2022 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation

/// FILL_T, as far as plotting asks
public enum PlotFill: Sendable { case noFill, filled }

/// A Gerber aperture's function (GBR_APERTURE_METADATA::GBR_APERTURE_ATTRIB), in KiCad's order
public enum GerberApertureAttribute: Int, Sendable {
    case none = 0, etchedComponent, conductor, edgeCut, nonConductor, viaPad, componentPad, smdPadSMDef, smdPadCuDef,
         bgaPadSMDef, bgaPadCuDef, connectorPad, washerPad, testPoint, fiducialGlobal, fiducialLocal, heatsinkPad,
         castellatedPad, castellatedDrill, viaDrill, backDrill, componentDrill, pressFitDrill, componentOblongDrill,
         componentPosition, pad1Position, padOtherPosition, componentBody, componentLead2Lead, componentFootprint,
         componentCourtyard, other, end
}

/// What a plotted item says of itself (GBR_METADATA): its aperture's function, and its net, pad and component
/// (GBR_NETLIST_METADATA) for a Gerber file's object attributes. Plotters of other formats do not read it.
public struct PlotMetadata: Sendable, Equatable {
    /// GBR_NETINFO_TYPE's bits
    public static let netInfoPad = 1, netInfoNet = 2, netInfoComponent = 4

    public var apertureAttribute = GerberApertureAttribute.none
    public var customAttribute = ""
    public var netAttributeType = 0
    public var netName = ""
    public var componentReference = ""
    public var padName = ""
    public var padPinFunction = ""
    /// A pad of a footprint that cannot be connected (m_NotInNet)
    public var notInNet = false
    public var tryKeepPreviousAttributes = false
    public var isCopper = false

    public init() {}
}

/// KiCad's PLOTTER: what board items are drawn into (by BoardItemsPlotter), each file format a subclass of its own.
/// Coordinates are the board's (nanometres, y down); the viewport makes them the device's.
open class Plotter {
    /// DO_NOT_SET_LINE_WIDTH and USE_DEFAULT_LINE_WIDTH
    public static let doNotSetLineWidth = -2
    public static let useDefaultLineWidth = -1

    public var plotOffset = IPoint.zero
    public var plotScale = 1.0
    /// Internal units in a tenth of a mil (m_IUsPerDecimil): 2540 for a board
    public var iusPerDecimil = 1.0
    public var iuPerDeviceUnit = 1.0
    public var paperSize = IPoint.zero
    public var plotMirror = false
    public var mirrorIsHorizontal = true
    public var yAxisReversed = false
    public var negativeMode = false
    public var colorMode = false
    public var currentPenWidth = -1
    /// 'U' up, 'D' down, 'Z' lifted and the path ended
    public var penState: Character = "Z"
    public var penLastPosition = IPoint.zero
    /// The render settings' default pen width (a hairline at 1200 dpi, as StartPlotBoard sets it)
    public var defaultPenWidth = BoardWorld.iuScaled(0.0212)
    public var creator = ""
    /// The page's size in mils (PAGE_INFO::GetSizeMils of the plotter's page settings): A4 on its side, until set
    public var pageSizeMils = DPoint(11693, 8268)
    /// The name of the file plotted to (m_filename), and the title it is given (SetTitle)
    public var fileName = ""
    public var title = ""
    /// The lengths of a dashed line's dashes and gaps, in line widths (RENDER_SETTINGS's ratios)
    public var dashLengthRatio = 12.0
    public var gapLengthRatio = 3.0
    public var headerExtraLines: [String] = []
    /// What has been written so far
    public var output = ""

    public init() {}

    // MARK: - What each format makes its own way

    open func setViewport(offset: IPoint, iusPerDecimil: Double, scale: Double, mirror: Bool) {}
    @discardableResult open func startPlot(pageNumber: String = "") -> Bool { true }
    @discardableResult open func endPlot() -> Bool { true }
    open func setCurrentLineWidth(_ width: Int, _ data: PlotMetadata? = nil) {}
    open func penTo(_ pos: IPoint, _ plume: Character) {}
    open func rect(_ p1: IPoint, _ p2: IPoint, fill: PlotFill, width: Int, cornerRadius: Int = 0) {}
    open func circle(_ pos: IPoint, diameter: Int, fill: PlotFill, width: Int) {}
    open func plotPoly(_ corners: [IPoint], fill: PlotFill, width: Int, _ data: PlotMetadata? = nil) {}
    open func flashPadCircle(_ pos: IPoint, diameter: Int, _ data: PlotMetadata?) {}
    open func flashPadOval(_ pos: IPoint, size: IPoint, orient: EDAAngle, _ data: PlotMetadata?) {}
    open func flashPadRect(_ pos: IPoint, size: IPoint, orient: EDAAngle, _ data: PlotMetadata?) {}
    open func flashPadRoundRect(_ pos: IPoint, size: IPoint, cornerRadius: Int, orient: EDAAngle, _ data: PlotMetadata?) {}
    open func flashPadCustom(_ pos: IPoint, size: IPoint, orient: EDAAngle, polygons: PolySet, _ data: PlotMetadata?) {}
    open func flashPadTrapez(_ pos: IPoint, corners: [IPoint], orient: EDAAngle, _ data: PlotMetadata?) {}
    open func flashRegularPolygon(_ pos: IPoint, diameter: Int, cornerCount: Int, orient: EDAAngle, _ data: PlotMetadata?) {}
    open func setLayerPolarity(_ positive: Bool) {}
    open func startBlock() {}
    open func endBlock() {}
    open func setColor(_ color: PlotColor) {}

    /// Whether the format is Gerber (GetPlotterType() == PLOT_FORMAT::GERBER), which board items are plotted for in
    /// ways of its own
    open var isGerber: Bool { false }

    // MARK: - The pen

    public func moveTo(_ pos: IPoint) { penTo(pos, "U") }
    public func lineTo(_ pos: IPoint) { penTo(pos, "D") }
    public func finishTo(_ pos: IPoint) {
        penTo(pos, "D")
        penTo(pos, "Z")
    }
    public func penFinish() { penTo(.zero, "Z") }

    public func addLineToHeader(_ line: String) { headerExtraLines.append(line) }
    public func clearHeaderLinesList() { headerExtraLines.removeAll() }

    /// GetPlotterArcLowDef and GetPlotterArcHighDef
    public var arcLowDef: Int { Int(iusPerDecimil * 8) }
    public var arcHighDef: Int { Int(iusPerDecimil * 2) }

    func write(_ line: String) {
        output += line
        output += "\n"
    }

    // MARK: - The viewport

    /// userToDeviceCoordinates
    public func userToDevice(_ coordinate: IPoint) -> DPoint {
        let pos = coordinate - plotOffset
        var x = Double(pos.x) * plotScale
        var y = Double(paperSize.y) - Double(pos.y) * plotScale
        if plotMirror {
            if mirrorIsHorizontal {
                x = Double(paperSize.x) - Double(pos.x) * plotScale
            } else {
                y = Double(pos.y) * plotScale
            }
        }
        if yAxisReversed { y = Double(paperSize.y) - y }
        x *= iuPerDeviceUnit
        y *= iuPerDeviceUnit
        return DPoint(x, y)
    }

    public func userToDeviceSize(_ size: IPoint) -> DPoint {
        DPoint(Double(size.x) * plotScale * iuPerDeviceUnit, Double(size.y) * plotScale * iuPerDeviceUnit)
    }

    public func userToDeviceSize(_ size: Double) -> Double { size * plotScale * iuPerDeviceUnit }

    // MARK: - Arcs

    /// PLOTTER::Arc of a centre, a start angle and an angle from it
    open func arc(center: DPoint, start: EDAAngle, angle: EDAAngle, radius: Double, fill: PlotFill, width: Int) {
        polyArc(center: center, start: start, angle: angle, radius: radius, fill: fill, width: width)
    }

    /// polyArc: an arc made of lines 5 degrees apart
    public func polyArc(center: DPoint, start aStart: EDAAngle, angle: EDAAngle, radius: Double, fill: PlotFill, width: Int) {
        var startAngle = aStart
        var endAngle = startAngle + angle
        let delta = EDAAngle(degrees: 5)
        if angle < .zero { swap(&startAngle, &endAngle) }
        setCurrentLineWidth(width)
        // (the centre made whole as VECTOR2I of a VECTOR2D makes it)
        let c = center.truncated
        func at(_ a: EDAAngle) -> IPoint {
            IPoint(KiMath.round(center.x + radius * a.cos), KiMath.round(center.y + radius * a.sin))
        }
        let start = at(startAngle)
        if fill != .noFill {
            moveTo(c)
            lineTo(start)
        } else {
            moveTo(start)
        }
        var ii = startAngle + delta
        while ii < endAngle {
            lineTo(at(ii))
            ii += delta
        }
        let end = at(endAngle)
        if fill != .noFill {
            lineTo(end)
            finishTo(c)
        } else {
            finishTo(end)
        }
    }

    // MARK: - Thick shapes

    /// ThickOval: an oval's outline, two lines and two half circles
    open func thickOval(_ pos: IPoint, size aSize: IPoint, orient aOrient: EDAAngle, width: Int, _ data: PlotMetadata?) {
        setCurrentLineWidth(width, data)
        var orient = aOrient
        var size = aSize
        if size.x > size.y {
            swap(&size.x, &size.y)
            orient += .a90
        }
        let deltaxy = size.y - size.x
        let radius = size.x / 2
        let halfHeight = deltaxy / 2
        let corners = [IPoint(-radius, -halfHeight), IPoint(-radius, halfHeight), IPoint(0, halfHeight),
                       IPoint(radius, halfHeight), IPoint(radius, -halfHeight), IPoint(0, -halfHeight)]
            .map { KiMath.rotate($0, orient) + pos }
        moveTo(corners[0])
        finishTo(corners[1])
        arc(center: DPoint(corners[2]), start: .zero - orient, angle: .a180, radius: Double(radius), fill: .noFill, width: width)
        moveTo(corners[3])
        finishTo(corners[4])
        arc(center: DPoint(corners[5]), start: .zero - orient, angle: .zero - .a180, radius: Double(radius), fill: .noFill, width: width)
    }

    open func thickSegment(_ start: IPoint, _ end: IPoint, width: Int, _ data: PlotMetadata?) {
        if start == end {
            var diameter = width
            if width == Self.useDefaultLineWidth {
                setCurrentLineWidth(width, data)
                diameter = currentPenWidth
            } else if width == Self.doNotSetLineWidth {
                diameter = currentPenWidth
            }
            guard diameter >= 0 else { return }
            circle(start, diameter: diameter, fill: .filled, width: 0)
        } else {
            setCurrentLineWidth(width)
            moveTo(start)
            finishTo(end)
        }
    }

    open func thickArc(center: DPoint, start: EDAAngle, angle: EDAAngle, radius: Double, width: Int, _ data: PlotMetadata?) {
        arc(center: center, start: start, angle: angle, radius: radius, fill: .noFill, width: width)
    }

    /// ThickArc of a drawing's arc (EDA_SHAPE): its centre, start, middle and end
    public func thickArc(center: DPoint, start: DPoint, mid: DPoint, end: DPoint, width: Int, _ data: PlotMetadata?) {
        let startAngle = EDAAngle(start - center)
        let endAngle = EDAAngle(end - center)
        var angle = endAngle - startAngle
        let det = (end.x - start.x) * (mid.y - start.y) - (end.y - start.y) * (mid.x - start.x)
        angle = det <= 0 ? angle.normalized : angle.normalizedNegative
        let radius = (start - center).norm
        thickArc(center: center, start: startAngle, angle: angle, radius: radius, width: width, data)
    }

    open func thickRect(_ p1: IPoint, _ p2: IPoint, width: Int, _ data: PlotMetadata?) {
        rect(p1, p2, fill: .noFill, width: width, cornerRadius: 0)
    }

    open func thickCircle(_ pos: IPoint, diameter: Int, width: Int, _ data: PlotMetadata?) {
        circle(pos, diameter: diameter, fill: .noFill, width: width)
    }

    open func filledCircle(_ pos: IPoint, diameter: Int, _ data: PlotMetadata?) {
        circle(pos, diameter: diameter, fill: .filled, width: 0)
    }

    /// ThickPoly: a polygon set's first outline, drawn
    open func thickPoly(_ poly: PolySet, width: Int, _ data: PlotMetadata?) {
        guard let outline = poly.polygons.first?.first else { return }
        plotPoly(chain: outline, fill: .noFill, width: width, data)
    }

    /// PlotPoly of a SHAPE_LINE_CHAIN: its points, the first again where it is closed
    open func plotPoly(chain: LineChain, fill: PlotFill, width: Int, _ data: PlotMetadata? = nil) {
        var corners = chain.points
        if chain.isClosed, let first = corners.first, first != corners.last { corners.append(first) }
        plotPoly(corners, fill: fill, width: width, data)
    }

    /// BezierCurve: a curve made of lines (BEZIER_POLY::GetPoly)
    open func bezierCurve(_ start: IPoint, _ control1: IPoint, _ control2: IPoint, _ end: IPoint, tolerance: Int, width: Int) {
        let approx = Outlines.bezierPoints(start, control1, control2, end, maxError: tolerance <= 0 ? 10 : tolerance)
        setCurrentLineWidth(width)
        moveTo(start)
        if approx.count > 2 { for p in approx[1..<(approx.count - 1)] { lineTo(p) } }
        finishTo(end)
    }

    // MARK: - Markers (what a drill map marks holes with)

    /// MARKER_COUNT
    public static let markerCount = 58

    private static let markerPatterns: [UInt8] = [
        0o003, 0o100, 0o014, 0o040, 0o020,
        0o103, 0o017, 0o043, 0o023, 0o114, 0o140, 0o120, 0o054, 0o034, 0o060,
        0o117, 0o143, 0o123, 0o057, 0o037, 0o063, 0o154, 0o134, 0o074,
        0o174, 0o163, 0o157, 0o137, 0o077,
        0o177,
        0o110, 0o104, 0o101, 0o050, 0o044, 0o041, 0o030, 0o024, 0o021, 0o150, 0o144, 0o141, 0o130, 0o124, 0o121, 0o070,
        0o064, 0o061, 0o170, 0o164, 0o161,
        0o102, 0o042, 0o022, 0o142, 0o122, 0o062, 0o162]

    func markerSquare(_ position: IPoint, _ radius: Int) {
        let r = KiMath.round(Double(radius) / 1.4142)
        let corners = [IPoint(position.x + r, position.y + r), IPoint(position.x + r, position.y - r),
                       IPoint(position.x - r, position.y - r), IPoint(position.x - r, position.y + r),
                       IPoint(position.x + r, position.y + r)]
        plotPoly(corners, fill: .noFill, width: currentPenWidth, nil)
    }

    func markerCircle(_ position: IPoint, _ radius: Int) {
        circle(position, diameter: radius * 2, fill: .noFill, width: currentPenWidth)
    }

    func markerLozenge(_ position: IPoint, _ radius: Int) {
        let corners = [IPoint(position.x, position.y + radius), IPoint(position.x + radius, position.y),
                       IPoint(position.x, position.y - radius), IPoint(position.x - radius, position.y),
                       IPoint(position.x, position.y + radius)]
        plotPoly(corners, fill: .noFill, width: currentPenWidth, nil)
    }

    /// PLOTTER::Marker: one of the marks a drill map knows its tools by, made of a cross, a circle, a square, a
    /// lozenge and bars
    public func marker(_ position: IPoint, diameter: Int, shapeID: Int) {
        let radius = diameter / 2
        guard shapeID >= 0, shapeID < Self.markerCount else {
            markerCircle(position, radius)
            return
        }
        let pat = Self.markerPatterns[shapeID]
        if pat & 0o001 != 0 {
            moveTo(IPoint(position.x - radius, position.y - radius))
            finishTo(IPoint(position.x + radius, position.y + radius))
        }
        if pat & 0o002 != 0 {
            moveTo(IPoint(position.x + radius, position.y - radius))
            finishTo(IPoint(position.x - radius, position.y + radius))
        }
        if pat & 0o004 != 0 {
            moveTo(IPoint(position.x, position.y - radius))
            finishTo(IPoint(position.x, position.y + radius))
        }
        if pat & 0o010 != 0 {
            moveTo(IPoint(position.x - radius, position.y))
            finishTo(IPoint(position.x + radius, position.y))
        }
        if pat & 0o020 != 0 { markerLozenge(position, radius) }
        if pat & 0o040 != 0 { markerSquare(position, radius) }
        if pat & 0o100 != 0 { markerCircle(position, radius) }
    }

    // MARK: - Texts

    /// PLOTTER::Text: a text of a page's frame or a drill map's legend (no board item's) in KiCad's stroke font, its
    /// size's x below nothing where it is mirrored, each stroke's segment drawn with the pen set again
    open func text(_ pos: IPoint, color: PlotColor, _ text: String, angle: EDAAngle, size: IPoint, hAlign: Int, vAlign: Int,
                   penWidth aPenWidth: Int, italic: Bool, bold: Bool, _ data: PlotMetadata? = nil) {
        setColor(color)
        var penWidth = aPenWidth
        if penWidth == 0 && bold { penWidth = KiMath.round(Double(min(size.x, size.y)) / 5.0) }
        if penWidth < 0 { penWidth = -penWidth }
        var attrs = StrokeFont.Attributes()
        attrs.angle = angle
        attrs.strokeWidth = penWidth
        attrs.italic = italic
        attrs.bold = bold
        attrs.hAlign = hAlign
        attrs.vAlign = vAlign
        attrs.size = size
        if attrs.size.x < 0 {
            attrs.size.x = -attrs.size.x
            attrs.mirrored = true
        }
        for s in StrokeFont.segments(StrokeFont.draw(Array(text.unicodeScalars), position: pos, attrs)) {
            setCurrentLineWidth(penWidth)
            moveTo(s.a)
            lineTo(s.b)
            penFinish()
        }
    }

    /// PLOTTER::PlotText: a line of text in KiCad's stroke font, each of its strokes' segments drawn by itself
    /// (CALLBACK_GAL's stroke callback)
    func plotText(_ pos: IPoint, _ text: [Unicode.Scalar], _ attributes: StrokeFont.Attributes, _ data: PlotMetadata?,
                  color: PlotColor? = nil) {
        var attrs = attributes
        var penWidth = attrs.strokeWidth
        if let color { setColor(color) }
        setCurrentLineWidth(penWidth, data)
        if penWidth == 0 && attrs.bold { penWidth = KiMath.round(Double(min(attrs.size.x, attrs.size.y)) / 5.0) }
        if penWidth < 0 { penWidth = -penWidth }
        attrs.strokeWidth = penWidth
        for s in StrokeFont.segments(StrokeFont.draw(text, position: pos, attrs)) {
            moveTo(s.a)
            lineTo(s.b)
            penFinish()
        }
    }
}

/// A colour as plotters take one (COLOR4D), for the formats that have colours
public struct PlotColor: Sendable, Equatable {
    public var r, g, b, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { (self.r, self.g, self.b, self.a) = (r, g, b, a) }
    public static let black = PlotColor(0, 0, 0)
    public static let white = PlotColor(1, 1, 1)
    /// LIGHTGRAY of KiCad's colours by name (194 of 255)
    public static let lightGray = PlotColor(194.0 / 255.0, 194.0 / 255.0, 194.0 / 255.0)
    /// COLOR4D::UNSPECIFIED: no colour
    public static let unspecified = PlotColor(0, 0, 0, 0)

    /// FromCSSRGBA
    public static func css(_ r: Int, _ g: Int, _ b: Int, _ a: Double = 1) -> PlotColor {
        PlotColor(Double(min(max(r, 0), 255)) / 255.0, Double(min(max(g, 0), 255)) / 255.0, Double(min(max(b, 0), 255)) / 255.0,
                  min(max(a, 0), 1))
    }

    /// LegacyMix: two colours' reds, greens and blues or-ed
    public func legacyMix(_ other: PlotColor) -> PlotColor {
        func mix(_ a: Double, _ b: Double) -> Double { Double(UInt32(255.0 * a) | UInt32(255.0 * b)) / 255.0 }
        return PlotColor(mix(r, other.r), mix(g, other.g), mix(b, other.b), (other.a + a) / 2)
    }
}
