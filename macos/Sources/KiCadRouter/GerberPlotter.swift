// Ported from KiCad 10.0.8: common/plotters/GERBER_plotter.cpp with include/plotters/plotter_gerber.h (GERBER_PLOTTER:
// RS-274X with X2 attributes; apertures chosen and listed, pads flashed with standard apertures and aperture macros,
// regions, arcs, object attributes), include/plotters/gbr_plotter_apertures.h (APERTURE and the free polygon macros),
// include/plotters/gbr_plotter_aperture_macros.h (the macros' texts) and common/gbr_metadata.cpp (the aperture
// attributes' texts, FormatNetAttribute, the strings' escaping, the creation date and a project's GUID).
// Copyright (C) 2019-2023 Jean-Pierre Charras; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation

/// printf's %f, as fmt's {:#f} writes a number in a Gerber file
@inline(__always) func gerberF(_ v: Double) -> String { String(format: "%f", v) }

/// KiCad's GERBER_PLOTTER
public final class GerberPlotter: Plotter {
    /// An aperture (APERTURE)
    struct Aperture {
        enum Kind: Int {
            case circle = 1, rect, plotting, oval, regularPoly, regularPoly3, regularPoly4, regularPoly5, regularPoly6,
                 regularPoly7, regularPoly8, regularPoly9, regularPoly10, regularPoly11, regularPoly12, roundRect,
                 rotRect, outline4P, outline5P, outline6P, outline7P, outline8P, rotatedOval, freePolygon
        }

        var kind: Kind
        var size = IPoint.zero
        var corners: [IPoint] = []
        var radius = 0
        var rotation = EDAAngle.zero
        var dCode = 0
        var attribute = 0
        var customAttribute = ""

        var diameter: Int { kind == .circle || kind == .plotting ? size.x : radius * 2 }
    }

    var apertures: [Aperture] = []
    var currentApertureIndex = -1
    var apertureAttribute = 0
    public var unitInch = false
    public var unitFormat = 6
    public var useX2Format = true
    public var useNetAttributes = true
    public var disableApertureMacros = false
    var hasApertureRoundRect = false
    var hasApertureRotOval = false
    var hasApertureRotRect = false
    var hasApertureOutline4P = false
    var hasApertureChamferedRect = false
    /// The free polygon macros (APER_MACRO_FREEPOLY_LIST)
    var freePolygons: [[IPoint]] = []
    /// The last object attributes written (m_objectAttributesDictionary)
    var objectAttributes = ""
    /// The build's version, as KiCad names itself in what it writes (GetBuildVersion)
    public var buildVersion = ""
    /// When the file is made, for its header
    public var date = Date()
    public var timeZone = TimeZone.current

    public override var isGerber: Bool { true }

    public override init() { super.init() }

    public override func setViewport(offset: IPoint, iusPerDecimil: Double, scale: Double, mirror: Bool) {
        plotMirror = false
        plotOffset = offset
        plotScale = 1
        self.iusPerDecimil = iusPerDecimil
        iuPerDeviceUnit = pow(10.0, Double(unitFormat)) / (iusPerDecimil * 10000.0)
        paperSize = .zero
    }

    /// SetGerberCoordinatesFormat (called once the viewport is set)
    public func setCoordinatesFormat(_ resolution: Int, inches: Bool = false) {
        unitInch = inches
        unitFormat = resolution
        iuPerDeviceUnit = pow(10.0, Double(unitFormat)) / (iusPerDecimil * 10000.0)
        if !unitInch { iuPerDeviceUnit *= 25.4 }
    }

    func emitDcode(_ pt: DPoint, _ dcode: Int) {
        write("X\(KiMath.round(pt.x))Y\(KiMath.round(pt.y))D\(dcode < 10 ? "0" : "")\(dcode)*")
    }

    func clearNetAttribute() {
        if objectAttributes.isEmpty { return }
        write(useX2Format ? "%TD*%" : "G04 #@! TD*")
        objectAttributes = ""
    }

    public override func startBlock() { endBlock() }
    public override func endBlock() { clearNetAttribute() }

    func formatNetAttribute(_ data: PlotMetadata?) {
        guard let data, useNetAttributes else { return }
        guard let (text, clear) = Self.formatNetAttribute(&objectAttributes, data, useX1StructuredComment: !useX2Format) else { return }
        if clear {
            // (clearNetAttribute writes by the dictionary FormatNetAttribute has just set anew)
            if !objectAttributes.isEmpty { write(useX2Format ? "%TD*%" : "G04 #@! TD*") }
        }
        if clear {
            // (and empties it: the attributes are then written whole)
            objectAttributesCleared()
        }
        if !text.isEmpty { output += text }
    }

    private func objectAttributesCleared() { objectAttributes = "" }

    // MARK: - The file

    public override func startPlot(pageNumber: String = "") -> Bool {
        hasApertureRoundRect = false
        hasApertureRotOval = false
        hasApertureRotRect = false
        hasApertureOutline4P = false
        hasApertureChamferedRect = false
        freePolygons.removeAll()
        output = ""
        for line in headerExtraLines where !line.isEmpty { write(line) }
        let leading = unitInch ? 3 : 4
        write("%FSLAX\(leading)\(unitFormat)Y\(leading)\(unitFormat)*%")
        write("G04 Gerber Fmt \(leading).\(unitFormat), Leading zero omitted, Abs format (unit \(unitInch ? "inch" : "mm"))*")
        write("G04 Created by KiCad (\(creator) \(buildVersion)) date \(Self.isoCombined(date, timeZone, separator: " "))*")
        write(unitInch ? "%MOIN*%" : "%MOMM*%")
        write("%LPD*%")
        write("G01*")
        write("G04 APERTURE LIST*")
        let penMin = Int(0.1 * iusPerDecimil * 10000 / 25.4)
        defaultPenWidth = max(defaultPenWidth, penMin)
        return true
    }

    public override func endPlot() -> Bool {
        write("M02*")
        let work = output
        output = ""
        output.reserveCapacity(work.utf8.count + 4096)
        for line in work.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
            output += line
            output += "\n"
            if line == "G04 APERTURE LIST*" {
                if hasApertureRoundRect || hasApertureRotOval || hasApertureOutline4P || hasApertureRotRect
                    || hasApertureChamferedRect || !freePolygons.isEmpty {
                    write("G04 Aperture macros list*")
                    if hasApertureRoundRect { output += Self.macroRoundRect }
                    if hasApertureRotOval { output += Self.macroOval }
                    if hasApertureRotRect { output += Self.macroRotRect }
                    if hasApertureOutline4P { output += Self.macroOutline(4) }
                    if hasApertureChamferedRect {
                        for n in 5...8 { output += Self.macroOutline(n) }
                    }
                    if !freePolygons.isEmpty {
                        var fscale = 0.0001 * plotScale / iusPerDecimil
                        if !unitInch { fscale *= 25.4 }
                        for (id, corners) in freePolygons.enumerated() { formatFreePolygon(corners, id, fscale) }
                    }
                    write("G04 Aperture macros list end*")
                }
                writeApertureList()
                write("G04 APERTURE END LIST*")
            }
        }
        return true
    }

    /// APER_MACRO_FREEPOLY::Format
    private func formatFreePolygon(_ corners: [IPoint], _ id: Int, _ scale: Double) {
        write("%AMFreePoly\(id)*")
        output += "4,1,\(corners.count),"
        var onLine = 0
        for ii in 0...corners.count {
            let c = corners[ii >= corners.count ? 0 : ii]
            output += "\(gerberF(Double(c.x) * scale)),\(gerberF(Double(-c.y) * scale)),"
            onLine += 1
            if onLine >= 20 {
                output += "\n"
                onLine = 0
            }
        }
        write("$1*%")
    }

    // MARK: - Apertures

    public override func setCurrentLineWidth(_ aWidth: Int, _ data: PlotMetadata? = nil) {
        var width = aWidth
        if width == Self.doNotSetLineWidth { return }
        if width == Self.useDefaultLineWidth { width = defaultPenWidth }
        selectAperture(size: IPoint(width, width), radius: 0, rotation: .zero, kind: .plotting,
                       attribute: data?.apertureAttribute.rawValue ?? 0, custom: data?.customAttribute ?? "")
        currentPenWidth = width
    }

    func getOrCreateAperture(size: IPoint, radius: Int, rotation: EDAAngle, kind: Aperture.Kind, attribute: Int, custom: String) -> Int {
        var lastDCode = 9
        for (idx, tool) in apertures.enumerated() {
            lastDCode = tool.dCode
            if tool.kind == kind && tool.size == size && tool.radius == radius && tool.rotation == rotation
                && tool.attribute == attribute && tool.customAttribute == custom {
                return idx
            }
        }
        apertures.append(Aperture(kind: kind, size: size, radius: radius, rotation: rotation, dCode: lastDCode + 1,
                                  attribute: attribute, customAttribute: custom))
        return apertures.count - 1
    }

    /// polyCompare: the same corners, to within 2 nm
    static func polyCompare(_ a: [IPoint], _ b: [IPoint]) -> Bool {
        guard a.count == b.count else { return false }
        for (p, q) in zip(a, b) where abs(p.x - q.x) > 2 || abs(p.y - q.y) > 2 { return false }
        return true
    }

    func findFreePolygon(_ corners: [IPoint]) -> Int { freePolygons.firstIndex { Self.polyCompare($0, corners) } ?? -1 }

    func getOrCreateAperture(corners: [IPoint], rotation: EDAAngle, kind: Aperture.Kind, attribute: Int, custom: String) -> Int {
        var lastDCode = 9
        if kind == .freePolygon && findFreePolygon(corners) < 0 { freePolygons.append(corners) }
        for (idx, tool) in apertures.enumerated() {
            lastDCode = tool.dCode
            if tool.kind == kind && tool.corners.count == corners.count && tool.rotation == rotation
                && tool.attribute == attribute && tool.customAttribute == custom && Self.polyCompare(tool.corners, corners) {
                return idx
            }
        }
        apertures.append(Aperture(kind: kind, corners: corners, rotation: rotation, dCode: lastDCode + 1,
                                  attribute: attribute, customAttribute: custom))
        return apertures.count - 1
    }

    func selectAperture(size: IPoint, radius: Int, rotation: EDAAngle, kind: Aperture.Kind, attribute: Int, custom: String) {
        var change = currentApertureIndex < 0
        if !change {
            let cur = apertures[currentApertureIndex]
            change = cur.kind != kind || cur.size != size || cur.radius != radius || cur.rotation != rotation
                || cur.attribute != attribute || cur.customAttribute != custom
        }
        if change {
            currentApertureIndex = getOrCreateAperture(size: size, radius: radius, rotation: rotation, kind: kind,
                                                       attribute: attribute, custom: custom)
            write("D\(apertures[currentApertureIndex].dCode)*")
        }
    }

    func selectAperture(corners: [IPoint], rotation: EDAAngle, kind: Aperture.Kind, attribute: Int, custom: String) {
        var change = currentApertureIndex < 0
        if !change {
            let cur = apertures[currentApertureIndex]
            change = cur.kind != kind || cur.corners.count != corners.count || cur.rotation != rotation
                || cur.corners != corners || cur.attribute != attribute || cur.customAttribute != custom
        }
        if change {
            currentApertureIndex = getOrCreateAperture(corners: corners, rotation: rotation, kind: kind, attribute: attribute,
                                                       custom: custom)
            write("D\(apertures[currentApertureIndex].dCode)*")
        }
    }

    func selectApertureWithAttributes(_ pos: IPoint, _ data: PlotMetadata?, size: IPoint, radius: Int, angle: EDAAngle,
                                      kind: Aperture.Kind) {
        let dev = userToDevice(pos)
        selectAperture(size: size, radius: radius, rotation: angle, kind: kind,
                       attribute: data?.apertureAttribute.rawValue ?? 0, custom: data?.customAttribute ?? "")
        formatNetAttribute(data)
        emitDcode(dev, 3)
    }

    func writeApertureList() {
        let x1 = !useX2Format
        for tool in apertures {
            var fscale = 0.0001 * plotScale / iusPerDecimil
            if !unitInch { fscale *= 25.4 }
            let attribute = tool.attribute
            if attribute != apertureAttribute {
                output += Self.formatApertureAttribute(GerberApertureAttribute(rawValue: attribute) ?? .none,
                                                       useX1StructuredComment: x1, custom: tool.customAttribute)
            }
            output += "%ADD\(tool.dCode)"
            func f(_ v: Int) -> String { gerberF(Double(v) * fscale) }
            switch tool.kind {
            case .circle:
                write("C,\(f(tool.diameter))*%")
            case .rect:
                write("R,\(f(tool.size.x))X\(f(tool.size.y))*%")
            case .plotting:
                write("C,\(f(tool.size.x))*%")
            case .oval:
                write("O,\(f(tool.size.x))X\(f(tool.size.y))*%")
            case .regularPoly, .regularPoly3, .regularPoly4, .regularPoly5, .regularPoly6, .regularPoly7, .regularPoly8,
                 .regularPoly9, .regularPoly10, .regularPoly11, .regularPoly12:
                write("P,\(f(tool.diameter))X\(tool.kind.rawValue - Aperture.Kind.regularPoly3.rawValue + 3)X\(gerberF(tool.rotation.degrees))*%")
            case .roundRect:
                var half = IPoint(tool.size.x / 2 - tool.radius, tool.size.y / 2 - tool.radius)
                half.x = max(half.x, 10)
                half.y = max(half.y, 10)
                let corners = [IPoint(-half.x, -half.y), IPoint(half.x, -half.y), IPoint(half.x, half.y), IPoint(-half.x, half.y)]
                    .map { KiMath.rotate($0, .zero - tool.rotation) }
                output += "RoundRect,\(f(tool.radius))X"
                for c in corners { output += "\(f(c.x))X\(f(c.y))X" }
                write("0*%")
            case .rotRect:
                write("RotRect,\(f(tool.size.x))X\(f(tool.size.y))X\(gerberF(tool.rotation.degrees))*%")
            case .outline4P, .outline5P, .outline6P, .outline7P, .outline8P:
                output += "Outline\(tool.kind.rawValue - Aperture.Kind.outline4P.rawValue + 4)P,"
                for c in tool.corners { output += "\(f(c.x))X\(f(-c.y))X" }
                write("\(gerberF(tool.rotation.degrees))*%")
            case .rotatedOval:
                let segLen = tool.size.x - tool.size.y
                let start = KiMath.rotate(IPoint(segLen / 2, 0), tool.rotation)
                let end = KiMath.rotate(IPoint(-segLen / 2, 0), tool.rotation)
                write("HorizOval,\(f(tool.size.y))X\(f(start.x))X\(f(-start.y))X\(f(end.x))X\(f(-end.y))X0*%")
            case .freePolygon:
                write("FreePoly\(findFreePolygon(tool.corners)),\(gerberF(tool.rotation.degrees))*%")
            }
            apertureAttribute = attribute
            if attribute != 0 {
                write(useX2Format ? "%TD*%" : "G04 #@! TD*")
                apertureAttribute = 0
            }
        }
    }

    // MARK: - Drawing

    public override func penTo(_ pos: IPoint, _ plume: Character) {
        let dev = userToDevice(pos)
        switch plume {
        case "U": emitDcode(dev, 2)
        case "D": emitDcode(dev, 1)
        default: break
        }
        penState = plume
    }

    public override func rect(_ p1: IPoint, _ p2: IPoint, fill: PlotFill, width: Int, cornerRadius: Int = 0) {
        plotPoly([p1, IPoint(p1.x, p2.y), p2, IPoint(p2.x, p1.y), p1], fill: fill, width: width, nil)
    }

    public override func circle(_ center: IPoint, diameter: Int, fill: PlotFill, width: Int) {
        arc(center: DPoint(center), start: .zero, angle: .a180, radius: Double(diameter / 2), fill: fill, width: width)
        arc(center: DPoint(center), start: .a180, angle: .a180, radius: Double(diameter / 2), fill: fill, width: width)
    }

    public override func arc(center: DPoint, start: EDAAngle, angle: EDAAngle, radius: Double, fill: PlotFill, width: Int) {
        setCurrentLineWidth(width)
        let arcLength = abs(radius * angle.radians)
        if arcLength < 100 || abs(angle.degrees) < 0.1 {
            polyArc(center: center, start: start, angle: angle, radius: radius, fill: fill, width: currentPenWidth)
        } else {
            plotArc(center: center.truncated, start: start, end: start + angle, radius: radius, inRegion: false)
        }
    }

    /// plotArc of a SHAPE_ARC
    func plotArc(_ arc: ShapeArc, inRegion: Bool) {
        let start = arc.start, end = arc.end, center = arc.center
        if !inRegion { moveTo(start) } else { lineTo(start) }
        let devEnd = userToDevice(end)
        let devStart = userToDevice(start)
        let devCenter = userToDevice(center)
        let devRelCenter = DPoint(devCenter.x - devStart.x, devCenter.y - devStart.y)
        let deviceArc = ShapeArc(start: devStart.truncated, mid: userToDevice(arc.mid).truncated, end: devEnd.truncated)
        write("G75*")
        write(deviceArc.isClockwise ? "G02*" : "G03*")
        write("X\(KiMath.round(devEnd.x))Y\(KiMath.round(devEnd.y))I\(KiMath.round(devRelCenter.x))J\(KiMath.round(devRelCenter.y))D01*")
        write("G01*")
    }

    /// plotArc of a centre, the angles it starts and ends at and its radius
    func plotArc(center: IPoint, start: EDAAngle, end: EDAAngle, radius: Double, inRegion: Bool) {
        let s = IPoint(KiMath.round(Double(center.x) + radius * start.cos), KiMath.round(Double(center.y) + radius * start.sin))
        if !inRegion { moveTo(s) } else { lineTo(s) }
        let e = IPoint(KiMath.round(Double(center.x) + radius * end.cos), KiMath.round(Double(center.y) + radius * end.sin))
        let devEnd = userToDevice(e)
        let devStart = userToDevice(s)
        let devCenter = userToDevice(center)
        let rel = DPoint(devCenter.x - devStart.x, devCenter.y - devStart.y)
        write("G75*")
        write(start > end ? "G03*" : "G02*")
        write("X\(KiMath.round(devEnd.x))Y\(KiMath.round(devEnd.y))I\(KiMath.round(rel.x))J\(KiMath.round(rel.y))D01*")
        write("G01*")
    }

    /// A SHAPE_LINE_CHAIN as the plotter takes one: its points, the arc each is of (-1 for none), the arcs, and
    /// whether it is closed
    struct Chain {
        var points: [IPoint]
        var arcIndex: [Int]
        var arcs: [ShapeArc]
        var closed: Bool

        init(_ c: LineChain) {
            points = c.points
            arcIndex = c.points.indices.map { c.arcIndex($0) }
            arcs = c.arcs
            closed = c.isClosed
        }

        /// A rounded rectangle's outline (closed)
        init(_ c: BoardWorld.ArcChain) {
            points = c.points
            arcIndex = c.points.indices.map { c.arcIndex($0) }
            arcs = c.arcs
            closed = true
        }
    }

    private func apertureFunction(_ data: PlotMetadata?) -> String {
        data.map { Self.formatApertureAttribute($0.apertureAttribute, useX1StructuredComment: !useX2Format, custom: $0.customAttribute) } ?? ""
    }

    /// PlotGerberRegion: a filled polygon as a region, with its aperture function as a region's attribute
    func plotGerberRegion(_ chain: Chain, _ data: PlotMetadata?) {
        guard chain.points.count > 2 else { return }
        let attrib = apertureFunction(data)
        if !attrib.isEmpty { output += attrib }
        plotPoly(chain, fill: .filled, width: 0, data)
        if !attrib.isEmpty { write(useX2Format ? "%TD.AperFunction*%" : "G04 #@! TD.AperFunction*") }
    }

    public func plotGerberRegion(chain: LineChain, _ data: PlotMetadata?) { plotGerberRegion(Chain(chain), data) }

    public func plotGerberRegion(_ corners: [IPoint], _ data: PlotMetadata?) {
        guard corners.count > 2 else { return }
        let attrib = apertureFunction(data)
        if !attrib.isEmpty { output += attrib }
        plotPoly(corners, fill: .filled, width: 0, data)
        if !attrib.isEmpty { write(useX2Format ? "%TD.AperFunction*%" : "G04 #@! TD.AperFunction*") }
    }

    /// PlotPolyAsRegion: its outline drawn, where it has a width or no fill, and its fill as a region
    func plotPolyAsRegion(_ chain: Chain, fill: PlotFill, width: Int, _ data: PlotMetadata?) {
        if width != 0 || fill == .noFill { plotPoly(chain, fill: .noFill, width: width, data) }
        if fill != .noFill { plotGerberRegion(chain, data) }
    }

    public func plotPolyAsRegion(_ chain: LineChain, fill: PlotFill, width: Int, _ data: PlotMetadata?) {
        plotPolyAsRegion(Chain(chain), fill: fill, width: width, data)
    }

    public override func plotPoly(chain: LineChain, fill: PlotFill, width: Int, _ data: PlotMetadata? = nil) {
        plotPoly(Chain(chain), fill: fill, width: width, data)
    }

    /// PlotPoly of a SHAPE_LINE_CHAIN, its arcs drawn as arcs
    func plotPoly(_ chain: Chain, fill: PlotFill, width: Int, _ data: PlotMetadata?) {
        let n = chain.points.count
        guard n > 1 else { return }
        formatNetAttribute(data)
        func body() {
            var ii = 1
            while ii < n {
                let arcindex = chain.arcIndex[ii]
                if arcindex < 0 {
                    lineTo(chain.points[ii])
                } else {
                    plotArc(chain.arcs[arcindex], inRegion: true)
                    while ii + 1 < n && arcindex == chain.arcIndex[ii + 1] { ii += 1 }
                }
                ii += 1
            }
        }
        if fill != .noFill {
            write("G36*")
            moveTo(chain.points[0])
            write("G01*")
            body()
            if chain.points[0] != chain.points[n - 1] { finishTo(chain.points[0]) }
            write("G37*")
        } else if width != 0 {
            setCurrentLineWidth(width, data)
            moveTo(chain.points[0])
            body()
            if chain.points[0] != chain.points[n - 1] && chain.closed { lineTo(chain.points[0]) }
            penFinish()
        }
    }

    public override func plotPoly(_ corners: [IPoint], fill: PlotFill, width: Int, _ data: PlotMetadata? = nil) {
        guard corners.count > 1 else { return }
        formatNetAttribute(data)
        if fill != .noFill {
            write("G36*")
            moveTo(corners[0])
            write("G01*")
            for p in corners.dropFirst() { lineTo(p) }
            if corners[0] != corners[corners.count - 1] { finishTo(corners[0]) }
            write("G37*")
        }
        if width != 0 || fill == .noFill {
            setCurrentLineWidth(width, data)
            moveTo(corners[0])
            for p in corners.dropFirst() { lineTo(p) }
            if fill != .noFill && corners[corners.count - 1] != corners[0] { lineTo(corners[0]) }
            penFinish()
        }
    }

    public override func thickSegment(_ start: IPoint, _ end: IPoint, width: Int, _ data: PlotMetadata?) {
        formatNetAttribute(data)
        setCurrentLineWidth(width, data)
        if start == end {
            moveTo(start)
            finishTo(end)
            return
        }
        super.thickSegment(start, end, width: Self.doNotSetLineWidth, data)
    }

    public override func thickArc(center: DPoint, start: EDAAngle, angle: EDAAngle, radius: Double, width: Int, _ data: PlotMetadata?) {
        formatNetAttribute(data)
        setCurrentLineWidth(width, data)
        super.thickArc(center: center, start: start, angle: angle, radius: radius, width: Self.doNotSetLineWidth, data)
    }

    public override func thickRect(_ p1: IPoint, _ p2: IPoint, width: Int, _ data: PlotMetadata?) {
        formatNetAttribute(data)
        setCurrentLineWidth(width, data)
        super.thickRect(p1, p2, width: Self.doNotSetLineWidth, data)
    }

    public override func thickCircle(_ pos: IPoint, diameter: Int, width: Int, _ data: PlotMetadata?) {
        formatNetAttribute(data)
        setCurrentLineWidth(width, data)
        super.thickCircle(pos, diameter: diameter, width: Self.doNotSetLineWidth, data)
    }

    public override func filledCircle(_ pos: IPoint, diameter: Int, _ data: PlotMetadata?) {
        formatNetAttribute(data)
        // (a filled circle is a ring half its diameter wide, drawn at half its diameter)
        setCurrentLineWidth(diameter / 2, data)
        circle(pos, diameter: diameter / 2, fill: .noFill, width: Self.doNotSetLineWidth)
    }

    public override func thickPoly(_ poly: PolySet, width: Int, _ data: PlotMetadata?) {
        formatNetAttribute(data)
        setCurrentLineWidth(width, data)
        super.thickPoly(poly, width: Self.doNotSetLineWidth, data)
    }

    // MARK: - Pads

    public override func flashPadCircle(_ pos: IPoint, diameter: Int, _ data: PlotMetadata?) {
        selectApertureWithAttributes(pos, data, size: IPoint(diameter, diameter), radius: 0, angle: .zero, kind: .circle)
    }

    /// EDA_ANGLE::IsCardinal and IsCardinal90
    static func isCardinal(_ a: EDAAngle) -> Bool {
        var test = a.degrees
        while test < 0.0 { test += 90.0 }
        while test >= 90.0 { test -= 90.0 }
        return test == 0.0
    }

    static func isCardinal90(_ a: EDAAngle) -> Bool {
        var test = abs(a.degrees)
        while test >= 180.0 { test -= 180.0 }
        return test == 90.0
    }

    public override func flashPadOval(_ pos: IPoint, size aSize: IPoint, orient aOrient: EDAAngle, _ data: PlotMetadata?) {
        var size = aSize
        var orient = aOrient.normalized
        if Self.isCardinal(orient) {
            if Self.isCardinal90(orient) { swap(&size.x, &size.y) }
            selectApertureWithAttributes(pos, data, size: size, radius: 0, angle: .zero, kind: .oval)
        } else if !disableApertureMacros {
            hasApertureRotOval = true
            if size.x < size.y {
                swap(&size.x, &size.y)
                orient += .a90
                if orient > .a180 { orient -= .a180 }
            }
            selectApertureWithAttributes(pos, data, size: size, radius: 0, angle: orient, kind: .rotatedOval)
        } else {
            flashPadRoundRect(pos, size: aSize, cornerRadius: min(aSize.x, aSize.y) / 2, orient: orient, data)
        }
    }

    public override func flashPadRect(_ pos: IPoint, size aSize: IPoint, orient: EDAAngle, _ data: PlotMetadata?) {
        var size = aSize
        if Self.isCardinal(orient) {
            if Self.isCardinal90(orient) { swap(&size.x, &size.y) }
            selectApertureWithAttributes(pos, data, size: size, radius: 0, angle: .zero, kind: .rect)
        } else if !disableApertureMacros {
            hasApertureRotRect = true
            selectApertureWithAttributes(pos, data, size: size, radius: 0, angle: orient, kind: .rotRect)
        } else {
            let coord = [IPoint(-size.x / 2, size.y / 2), IPoint(-size.x / 2, -size.y / 2), IPoint(size.x / 2, -size.y / 2),
                         IPoint(size.x / 2, size.y / 2)]
            flashPadTrapez(pos, corners: coord, orient: orient, data)
        }
    }

    public override func flashPadRoundRect(_ pos: IPoint, size: IPoint, cornerRadius: Int, orient: EDAAngle, _ data: PlotMetadata?) {
        if !disableApertureMacros {
            hasApertureRoundRect = true
            selectApertureWithAttributes(pos, data, size: size, radius: cornerRadius, angle: orient, kind: .roundRect)
            return
        }
        var attrib = ""
        if let data {
            formatNetAttribute(data)
            attrib = Self.formatApertureAttribute(data.apertureAttribute, useX1StructuredComment: !useX2Format, custom: data.customAttribute)
            if !attrib.isEmpty { output += attrib }
        }
        plotRoundRectAsRegion(pos, size: size, cornerRadius: cornerRadius, orient: orient)
        if !attrib.isEmpty { write(useX2Format ? "%TD.AperFunction*%" : "G04 #@! TD.AperFunction*") }
    }

    func plotRoundRectAsRegion(_ rectCenter: IPoint, size: IPoint, cornerRadius r: Int, orient: EDAAngle) {
        struct Edge {
            var start, end, center: IPoint
            var arcAngleStart: EDAAngle
        }
        let hx = size.x / 2, hy = size.y / 2
        var outline = [
            Edge(start: IPoint(-hx, hy - r), end: IPoint(-hx, -hy + r), center: IPoint(-hx + r, -hy + r), arcAngleStart: orient + .a180),
            Edge(start: IPoint(-hx + r, -hy), end: IPoint(hx - r, -hy), center: IPoint(hx - r, -hy + r), arcAngleStart: orient + .a90),
            Edge(start: IPoint(hx, -hy + r), end: IPoint(hx, hy - r), center: IPoint(hx - r, hy - r), arcAngleStart: orient + .zero),
            Edge(start: IPoint(hx - r, hy), end: IPoint(-hx + r, hy), center: IPoint(-hx + r, hy - r), arcAngleStart: orient - .a90),
        ]
        var arcLastCenter = IPoint.zero
        let arcLastAngle = outline[3].arcAngleStart - .a90
        for i in outline.indices {
            outline[i].start = KiMath.rotate(outline[i].start, orient) + rectCenter
            outline[i].end = KiMath.rotate(outline[i].end, orient) + rectCenter
            outline[i].center = KiMath.rotate(outline[i].center, orient) + rectCenter
            arcLastCenter = outline[i].center
        }
        let lastPt = IPoint(arcLastCenter.x + KiMath.round(Double(r) * arcLastAngle.cos),
                            arcLastCenter.y - KiMath.round(Double(r) * arcLastAngle.sin))
        write("G36*")
        write("G01*")
        moveTo(lastPt)
        for e in outline {
            if r != 0 {
                plotArc(center: e.center, start: .zero - e.arcAngleStart, end: .zero - e.arcAngleStart + .a90, radius: Double(r), inRegion: true)
            } else {
                lineTo(e.end)
            }
        }
        write("G37*")
    }

    public override func flashPadCustom(_ pos: IPoint, size: IPoint, orient: EDAAngle, polygons: PolySet, _ data: PlotMetadata?) {
        let meta = data ?? PlotMetadata()
        for poly in polygons.polygons {
            guard let outline = poly.first else { continue }
            var corners = outline.points
            corners.append(corners[0])
            if disableApertureMacros || corners.count > 4990 {
                plotGerberRegion(corners, meta)
            } else {
                corners = corners.map { KiMath.rotate($0 - pos, .zero - orient) }
                let dev = userToDevice(pos)
                selectAperture(corners: corners, rotation: orient, kind: .freePolygon, attribute: meta.apertureAttribute.rawValue,
                               custom: meta.customAttribute)
                formatNetAttribute(meta)
                emitDcode(dev, 3)
            }
        }
    }

    /// FlashPadChamferRoundRect: a rectangle with corners cut, and others rounded
    public func flashPadChamferRoundRect(_ shapePos: IPoint, size: IPoint, cornerRadius: Int, chamferRatio: Double,
                                         chamferPositions: Int, orient: EDAAngle, _ data: PlotMetadata?) {
        let meta = data ?? PlotMetadata()
        let dev = userToDevice(shapePos)
        let hasRoundedCorner = cornerRadius != 0 && chamferPositions != 15
        if hasRoundedCorner || disableApertureMacros {
            let outline = PadPolygon.roundChamferedRect(position: shapePos, size: size, rotation: orient, cornerRadius: cornerRadius,
                                                        chamferRatio: chamferRatio, chamferCorners: chamferPositions, inflate: 0,
                                                        maxError: arcHighDef, errorLocation: .inside)
            var corners = outline.points
            corners.append(corners[0])
            if disableApertureMacros {
                plotGerberRegion(corners, meta)
            } else {
                corners = corners.map { KiMath.rotate($0 - shapePos, .zero - orient) }
                selectAperture(corners: corners, rotation: orient, kind: .freePolygon, attribute: meta.apertureAttribute.rawValue,
                               custom: meta.customAttribute)
                formatNetAttribute(meta)
                emitDcode(dev, 3)
            }
            return
        }
        let outline = PadPolygon.roundChamferedRect(position: .zero, size: size, rotation: .zero, cornerRadius: 0,
                                                    chamferRatio: chamferRatio, chamferCorners: chamferPositions, inflate: 0,
                                                    maxError: arcHighDef, errorLocation: .inside)
        let corners = outline.points
        switch corners.count {
        case 4:
            hasApertureOutline4P = true
            selectAperture(corners: corners, rotation: orient, kind: .outline4P, attribute: meta.apertureAttribute.rawValue, custom: meta.customAttribute)
        case 5, 6, 7, 8:
            hasApertureChamferedRect = true
            let kind: Aperture.Kind = corners.count == 5 ? .outline5P : corners.count == 6 ? .outline6P : corners.count == 7 ? .outline7P : .outline8P
            selectAperture(corners: corners, rotation: orient, kind: kind, attribute: meta.apertureAttribute.rawValue, custom: meta.customAttribute)
        default:
            break
        }
        formatNetAttribute(meta)
        emitDcode(dev, 3)
    }

    public override func flashPadTrapez(_ pos: IPoint, corners aCorners: [IPoint], orient: EDAAngle, _ data: PlotMetadata?) {
        if !disableApertureMacros {
            hasApertureOutline4P = true
            let dev = userToDevice(pos)
            selectAperture(corners: aCorners, rotation: orient, kind: .outline4P, attribute: data?.apertureAttribute.rawValue ?? 0,
                           custom: data?.customAttribute ?? "")
            formatNetAttribute(data)
            emitDcode(dev, 3)
            return
        }
        var corners = aCorners.map { KiMath.rotate($0, orient) + pos }
        corners.append(corners[0])
        plotGerberRegion(corners, data ?? PlotMetadata())
    }

    public override func flashRegularPolygon(_ pos: IPoint, diameter: Int, cornerCount: Int, orient: EDAAngle, _ data: PlotMetadata?) {
        guard let kind = Aperture.Kind(rawValue: Aperture.Kind.regularPoly3.rawValue + cornerCount - 3) else { return }
        selectApertureWithAttributes(pos, data, size: .zero, radius: diameter / 2, angle: orient, kind: kind)
    }

    override func plotText(_ pos: IPoint, _ text: [Unicode.Scalar], _ attributes: StrokeFont.Attributes, _ data: PlotMetadata?,
                           color: PlotColor? = nil) {
        formatNetAttribute(data)
        super.plotText(pos, text, attributes, data, color: color)
    }

    public override func setLayerPolarity(_ positive: Bool) { write(positive ? "%LPD*%" : "%LPC*%") }

    // MARK: - Attributes' texts (gbr_metadata.cpp)

    /// GBR_APERTURE_METADATA::FormatAttribute
    static func formatApertureAttribute(_ attribute: GerberApertureAttribute, useX1StructuredComment: Bool, custom: String) -> String {
        var text = ""
        var comment = ""
        switch attribute {
        case .end, .none: break
        case .etchedComponent: text = "TA.AperFunction,EtchedComponent"
        case .conductor: text = "TA.AperFunction,Conductor"
        case .edgeCut: text = "TA.AperFunction,Profile"
        case .viaPad: text = "TA.AperFunction,ViaPad"
        case .nonConductor: text = "TA.AperFunction,NonConductor"
        case .componentPad: text = "TA.AperFunction,ComponentPad"
        case .smdPadSMDef: text = "TA.AperFunction,SMDPad,SMDef"
        case .smdPadCuDef: text = "TA.AperFunction,SMDPad,CuDef"
        case .bgaPadSMDef: text = "TA.AperFunction,BGAPad,SMDef"
        case .bgaPadCuDef: text = "TA.AperFunction,BGAPad,CuDef"
        case .connectorPad: text = "TA.AperFunction,ConnectorPad"
        case .washerPad: text = "TA.AperFunction,WasherPad"
        case .heatsinkPad: text = "TA.AperFunction,HeatsinkPad"
        case .testPoint: text = "TA.AperFunction,TestPad"
        case .fiducialGlobal: text = "TA.AperFunction,FiducialPad,Global"
        case .fiducialLocal: text = "TA.AperFunction,FiducialPad,Local"
        case .castellatedPad: text = "TA.AperFunction,CastellatedPad"
        case .castellatedDrill: text = "TA.AperFunction,CastellatedDrill"
        case .viaDrill: text = "TA.AperFunction,ViaDrill"
        case .backDrill: text = "TA.AperFunction,BackDrill"
        case .componentDrill: text = "TA.AperFunction,ComponentDrill"
        case .pressFitDrill: text = "TA.AperFunction,ComponentDrill,PressFit"
        case .componentOblongDrill:
            comment = "aperture for slot hole"
            text = "TA.AperFunction,ComponentDrill"
        case .componentPosition: text = "TA.AperFunction,ComponentMain"
        case .pad1Position, .padOtherPosition: text = "TA.AperFunction,ComponentPin"
        case .componentBody: text = "TA.AperFunction,ComponentOutline,Body"
        case .componentLead2Lead: text = "TA.AperFunction,ComponentOutline,Lead2Lead"
        case .componentFootprint: text = "TA.AperFunction,ComponentOutline,Footprint"
        case .componentCourtyard: text = "TA.AperFunction,ComponentOutline,Courtyard"
        case .other: text = "TA.AperFunction,Other," + custom
        }
        guard !text.isEmpty else { return "" }
        var full = ""
        if !comment.isEmpty { full = "G04 " + comment + "*\n" }
        if useX1StructuredComment {
            return full + "G04 #@! " + text + "*\n"
        }
        return full + "%" + text + "*%\n"
    }

    /// ConvertNotAllowedCharsInGerber: the separators of a Gerber file, and (unless UTF-8 is allowed) what is not
    /// ASCII, written \uXXXX
    static func convertNotAllowedChars(_ s: String, allowUTF8: Bool, quote: Bool) -> String {
        var out = quote ? "\"" : ""
        for u in s.unicodeScalars {
            var convert = u == "\\" || u == "%" || u == "*" || u == "," || (u == "\"" && quote)
            if !allowUTF8 && u.value > 0x7F { convert = true }
            if convert {
                out += String(format: "\\u%04X", u.value & 0xFFFF)
            } else {
                out.unicodeScalars.append(u)
            }
        }
        if quote { out += "\"" }
        return out
    }

    /// FormatStringToGerber
    static func formatString(_ s: String) -> String {
        if !s.isEmpty && !(s.hasPrefix("\"") && s.hasSuffix("\"")) { return convertNotAllowedChars(s, allowUTF8: false, quote: false) }
        return s
    }

    /// FormatNetAttribute: the object attributes to write for `data` after `last`, and whether those before are to
    /// be cleared first; nil where there is nothing to do
    static func formatNetAttribute(_ last: inout String, _ data: PlotMetadata, useX1StructuredComment: Bool) -> (String, Bool)? {
        let prepend = useX1StructuredComment ? "G04 #@! " : "%"
        let eol = useX1StructuredComment ? "*\n" : "*%\n"
        if data.netAttributeType == 0 { return nil }
        var pad = "", net = "", cmp = ""
        if data.netAttributeType & PlotMetadata.netInfoPad != 0 {
            pad = prepend + "TO.P," + formatString(data.componentReference) + ","
            if !data.padName.isEmpty {
                pad += convertNotAllowedChars(data.padName, allowUTF8: false, quote: false)
                if !data.padPinFunction.isEmpty {
                    pad += "," + convertNotAllowedChars(data.padPinFunction, allowUTF8: false, quote: false)
                }
            }
            pad += eol
        }
        if data.netAttributeType & PlotMetadata.netInfoNet != 0 {
            net = prepend + "TO.N,"
            if data.netName.isEmpty {
                if !data.notInNet { net += "N/C" }
            } else {
                net += formatString(data.netName)
            }
            net += eol
        }
        if data.netAttributeType & PlotMetadata.netInfoComponent != 0 && data.netAttributeType & PlotMetadata.netInfoPad == 0 {
            cmp = prepend + "TO.C," + formatString(data.componentReference) + eol
        }
        let full = pad + net + cmp
        var short = ""
        var printed = ""
        var clearDict = false
        if last != full {
            func one(_ key: String, _ attribute: String, keepExtra: Bool = true) {
                if last.contains(key + ",") {
                    if attribute.isEmpty {
                        if data.tryKeepPreviousAttributes {
                            if keepExtra { short = prepend + key + eol + short }
                        } else {
                            clearDict = true
                        }
                    } else if !last.contains(attribute) {
                        short += attribute
                    }
                } else {
                    short += attribute
                }
            }
            one("TO.P", pad)
            one("TO.N", net)
            one("TO.C", cmp, keepExtra: pad.isEmpty)
            last = full
            printed = clearDict ? full : short
        }
        return (printed, clearDict)
    }

    // MARK: - Dates and ids

    /// wxDateTime::FormatISOCombined: 2026-11-29T14:12:56, in the time zone
    static func isoCombined(_ date: Date, _ zone: TimeZone, separator: String = "T") -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02d%@%02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, separator, c.hour ?? 0,
                      c.minute ?? 0, c.second ?? 0)
    }

    /// The date with its offset from UTC, as GbrMakeCreationDateAttributeString writes it: 2026-11-29T14:12:56+00:00
    static func creationDate(_ date: Date, _ zone: TimeZone) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let a = abs(seconds)
        return isoCombined(date, zone) + String(format: "%@%02d:%02d", sign, a / 3600, (a % 3600) / 60)
    }

    /// GbrMakeProjectGUIDfromString: a GUID made of a board file's name
    static func projectGUID(_ text: String) -> String {
        var name = Array(text.unicodeScalars).map { Int($0.value) }
        while name.count < 16 { name.append(Int(("X" as Unicode.Scalar).value)) }
        var guid = ""
        var i = 0
        for _ in 0..<4 { guid += String(format: "%02x", name[i] & 0xFF); i += 1 }
        guid += "-"
        for _ in 0..<2 { guid += String(format: "%02x", name[i] & 0xFF); i += 1 }
        guid += "-4"
        var cc = (name[i] << 4) & 0xFF0
        i += 1
        cc += (name[i] >> 4) & 0x0F
        guid += String(format: "%03x", cc)
        guid += "-9"
        cc = (name[i] & 0x0F) << 8
        i += 1
        cc += name[i] & 0xFF
        i += 1
        guid += String(format: "%03x", cc)
        guid += "-"
        for _ in 0..<6 { guid += String(format: "%02x", name[i] & 0xFF); i += 1 }
        return guid
    }

    // MARK: - Aperture macros

    static let macroRoundRect = """
    %AMRoundRect*
    0 Rectangle with rounded corners*
    0 $1 Rounding radius*
    0 $2 $3 $4 $5 $6 $7 $8 $9 X,Y pos of 4 corners*
    0 Add a 4 corners polygon primitive as box body*
    4,1,4,$2,$3,$4,$5,$6,$7,$8,$9,$2,$3,0*
    0 Add four circle primitives for the rounded corners*
    1,1,$1+$1,$2,$3*
    1,1,$1+$1,$4,$5*
    1,1,$1+$1,$6,$7*
    1,1,$1+$1,$8,$9*
    0 Add four rect primitives between the rounded corners*
    20,1,$1+$1,$2,$3,$4,$5,0*
    20,1,$1+$1,$4,$5,$6,$7,0*
    20,1,$1+$1,$6,$7,$8,$9,0*
    20,1,$1+$1,$8,$9,$2,$3,0*%

    """

    static let macroRotRect = """
    %AMRotRect*
    0 Rectangle, with rotation*
    0 The origin of the aperture is its center*
    0 $1 length*
    0 $2 width*
    0 $3 Rotation angle, in degrees counterclockwise*
    0 Add horizontal line*
    21,1,$1,$2,0,0,$3*%

    """

    static let macroOval = """
    %AMHorizOval*
    0 Thick line with rounded ends*
    0 $1 width*
    0 $2 $3 position (X,Y) of the first rounded end (center of the circle)*
    0 $4 $5 position (X,Y) of the second rounded end (center of the circle)*
    0 Add line between two ends*
    20,1,$1,$2,$3,$4,$5,0*
    0 Add two circle primitives to create the rounded ends*
    1,1,$1,$2,$3*
    1,1,$1,$4,$5*%

    """

    /// APER_MACRO_OUTLINE4P_HEADER to APER_MACRO_OUTLINE8P_HEADER
    static func macroOutline(_ n: Int) -> String {
        let corners = (1...(2 * n)).map { "$\($0)" }.joined(separator: ",")
        return """
        %AMOutline\(n)P*
        0 Free polygon, \(n) corners , with rotation*
        0 The origin of the aperture is its center*
        0 number of corners: always \(n)*
        0 $1 to $\(2 * n) corner X, Y*
        0 $\(2 * n + 1) Rotation angle, in degrees counterclockwise*
        0 create outline with \(n) corners*
        4,1,\(n),\(corners),$1,$2,$\(2 * n + 1)*%

        """
    }
}
