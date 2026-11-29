// Ported from KiCad 10.0.8: common/plotters/SVG_plotter.cpp with include/plotters/plotter.h (SVG_PLOTTER: an SVG
// file's header, the groups its pen, brush and line width are set by, lines, rectangles, circles, arcs, curves,
// polygons and texts), common/plotters/PS_plotter.cpp with include/plotters/plotters_pslike.h (PSLIKE_PLOTTER: pads
// drawn with the plotter's own shapes, colours in colour and in black and white), common/gr_text.cpp (GRTextWidth)
// and common/gal/color4d.cpp (COLOR4D's colours by name).
// Copyright (C) 1992-2020 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation

/// KiCad's PSLIKE_PLOTTER: what the plotters with PostScript's way of drawing share (SVG and PDF here): pads made of
/// circles, thick lines and polygons, and colours
open class PSLikePlotter: Plotter {
    public override init() { super.init() }

    /// emitSetRGBColor: the colour as the format sets it
    open func emitSetRGBColor(_ r: Double, _ g: Double, _ b: Double, _ a: Double) {}

    open override func setColor(_ color: PlotColor) {
        if colorMode {
            if negativeMode {
                emitSetRGBColor(1 - color.r, 1 - color.g, 1 - color.b, color.a)
            } else {
                emitSetRGBColor(color.r, color.g, color.b, color.a)
            }
        } else {
            // (black and white: everything black but what is white, which holes are drawn in on pads)
            let k: Double = color != .white ? 0 : 1
            if negativeMode {
                emitSetRGBColor(1 - k, 1 - k, 1 - k, 1.0)
            } else {
                emitSetRGBColor(k, k, k, 1.0)
            }
        }
    }

    open override func flashPadOval(_ pos: IPoint, size aSize: IPoint, orient aOrient: EDAAngle, _ data: PlotMetadata?) {
        var size = aSize
        var orient = aOrient
        if size.x > size.y {
            swap(&size.x, &size.y)
            orient += .a90
        }
        let delta = size.y - size.x
        let a = KiMath.rotate(IPoint(0, -delta / 2), orient)
        let b = KiMath.rotate(IPoint(0, delta / 2), orient)
        thickSegment(a + pos, b + pos, width: size.x, data)
    }

    open override func flashPadCircle(_ pos: IPoint, diameter: Int, _ data: PlotMetadata?) {
        circle(pos, diameter: diameter, fill: .filled, width: 0)
    }

    open override func flashPadRect(_ pos: IPoint, size: IPoint, orient: EDAAngle, _ data: PlotMetadata?) {
        let dx = size.x / 2, dy = size.y / 2
        var corners = [IPoint(pos.x - dx, pos.y + dy), IPoint(pos.x - dx, pos.y - dy), IPoint(pos.x + dx, pos.y - dy),
                       IPoint(pos.x + dx, pos.y + dy)].map { KiMath.rotate($0, around: pos, orient) }
        corners.append(corners[0])
        plotPoly(corners, fill: .filled, width: 0, data)
    }

    open override func flashPadRoundRect(_ pos: IPoint, size: IPoint, cornerRadius: Int, orient: EDAAngle, _ data: PlotMetadata?) {
        let outline = PadPolygon.roundChamferedRect(position: pos, size: size, rotation: orient, cornerRadius: cornerRadius,
                                                    chamferRatio: 0, chamferCorners: 0, inflate: 0, maxError: arcHighDef,
                                                    errorLocation: .inside)
        var corners = outline.points
        guard let first = corners.first else { return }
        corners.append(first)
        plotPoly(corners, fill: .filled, width: 0, data)
    }

    open override func flashPadCustom(_ pos: IPoint, size: IPoint, orient: EDAAngle, polygons: PolySet, _ data: PlotMetadata?) {
        for polygon in polygons.polygons {
            guard let outline = polygon.first, var corners = Optional(outline.points), let first = corners.first else { continue }
            corners.append(first)
            plotPoly(corners, fill: .filled, width: 0, data)
        }
    }

    open override func flashPadTrapez(_ pos: IPoint, corners aCorners: [IPoint], orient: EDAAngle, _ data: PlotMetadata?) {
        var corners = aCorners.prefix(4).map { KiMath.rotate($0, orient) + pos }
        guard let first = corners.first else { return }
        corners.append(first)
        plotPoly(corners, fill: .filled, width: 0, data)
    }
}

/// KiCad's SVG_PLOTTER: an SVG file, in millimetres with four decimals, as `kicad-cli pcb export svg` writes one
public final class SVGPlotter: PSLikePlotter {
    private var graphicsChanged = true
    private var fillMode = PlotFill.noFill
    private var penRGB: UInt32 = 0
    private var brushRGB: UInt32 = 0
    private var brushAlpha = 1.0
    /// The digits after the point (SetSvgCoordinatesFormat)
    public var precision = 4
    /// When the file is said to be made (its title's line)
    public var date = Date()
    public var timeZone = TimeZone.current

    public override init() { super.init() }

    @inline(__always) private func f(_ v: Double) -> String { String(format: "%.\(precision)f", v) }
    @inline(__always) private func f6(_ v: Double) -> String { String(format: "%f", v) }

    /// XmlEsc
    static func xmlEscape(_ s: String, attribute: Bool = false) -> String {
        var out = ""
        for c in s.unicodeScalars {
            switch c {
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "&": out += "&amp;"
            case "\r": out += "&#xD;"
            case "\"" where attribute: out += "&quot;"
            case "\t" where attribute: out += "&#x9;"
            case "\n" where attribute: out += "&#xA;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    public override func setViewport(offset: IPoint, iusPerDecimil: Double, scale: Double, mirror: Bool) {
        plotMirror = mirror
        yAxisReversed = true
        plotOffset = offset
        plotScale = scale
        self.iusPerDecimil = iusPerDecimil
        // (the page's size in mils made whole, then in the board's units)
        let mils = pageSizeMils.truncated
        paperSize = IPoint(Int(Double(mils.x) * 10.0 * iusPerDecimil), Int(Double(mils.y) * 10.0 * iusPerDecimil))
        let iusPerMM = iusPerDecimil / 2.54 * 1000
        iuPerDeviceUnit = 1 / iusPerMM
        precision = 4
    }

    private func setFillMode(_ fill: PlotFill) {
        if fillMode != fill {
            graphicsChanged = true
            fillMode = fill
        }
    }

    /// setSVGPlotStyle: the style of what follows, as a group of its own or as a path's
    private func setSVGPlotStyle(_ lineWidth: Int, isGroup: Bool = true, extraStyle: String = "") {
        if isGroup { output += "</g>\n<g " }
        output += "style=\""
        if fillMode == .noFill {
            output += "fill:none; "
        } else {
            output += "fill:#" + String(format: "%06X", brushRGB) + "; "
            output += "fill-opacity:" + f(brushAlpha) + "; "
        }
        let penW = userToDeviceSize(Double(lineWidth))
        if penW <= 0 {
            output += "stroke:none;"
        } else {
            output += "\nstroke:#" + String(format: "%06X", penRGB) + "; stroke-width:" + f(penW) + "; stroke-opacity:1; \n"
            output += "stroke-linecap:round; stroke-linejoin:round;"
        }
        output += extraStyle
        output += "\""
        if isGroup {
            output += ">"
            graphicsChanged = false
        }
        output += "\n"
    }

    public override func setCurrentLineWidth(_ aWidth: Int, _ data: PlotMetadata? = nil) {
        var width = aWidth
        if width == Self.doNotSetLineWidth { return }
        if width == Self.useDefaultLineWidth { width = defaultPenWidth }
        if width != currentPenWidth {
            graphicsChanged = true
            currentPenWidth = width
        }
    }

    /// StartLayer and EndLayer: a named group (what Inkscape shows as a layer)
    public func startLayer(_ name: String) {
        if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
        output += "<g id=\"\(name)\" inkscape:label=\"\(name)\" inkscape:groupmode=\"layer\">\n"
    }

    public func endLayer() {
        output += "</g>\n"
        output += "</g>\n"
        graphicsChanged = true
    }

    public override func emitSetRGBColor(_ r: Double, _ g: Double, _ b: Double, _ a: Double) {
        let red = UInt32(255.0 * r), green = UInt32(255.0 * g), blue = UInt32(255.0 * b)
        let rgb = (red << 16) | (green << 8) | blue
        if penRGB != rgb || brushAlpha != a {
            graphicsChanged = true
            penRGB = rgb
            brushRGB = rgb
            brushAlpha = a
        }
    }

    public override func rect(_ p1: IPoint, _ p2: IPoint, fill: PlotFill, width: Int, cornerRadius: Int = 0) {
        let org = IPoint(min(p1.x, p2.x), min(p1.y, p2.y)), end = IPoint(max(p1.x, p2.x), max(p1.y, p2.y))
        let orgDev = userToDevice(org), endDev = userToDevice(end)
        let x0 = min(orgDev.x, endDev.x), y0 = min(orgDev.y, endDev.y)
        let w = abs(endDev.x - orgDev.x), h = abs(endDev.y - orgDev.y)
        setFillMode(fill)
        setCurrentLineWidth(width)
        if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
        if w == 0.0 || h == 0.0 {
            output += "<line x1=\"\(f(x0))\" y1=\"\(f(y0))\" x2=\"\(f(x0 + w))\" y2=\"\(f(y0 + h))\" />\n"
        } else {
            output += "<rect x=\"\(f6(x0))\" y=\"\(f6(y0))\" width=\"\(f6(w))\" height=\"\(f6(h))\" rx=\"\(f6(userToDeviceSize(Double(cornerRadius))))\" />\n"
        }
    }

    public override func circle(_ pos: IPoint, diameter: Int, fill: PlotFill, width aWidth: Int) {
        let posDev = userToDevice(pos)
        var radius = userToDeviceSize(Double(diameter) / 2.0)
        setFillMode(fill)
        setCurrentLineWidth(aWidth)
        if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
        // (a circle thinner than its line is drawn filled)
        if fill == .noFill && diameter < currentPenWidth {
            setFillMode(.filled)
            let width = currentPenWidth
            setCurrentLineWidth(0)
            radius = userToDeviceSize(Double(diameter) / 2.0 + Double(width) / 2.0)
        }
        output += "<circle cx=\"\(f(posDev.x))\" cy=\"\(f(posDev.y))\" r=\"\(f(radius))\" /> \n"
    }

    public override func arc(center: DPoint, start aStart: EDAAngle, angle: EDAAngle, radius: Double, fill: PlotFill, width: Int) {
        if radius <= 0 {
            circle(center.truncated, diameter: width, fill: .filled, width: 0)
            return
        }
        var startAngle = EDAAngle.zero - aStart
        var endAngle = startAngle - angle
        if endAngle < startAngle { swap(&startAngle, &endAngle) }
        // (the centre made whole, as userToDeviceCoordinates takes it)
        let centreDevice = userToDevice(center.truncated)
        let radiusDevice = userToDeviceSize(radius)
        if plotMirror {
            if mirrorIsHorizontal {
                swap(&startAngle, &endAngle)
                startAngle = .a180 - startAngle
                endAngle = .a180 - endAngle
            } else {
                startAngle = .zero - startAngle
                endAngle = .zero - endAngle
            }
        }
        let start = KiMath.rotate(DPoint(radiusDevice, 0), startAngle) + centreDevice
        let end = KiMath.rotate(DPoint(radiusDevice, 0), endAngle) + centreDevice
        var theta1 = startAngle.radians
        if theta1 < 0 { theta1 += Double.pi * 2 }
        var theta2 = endAngle.radians
        if theta2 < 0 { theta2 += Double.pi * 2 }
        if theta2 < theta1 { theta2 += Double.pi * 2 }
        let flgArc = abs(theta2 - theta1) > Double.pi ? 1 : 0
        let flgSweep = 0
        if fill != .noFill {
            setFillMode(fill)
            setCurrentLineWidth(0)
            if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
            output += "<path d=\"M\(f(start.x)) \(f(start.y)) A\(f(radiusDevice)) \(f(radiusDevice)) 0.0 \(flgArc) \(flgSweep) \(f(end.x)) \(f(end.y)) L \(f(centreDevice.x)) \(f(centreDevice.y)) Z\" />\n"
        }
        setFillMode(.noFill)
        setCurrentLineWidth(width)
        if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
        output += "<path d=\"M\(f(start.x)) \(f(start.y)) A\(f(radiusDevice)) \(f(radiusDevice)) 0.0 \(flgArc) \(flgSweep) \(f(end.x)) \(f(end.y))\" />\n"
    }

    public override func bezierCurve(_ aStart: IPoint, _ control1: IPoint, _ control2: IPoint, _ aEnd: IPoint, tolerance: Int, width: Int) {
        setFillMode(.noFill)
        setCurrentLineWidth(width)
        if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
        let start = userToDevice(aStart), ctrl1 = userToDevice(control1), ctrl2 = userToDevice(control2), end = userToDevice(aEnd)
        output += "<path d=\"M\(f(start.x)),\(f(start.y)) C\(f(ctrl1.x)),\(f(ctrl1.y)) \(f(ctrl2.x)),\(f(ctrl2.y)) \(f(end.x)),\(f(end.y))\" />\n"
    }

    public override func plotPoly(_ corners: [IPoint], fill: PlotFill, width: Int, _ data: PlotMetadata? = nil) {
        guard corners.count > 1 else { return }
        setFillMode(fill)
        setCurrentLineWidth(width)
        output += "<path "
        setSVGPlotStyle(width, isGroup: false, extraStyle: fill == .noFill ? "fill:none" : "fill-rule:evenodd;")
        var pos = userToDevice(corners[0])
        output += "d=\"M \(f(pos.x)),\(f(pos.y))\n"
        if corners.count > 2 {
            for ii in 1..<(corners.count - 1) {
                pos = userToDevice(corners[ii])
                output += "\(f(pos.x)),\(f(pos.y))\n"
            }
        }
        if corners.first == corners.last {
            output += "Z\" /> \n"
        } else {
            pos = userToDevice(corners[corners.count - 1])
            output += "\(f(pos.x)),\(f(pos.y))\n\" /> \n"
        }
    }

    public override func penTo(_ pos: IPoint, _ plume: Character) {
        if plume == "Z" {
            if penState != "Z" {
                output += "\" />\n"
                penState = "Z"
                penLastPosition = IPoint(-1, -1)
            }
            return
        }
        if penState == "Z" {
            let posDev = userToDevice(pos)
            if fillMode != .noFill { setFillMode(.noFill) }
            if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
            output += "<path d=\"M\(f(posDev.x)) \(f(posDev.y))\n"
        } else if penState != plume || pos != penLastPosition {
            if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
            let posDev = userToDevice(pos)
            output += "L\(f(posDev.x)) \(f(posDev.y))\n"
        }
        penState = plume
        penLastPosition = pos
    }

    @discardableResult public override func startPlot(pageNumber: String = "") -> Bool {
        output += "<?xml version=\"1.0\" standalone=\"no\"?>\n"
            + " <!DOCTYPE svg PUBLIC \"-//W3C//DTD SVG 1.1//EN\" \n"
            + " \"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd\"> \n"
            + "<svg\n"
            + "  xmlns:svg=\"http://www.w3.org/2000/svg\"\n"
            + "  xmlns=\"http://www.w3.org/2000/svg\"\n"
            + "  xmlns:xlink=\"http://www.w3.org/1999/xlink\"\n"
            + "  xmlns:inkscape=\"http://www.inkscape.org/namespaces/inkscape\"\n"
            + "  version=\"1.1\"\n"
        let w = Double(paperSize.x) / iusPerDecimil * 2.54 / 1000, h = Double(paperSize.y) / iusPerDecimil * 2.54 / 1000
        output += "  width=\"\(f(w))mm\" height=\"\(f(h))mm\" viewBox=\"\(f(0)) \(f(0)) \(f(Double(paperSize.x) * iuPerDeviceUnit)) \(f(Double(paperSize.y) * iuPerDeviceUnit))\">\n"
        // (GetISO8601CurrentDateTime: the local time, with no zone)
        let stamp = GerberPlotter.isoCombined(date, timeZone)
        output += "<title>SVG Image created as \(Self.xmlEscape((fileName as NSString).lastPathComponent)) date \(stamp) </title>\n"
        output += "  <desc>Image generated by \(Self.xmlEscape(creator)) </desc>\n"
        output += "<g style=\"fill:#" + String(format: "%06X", brushRGB) + "; fill-opacity:" + f(brushAlpha) + ";stroke:#"
            + String(format: "%06X", penRGB) + "; stroke-opacity:" + f(1.0) + ";\n"
        output += "stroke-linecap:round; stroke-linejoin:round;\"\n"
        output += " transform=\"translate(0 0) scale(1 1)\">\n"
        return true
    }

    @discardableResult public override func endPlot() -> Bool {
        output += "</g> \n</svg>\n"
        return true
    }

    /// SVG_PLOTTER::PlotText: a board's text, as Text draws it (mirrored where its size's x is below nothing)
    override func plotText(_ aPos: IPoint, _ text: [Unicode.Scalar], _ attributes: StrokeFont.Attributes, _ data: PlotMetadata?,
                           color: PlotColor? = nil) {
        var size = attributes.size
        if attributes.mirrored { size.x = -size.x }
        self.text(aPos, color: color ?? .unspecified, String(String.UnicodeScalarView(text)), angle: attributes.angle, size: size,
                  hAlign: attributes.hAlign, vAlign: attributes.vAlign, penWidth: attributes.strokeWidth,
                  italic: attributes.italic, bold: attributes.bold, data)
    }

    /// SVG_PLOTTER::Text: the text hidden, for it to be found and read, then drawn stroke by stroke (PLOTTER::Text)
    public override func text(_ aPos: IPoint, color: PlotColor, _ aText: String, angle: EDAAngle, size aSize: IPoint, hAlign: Int,
                              vAlign: Int, penWidth: Int, italic: Bool, bold: Bool, _ data: PlotMetadata? = nil) {
        setFillMode(.noFill)
        setColor(color)
        setCurrentLineWidth(penWidth)
        if graphicsChanged { setSVGPlotStyle(currentPenWidth) }
        var textPos = aPos
        let hjust = hAlign == 0 ? "middle" : hAlign > 0 ? "end" : "start"
        switch vAlign {
        case 0: textPos.y += aSize.y / 2
        case -1: textPos.y += aSize.y
        default: break
        }
        let scalars = Array(aText.unicodeScalars)
        let width = StrokeFont.stringBoundaryLimits(scalars, size: aSize, thickness: currentPenWidth, bold: bold, italic: italic).x
        let textSize = IPoint(abs(width), abs(aSize.x * 4 / 3))
        let anchorDev = userToDevice(aPos), textDev = userToDevice(textPos), sizeDev = userToDeviceSize(textSize)
        let string = Self.xmlEscape(aText)
        let turned = angle.degrees != 0
        if turned {
            output += "<g transform=\"rotate(\(f6(plotMirror ? angle.degrees : -angle.degrees)) \(f(anchorDev.x)) \(f(anchorDev.y)))\">\n"
        }
        output += "<text x=\"\(f(textDev.x))\" y=\"\(f(textDev.y))\"\n"
        if plotMirror != (aSize.x < 0) {
            output += "transform=\"scale(-1 1) translate(\(f6(-2 * textDev.x)) 0)\"\n"
        }
        output += "textLength=\"\(f(sizeDev.x))\" font-size=\"\(f(sizeDev.y))\" lengthAdjust=\"spacingAndGlyphs\"\n"
            + "text-anchor=\"\(hjust)\" opacity=\"0\" stroke-opacity=\"0\">\(string)</text>\n"
        if turned { output += "</g>\n" }
        output += "<g class=\"stroked-text\"><desc>\(string)</desc>\n"
        super.text(aPos, color: color, aText, angle: angle, size: aSize, hAlign: hAlign, vAlign: vAlign, penWidth: currentPenWidth,
                   italic: italic, bold: bold)
        output += "</g>"
    }
}
