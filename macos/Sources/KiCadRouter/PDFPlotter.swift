// Ported from KiCad 10.0.8: common/plotters/PDF_plotter.cpp with include/plotters/plotters_pslike.h (PDF_PLOTTER: a
// PDF file's objects, pages and cross-reference table, its streams, lines, rectangles, circles, arcs and polygons,
// texts set in Type 3 fonts made of the stroke font's glyphs with their markup and overbars, the outline of its pages
// and the script its links would use), common/plotters/pdf_stroke_font.cpp with include/plotters/pdf_stroke_font.h
// (PDF_STROKE_FONT_SUBSET and PDF_STROKE_FONT_MANAGER: the stroke font's glyphs as a Type 3 font's, 255 to a subset,
// a subset to each style) and common/plotters/PS_plotter.cpp (PSLIKE_PLOTTER::computeTextParameters).
// Copyright (C) 1992-2012 Lorenzo Marcantonio; Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import Foundation

/// KiCad's PDF_PLOTTER: a PDF file as `kicad-cli pcb export pdf` writes one. Its streams are compressed (zlib, which
/// KiCad's own writer does at its best compression: the port's deflate is not KiCad's zlib, so a compressed stream's
/// bytes differ from KiCad's though they inflate to the same), or left as they are where `compressed` is false, as
/// KiCad writes them with DebugPDFWriter set in its kicad_advanced file. Footprints' property popups and bookmarks
/// (PlotInteractiveLayer), images, hyperlinks, outline fonts and 3D models are not ported.
public final class PDFPlotter: PSLikePlotter {
    /// Whether the streams are compressed (KiCad's default) or written as they are (DebugPDFWriter)
    public var compressed = true
    /// When the file is said to be made (its information's /CreationDate)
    public var date = Date()
    public var timeZone = TimeZone.current
    public var author = ""
    public var subject = ""
    /// The file, once ended (EndPlot)
    public private(set) var file: [UInt8] = []

    private var xrefTable: [Int] = []
    private var pageTreeHandle = 0, fontResDictHandle = 0, imgResDictHandle = 0, jsNamesHandle = 0
    private var pageHandles: [Int] = []
    private var pageStreamHandle = -1
    private var streamLengthHandle = 0
    private var pageNumbers: [String] = []
    private var pageName = ""
    private var parentPageName = ""
    private var streamOpen = false
    private var strokeFonts = PDFStrokeFontManager()

    final class OutlineNode {
        var actionHandle: Int
        var title: String
        var entryHandle: Int
        var children: [OutlineNode] = []
        init(actionHandle: Int, title: String, entryHandle: Int) {
            (self.actionHandle, self.title, self.entryHandle) = (actionHandle, title, entryHandle)
        }
    }
    private var outlineRoot = OutlineNode(actionHandle: -1, title: "", entryHandle: -1)
    private var totalOutlineNodes = 0

    public override init() { super.init() }

    // MARK: - Numbers and strings

    /// encodeDoubleForPlotter: fmt's {:g}, in fixed notation where that would have an exponent, its trailing zeros cut
    static func num(_ value: Double) -> String {
        var buf = String(format: "%g", value)
        if buf.contains("e") || buf.contains("E") { buf = String(format: "%.10f", value) }
        if buf.contains(".") {
            while buf.count > 1 && buf.hasSuffix("0") { buf.removeLast() }
            if buf.hasSuffix(".") { buf.removeLast() }
        }
        if buf == "-0" { buf = "0" }
        return buf
    }

    @inline(__always) static func f(_ v: Double) -> String { String(format: "%f", v) }

    /// encodeStringForPlotter: ASCII between parentheses, ( ) and \ escaped; anything else as UTF-16 in hex
    static func pdfString(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        if scalars.allSatisfy({ $0.value < 0x7F }) {
            var out = "("
            for c in scalars {
                if c == "(" || c == ")" || c == "\\" { out += "\\" }
                out.unicodeScalars.append(c)
            }
            return out + ")"
        }
        // (wxString's characters: UTF-32 where wchar_t is, as on Linux and macOS)
        var out = "<FEFF"
        for c in scalars { out += String(format: "%04X", c.value) }
        return out + ">"
    }

    /// encodeByteString: bytes between parentheses, ( ) and \ escaped, the unprintable in octal
    static func byteString(_ bytes: [UInt8]) -> String {
        var out = "("
        for b in bytes {
            if b == 0x28 || b == 0x29 || b == 0x5C {
                out += "\\" + String(UnicodeScalar(b))
            } else if b < 32 || b > 126 {
                out += String(format: "\\%03o", b)
            } else {
                out += String(UnicodeScalar(b))
            }
        }
        return out + ")"
    }

    // MARK: - Objects and streams

    private func emit(_ s: String) { file.append(contentsOf: Array(s.utf8)) }
    /// What is written to the page's or another stream's content (m_workFile)
    private func work(_ s: String) { output += s }

    private func allocPdfObject() -> Int {
        xrefTable.append(0)
        return xrefTable.count - 1
    }

    @discardableResult private func startPdfObject(_ aHandle: Int = -1) -> Int {
        let handle = aHandle < 0 ? allocPdfObject() : aHandle
        xrefTable[handle] = file.count
        emit("\(handle) 0 obj\n")
        return handle
    }

    private func closePdfObject() { emit("endobj\n") }

    @discardableResult private func startPdfStream(_ aHandle: Int = -1) -> Int {
        let handle = startPdfObject(aHandle)
        streamLengthHandle = allocPdfObject()
        if compressed {
            emit("<< /Length \(streamLengthHandle) 0 R /Filter /FlateDecode >>\nstream\n")
        } else {
            emit("<< /Length \(streamLengthHandle) 0 R >>\nstream\n")
        }
        output = ""
        streamOpen = true
        return handle
    }

    private func closePdfStream() {
        let raw = Array(output.utf8)
        output = ""
        streamOpen = false
        let bytes = compressed ? Deflate.zlib(raw) : raw
        file.append(contentsOf: bytes)
        emit("\nendstream\n")
        closePdfObject()
        startPdfObject(streamLengthHandle)
        emit("\(bytes.count)\n")
        closePdfObject()
    }

    // MARK: - The viewport and the pen

    public override func setViewport(offset: IPoint, iusPerDecimil: Double, scale: Double, mirror: Bool) {
        plotMirror = mirror
        plotOffset = offset
        plotScale = scale
        self.iusPerDecimil = iusPerDecimil
        // (the CTM is set to one user unit a decimil; the page's size is set page by page, in startPage)
        iuPerDeviceUnit = 1.0 / iusPerDecimil
    }

    public override func setCurrentLineWidth(_ aWidth: Int, _ data: PlotMetadata? = nil) {
        var width = aWidth
        if width == Self.doNotSetLineWidth { return }
        if width == Self.useDefaultLineWidth { width = defaultPenWidth }
        if width == 0 { width = 1 }
        if width != currentPenWidth { work(Self.num(userToDeviceSize(Double(width))) + " w\n") }
        currentPenWidth = width
    }

    public override func emitSetRGBColor(_ aR: Double, _ aG: Double, _ aB: Double, _ a: Double) {
        // (PDF's colours are opaque: one with alpha as it would look on white paper)
        var (r, g, b) = (aR, aG, aB)
        if a < 1.0 {
            r = (r * a) + (1 - a)
            g = (g * a) + (1 - a)
            b = (b * a) + (1 - a)
        }
        let rgb = "\(Self.num(r)) \(Self.num(g)) \(Self.num(b))"
        work("\(rgb) rg \(rgb) RG\n")
    }

    public override func rect(_ p1: IPoint, _ p2: IPoint, fill: PlotFill, width: Int, cornerRadius: Int = 0) {
        if fill == .noFill && width == 0 { return }
        setCurrentLineWidth(width)
        if cornerRadius > 0 {
            // (SHAPE_RECT's outline with round corners, which nothing the port plots asks for)
            let outline = BoardWorld.roundRect(start: IPoint(min(p1.x, p2.x), min(p1.y, p2.y)), width: abs(p2.x - p1.x),
                                               height: abs(p2.y - p1.y), radius: cornerRadius, maxError: 1000)
            plotPoly(chain: LineChain(GerberPlotter.Chain(outline).points, closed: true), fill: fill, width: width, nil)
            return
        }
        let size = p2 - p1
        if size.x == 0 && size.y == 0 {
            moveTo(p1)
            finishTo(p1)
            return
        }
        if min(abs(size.x), abs(size.y)) < width {
            // (a rectangle thicker than it is wide drawn as a polygon)
            plotPoly([p1, IPoint(p2.x, p1.y), p2, IPoint(p1.x, p2.y), p1], fill: fill, width: width, nil)
            return
        }
        let a = userToDevice(p1), b = userToDevice(p2)
        let op = fill == .noFill ? "S" : width > 0 ? "B" : "f"
        work("\(Self.num(a.x)) \(Self.num(a.y)) \(Self.num(b.x - a.x)) \(Self.num(b.y - a.y)) re \(op)\n")
    }

    public override func circle(_ pos: IPoint, diameter: Int, fill: PlotFill, width: Int) {
        if fill == .noFill && width == 0 { return }
        setCurrentLineWidth(width)
        let p = userToDevice(pos)
        let effectiveWidth = currentPenWidth
        var radius = userToDeviceSize(Double(diameter) / 2.0)
        var op = fill == .noFill ? "s" : (width == 0 ? "f" : "b")
        if fill == .noFill && diameter < effectiveWidth {
            radius = userToDeviceSize((Double(diameter) / 2.0) + (Double(effectiveWidth) / 2.0))
            op = "f"
        }
        // (four Bézier curves round the circle)
        let magic = radius * 0.551784
        let n = Self.num
        work("\(n(p.x - radius)) \(n(p.y)) m "
             + "\(n(p.x - radius)) \(n(p.y + magic)) \(n(p.x - magic)) \(n(p.y + radius)) \(n(p.x)) \(n(p.y + radius)) c "
             + "\(n(p.x + magic)) \(n(p.y + radius)) \(n(p.x + radius)) \(n(p.y + magic)) \(n(p.x + radius)) \(n(p.y)) c "
             + "\(n(p.x + radius)) \(n(p.y - magic)) \(n(p.x + magic)) \(n(p.y - radius)) \(n(p.x)) \(n(p.y - radius)) c "
             + "\(n(p.x - magic)) \(n(p.y - radius)) \(n(p.x - radius)) \(n(p.y - magic)) \(n(p.x - radius)) \(n(p.y)) c \(op)\n")
    }

    /// arcPath: an arc's points 5 degrees apart, in the device's coordinates
    private func arcPath(center: DPoint, start aStart: EDAAngle, angle: EDAAngle, radius: Double) -> [DPoint] {
        var startAngle = EDAAngle.zero - aStart
        var endAngle = startAngle - angle
        let delta = EDAAngle(degrees: 5)
        if startAngle > endAngle { swap(&startAngle, &endAngle) }
        func at(_ a: EDAAngle) -> DPoint {
            let minus = EDAAngle.zero - a
            return userToDevice(IPoint(KiMath.round(center.x + radius * minus.cos), KiMath.round(center.y + radius * minus.sin)))
        }
        var path = [at(startAngle)]
        var ii = startAngle + delta
        while ii < endAngle {
            path.append(at(ii))
            ii += delta
        }
        path.append(at(endAngle))
        return path
    }

    public override func arc(center: DPoint, start: EDAAngle, angle: EDAAngle, radius: Double, fill: PlotFill, width: Int) {
        setCurrentLineWidth(width)
        if radius <= 0 {
            circle(center.truncated, diameter: currentPenWidth, fill: .filled, width: 0)
            return
        }
        let path = arcPath(center: center, start: start, angle: angle, radius: radius)
        var s = ""
        if path.count >= 2 {
            s += "\(Self.num(path[0].x)) \(Self.num(path[0].y)) m "
            for p in path.dropFirst() { s += "\(Self.num(p.x)) \(Self.num(p.y)) l " }
        }
        if fill == .noFill {
            s += "S\n"
        } else {
            let c = userToDevice(center.truncated)
            s += "\(Self.num(c.x)) \(Self.num(c.y)) l b\n"
        }
        work(s)
    }

    public override func plotPoly(_ corners: [IPoint], fill: PlotFill, width: Int, _ data: PlotMetadata? = nil) {
        if corners.count <= 1 { return }
        if fill == .noFill && width == 0 { return }
        setCurrentLineWidth(width)
        var s = ""
        var p = userToDevice(corners[0])
        s += "\(Self.f(p.x)) \(Self.f(p.y)) m "
        for c in corners.dropFirst() {
            p = userToDevice(c)
            s += "\(Self.f(p.x)) \(Self.f(p.y)) l "
        }
        s += fill == .noFill ? "S\n" : width == 0 ? "h f\n" : "b\n"
        work(s)
    }

    /// PlotPoly of a SHAPE_LINE_CHAIN: each segment's ends (so each corner twice), an arc's points backwards
    public override func plotPoly(chain: LineChain, fill: PlotFill, width: Int, _ data: PlotMetadata? = nil) {
        setCurrentLineWidth(width)
        var handled = Set<Int>()
        var path: [DPoint] = []
        for i in 0..<chain.segmentCount {
            if chain.isArcSegment(i) {
                let index = chain.arcIndex(i)
                if !handled.contains(index) {
                    handled.insert(index)
                    let a = chain.arcs[index]
                    path.append(contentsOf: arcPath(center: DPoint(a.center), start: a.startAngle, angle: a.centralAngle,
                                                    radius: a.radius).reversed())
                }
            } else {
                let s = chain.segment(i)
                path.append(userToDevice(s.a))
                path.append(userToDevice(s.b))
            }
        }
        if path.count <= 1 { return }
        var s = "\(Self.num(path[0].x)) \(Self.num(path[0].y)) m "
        for p in path.dropFirst() { s += "\(Self.num(p.x)) \(Self.num(p.y)) l " }
        s += fill == .noFill ? "S\n" : width == 0 ? "h f\n" : "b\n"
        work(s)
    }

    public override func penTo(_ pos: IPoint, _ plume: Character) {
        if plume == "Z" {
            if penState != "Z" {
                work("S\n")
                penState = "Z"
                penLastPosition = IPoint(-1, -1)
            }
            return
        }
        if penState != plume || pos != penLastPosition {
            let p = userToDevice(pos)
            work("\(Self.f(p.x)) \(Self.f(p.y)) \(plume == "D" ? "l" : "m")\n")
        }
        penState = plume
        penLastPosition = pos
    }

    // MARK: - Pages

    /// StartPlot: the header, the handles every page refers to, and the first page
    @discardableResult public override func startPlot(pageNumber: String = "") -> Bool {
        startPlot(pageNumber: pageNumber, pageName: "")
    }

    @discardableResult public func startPlot(pageNumber: String, pageName: String) -> Bool {
        xrefTable = [0]
        totalOutlineNodes = 0
        outlineRoot = OutlineNode(actionHandle: -1, title: "", entryHandle: -1)
        strokeFonts = PDFStrokeFontManager()
        file = Array("%PDF-1.5\n%".utf8) + [0o200, 0o201, 0o202, 0o203, 0x0A]
        pageTreeHandle = allocPdfObject()
        fontResDictHandle = allocPdfObject()
        imgResDictHandle = allocPdfObject()
        jsNamesHandle = allocPdfObject()
        startPage(pageNumber: pageNumber, pageName: pageName)
        return true
    }

    /// StartPage: a page's content stream opened, its coordinates, colours and pen set
    public func startPage(pageNumber: String, pageName aPageName: String, parentPageNumber: String = "", parentPageName: String = "") {
        pageNumbers.append(pageNumber)
        pageName = aPageName.isEmpty ? "Page \(pageNumber)" : "\(aPageName) (Page \(pageNumber))"
        self.parentPageName = parentPageName.isEmpty ? "Page \(parentPageNumber)" : "\(parentPageName) (Page \(parentPageNumber))"
        // (the page's size in mils, made whole, then in the decimils of the device)
        let mils = pageSizeMils.truncated
        paperSize = IPoint(Int(Double(mils.x) * (10.0 / iuPerDeviceUnit)), Int(Double(mils.y) * (10.0 / iuPerDeviceUnit)))
        currentPenWidth = 0
        pageStreamHandle = startPdfStream()
        work("\(Self.num(0.0072 * 1)) 0 0 \(Self.num(0.0072 * 1)) 0 0 cm 1 J 1 j 0 0 0 rg 0 0 0 RG "
             + "\(Self.num(userToDeviceSize(Double(defaultPenWidth)))) w\n")
    }

    /// ClosePage: the page's stream closed, the page's object and its place in the outline
    public func closePage() {
        if pageStreamHandle != -1 { closePdfStream() }
        let ptsPerMil = 0.072
        let paper = DPoint(pageSizeMils.x * ptsPerMil, pageSizeMils.y * ptsPerMil)
        let pageHandle = startPdfObject()
        pageHandles.append(pageHandle)
        emit("<<\n/Type /Page\n/Parent \(pageTreeHandle) 0 R\n/Resources <<\n    /ProcSet [/PDF /Text /ImageC /ImageB]\n"
             + "    /Font \(fontResDictHandle) 0 R\n    /XObject \(imgResDictHandle) 0 R >>\n"
             + "/MediaBox [0 0 \(Self.num(paper.x)) \(Self.num(paper.y))]\n")
        if pageStreamHandle != -1 { emit("/Contents \(pageStreamHandle) 0 R\n") }
        emit(">>\n")
        closePdfObject()
        pageStreamHandle = -1
        let actionHandle = emitGoToAction(pageHandle)
        var parent = outlineRoot
        if !parentPageName.isEmpty {
            var nodes = [outlineRoot]
            while let node = nodes.popLast() {
                if node.title == parentPageName {
                    parent = node
                    break
                }
                nodes.append(contentsOf: node.children)
            }
        }
        addOutlineNode(parent, actionHandle, pageName)
    }

    private func emitGoToAction(_ pageHandle: Int) -> Int {
        let handle = allocPdfObject()
        startPdfObject(handle)
        emit("<</S /GoTo /D [\(pageHandle) 0 R /Fit]\n>>\n")
        closePdfObject()
        return handle
    }

    @discardableResult private func addOutlineNode(_ parent: OutlineNode, _ actionHandle: Int, _ title: String) -> OutlineNode {
        let node = OutlineNode(actionHandle: actionHandle, title: title, entryHandle: allocPdfObject())
        parent.children.append(node)
        totalOutlineNodes += 1
        return node
    }

    private func emitOutlineNode(_ node: OutlineNode, parentHandle: Int, nextNode: Int, prevNode: Int) {
        var prevHandle = -1
        for (i, child) in node.children.enumerated() {
            let nextHandle = i >= node.children.count - 1 ? -1 : node.children[i + 1].entryHandle
            emitOutlineNode(child, parentHandle: node.entryHandle, nextNode: nextHandle, prevNode: prevHandle)
            prevHandle = child.entryHandle
        }
        guard parentHandle != -1 else { return }
        startPdfObject(node.entryHandle)
        emit("<<\n/Title \(Self.pdfString(node.title))\n/Parent \(parentHandle) 0 R\n")
        if nextNode > 0 { emit("/Next \(nextNode) 0 R\n") }
        if prevNode > 0 { emit("/Prev \(prevNode) 0 R\n") }
        if !node.children.isEmpty {
            emit("/Count \(-node.children.count)\n")
            emit("/First \(node.children.first!.entryHandle) 0 R\n")
            emit("/Last \(node.children.last!.entryHandle) 0 R\n")
        }
        if node.actionHandle != -1 { emit("/A \(node.actionHandle) 0 R\n") }
        emit(">>\n")
        closePdfObject()
    }

    private func emitOutline() -> Int {
        guard !outlineRoot.children.isEmpty else { return -1 }
        outlineRoot.entryHandle = allocPdfObject()
        emitOutlineNode(outlineRoot, parentHandle: -1, nextNode: -1, prevNode: -1)
        startPdfObject(outlineRoot.entryHandle)
        emit("<< /Type /Outlines\n   /Count \(totalOutlineNodes)\n   /First \(outlineRoot.children.first!.entryHandle) 0 R\n"
             + "   /Last \(outlineRoot.children.last!.entryHandle) 0 R\n>>\n")
        closePdfObject()
        return outlineRoot.entryHandle
    }

    /// emitStrokeFonts: each subset of the stroke font that has glyphs, as a Type 3 font
    private func emitStrokeFonts() {
        for subset in strokeFonts.allSubsets {
            if subset.glyphs.count <= 1 {
                subset.fontHandle = -1
                continue
            }
            for i in subset.glyphs.indices {
                let handle = startPdfStream()
                if !subset.glyphs[i].stream.isEmpty { work(subset.glyphs[i].stream + "\n") }
                closePdfStream()
                subset.glyphs[i].charProcHandle = handle
            }
            let charProcs = startPdfObject()
            emit("<<\n")
            for g in subset.glyphs { emit("    /\(g.name) \(g.charProcHandle) 0 R\n") }
            emit(">>\n")
            closePdfObject()
            let toUnicode = startPdfStream()
            work(subset.toUnicodeCMap())
            closePdfStream()
            let scale = 1.0 / subset.unitsPerEm
            let handle = startPdfObject()
            emit("<<\n/Type /Font\n/Subtype /Type3\n/Name \(subset.resourceName)\n/FontBBox [ \(Self.num(subset.bboxMinX)) "
                 + "\(Self.num(subset.bboxMinY)) \(Self.num(subset.bboxMaxX)) \(Self.num(subset.bboxMaxY)) ]\n")
            emit("/FontMatrix [ \(Self.num(scale)) 0 0 \(Self.num(scale)) 0 0 ]\n/CharProcs \(charProcs) 0 R\n")
            emit("/Encoding << /Type /Encoding /Differences \(subset.differencesArray()) >>\n")
            emit("/FirstChar 0\n/LastChar \(max(0, subset.lastCode))\n/Widths \(subset.widthsArray())\n")
            emit("/ToUnicode \(toUnicode) 0 R\n/Resources << /ProcSet [/PDF /Text] >>\n>>\n")
            closePdfObject()
            subset.fontHandle = handle
        }
    }

    /// The script the property popups of footprints would run (endPlotEmitResources' JSInit), which every file has
    static let javaScript = [
        "",
        "function ShM(aEntries) {",
        "    var aParams = [];",
        "    for (var i = 0; i < aEntries.length; ++i) {",
        "        aParams.push({",
        "            cName: aEntries[i][0],",
        "            cReturn: aEntries[i].length > 1 ? aEntries[i][1] : ''",
        "        })",
        "    }",
        "",
        "    var cChoice = app.popUpMenuEx.apply(app, aParams);",
        "    if (cChoice == null || cChoice == '') return;",
        "",
        "    if (cChoice.substring(0, 1) == '#') {",
        "        this.pageNum = parseInt(cChoice.slice(1));",
        "        return;",
        "    }",
        "",
        "    // Fallback: some viewers return cName instead of cReturn",
        "    var url = cChoice;",
        "    if (url.substring(0, 4) != 'http' && url.substring(0, 4) != 'file') {",
        "        var idx = url.indexOf('http');",
        "        if (idx < 0) idx = url.indexOf('file:');",
        "        if (idx >= 0) url = url.substring(idx);",
        "        else return;",
        "    }",
        "",
        "    if (url.substring(0, 8) == 'file:///') app.openDoc(url.substring(7));",
        "    else if (url.substring(0, 7) == 'file://') app.openDoc('//' + url.substring(7));",
        "    else app.launchURL(url);",
        "}",
        "",
    ].joined(separator: "\n")

    private func endPlotEmitResources() {
        emitStrokeFonts()
        startPdfObject(fontResDictHandle)
        emit("<<\n")
        for subset in strokeFonts.allSubsets where subset.fontHandle >= 0 {
            emit("    \(subset.resourceName) \(subset.fontHandle) 0 R\n")
        }
        emit(">>\n")
        closePdfObject()
        startPdfObject(imgResDictHandle)
        emit("<<\n\n>>\n")
        closePdfObject()
        startPdfObject(jsNamesHandle)
        emit("<< /JavaScript\n << /Names\n    [ (JSInit) << /Type /Action /S /JavaScript /JS \(Self.pdfString(Self.javaScript)) >> ]\n"
             + " >>\n>>\n")
        closePdfObject()
    }

    /// EndPlot: the last page closed, the fonts, the page tree, the file's information, outline and catalog, and the
    /// cross-reference table
    @discardableResult public override func endPlot() -> Bool {
        closePage()
        endPlotEmitResources()
        startPdfObject(pageTreeHandle)
        emit("<<\n/Type /Pages\n/Kids [\n")
        for h in pageHandles { emit("\(h) 0 R\n") }
        emit("]\n/Count \(pageHandles.count)\n>>\n")
        closePdfObject()
        let infoDictHandle = startPdfObject()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let dt = String(format: "D:%04d:%02d:%02d:%02d:%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0,
                        c.minute ?? 0, c.second ?? 0)
        if title.isEmpty {
            title = String(fileName.split(separator: "\\", omittingEmptySubsequences: false).last ?? "")
            title = String(title.split(separator: "/", omittingEmptySubsequences: false).last ?? "")
        }
        emit("<<\n/Producer (KiCad PDF)\n/CreationDate (\(dt))\n/Creator \(Self.pdfString(creator))\n/Title \(Self.pdfString(title))\n"
             + "/Author \(Self.pdfString(author))\n/Subject \(Self.pdfString(subject))\n")
        emit(">>\n")
        closePdfObject()
        let outlineHandle = emitOutline()
        let catalogHandle = startPdfObject()
        if outlineHandle > 0 {
            emit("<<\n/Type /Catalog\n/Pages \(pageTreeHandle) 0 R\n/Version /1.5\n/PageMode /UseOutlines\n/Outlines \(outlineHandle) 0 R\n"
                 + "/Names \(jsNamesHandle) 0 R\n/PageLayout /SinglePage\n>>\n")
        } else {
            emit("<<\n/Type /Catalog\n/Pages \(pageTreeHandle) 0 R\n/Version /1.5\n/PageMode /UseNone\n/PageLayout /SinglePage\n>>\n")
        }
        closePdfObject()
        let xrefStart = file.count
        emit("xref\n0 \(xrefTable.count)\n0000000000 65535 f \n")
        for offset in xrefTable.dropFirst() { emit(String(format: "%010d 00000 n \n", offset)) }
        emit("trailer\n<< /Size \(xrefTable.count) /Root \(catalogHandle) 0 R /Info \(infoDictHandle) 0 R >>\nstartxref\n\(xrefStart)\n%%EOF\n")
        return true
    }

    // MARK: - Texts

    /// PSLIKE_PLOTTER::computeTextParameters of a text drawn from its left and its baseline: the matrix that sets it
    private func textMatrix(_ pos: IPoint, angle: EDAAngle, size: IPoint, mirror: Bool)
        -> (widening: Double, a: Double, b: Double, c: Double, d: Double, e: Double, f: Double, height: Double) {
        let p = userToDevice(pos)
        let sz = userToDeviceSize(size)
        var widening = sz.x / sz.y
        if plotMirror != mirror { widening = -widening }
        // (EDA_ANGLE::Invert: the angle negated, a nothing below nothing as C's doubles have one)
        let alpha = plotMirror ? -angle.radians : angle.radians
        let s = sin(alpha), c = cos(alpha)
        // (postscriptTextAscent: the letters are less than a unit high)
        return (widening, c, s, -s, c, p.x, p.y, sz.y / 0.718)
    }

    /// The advance of a run of text in the stroke font (GetTextAsGlyphs, for its cursor)
    private func advance(_ text: [Unicode.Scalar], size: IPoint, bold: Bool, italic: Bool) -> Int {
        var box = StrokeFont.Box()
        var none: [[DPoint]]? = nil
        var style: StrokeFont.Style = []
        if bold { style.insert(.bold) }
        if italic { style.insert(.italic) }
        return StrokeFont.textAsGlyphs(&box, &none, text, size: size, position: .zero, angle: .zero, mirror: false,
                                       origin: .zero, style: style).x
    }

    /// wxStringTokenizer( text, " ", wxTOKEN_RET_DELIMS ): the words, each with the space after it
    static func words(_ text: [Unicode.Scalar]) -> [[Unicode.Scalar]] {
        var out: [[Unicode.Scalar]] = []
        var word: [Unicode.Scalar] = []
        for c in text {
            word.append(c)
            if c == " " {
                out.append(word)
                word = []
            }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    /// renderWord: a word set in the stroke font's Type 3 font; where the next starts
    private func renderWord(_ word: [Unicode.Scalar], _ position: IPoint, size: IPoint, angle: EDAAngle, mirrored: Bool,
                            width: Int, bold: Bool, italic: Bool, style: StrokeFont.Style) -> IPoint {
        if word.isEmpty { return position }
        if word == [" "] {
            var space = IPoint(advance([" "], size: size, bold: bold, italic: italic), 0)
            if mirrored { space.x = -space.x }
            return position + KiMath.rotate(space, angle)
        }
        if word.contains("\t") {
            func positioned(_ text: [Unicode.Scalar]) -> IPoint {
                var a = IPoint(advance(text, size: size, bold: bold, italic: italic), 0)
                if mirrored { a.x = -a.x }
                return KiMath.rotate(a, angle)
            }
            var prefix: [Unicode.Scalar] = [], segment: [Unicode.Scalar] = []
            func flush() {
                if !segment.isEmpty {
                    _ = renderWord(segment, position + positioned(prefix), size: size, angle: angle, mirrored: mirrored,
                                   width: width, bold: bold, italic: italic, style: style)
                    prefix += segment
                    segment = []
                }
            }
            for c in word {
                if c == "\t" {
                    flush()
                    prefix.append(c)
                } else {
                    segment.append(c)
                }
            }
            flush()
            return position + positioned(word)
        }
        var inkPos = position
        if style.contains(.lowered) || style.contains(.raised) {
            let offset = style.contains(.lowered) ? StrokeFont.subscriptBaselineOffset : StrokeFont.superscriptBaselineOffset
            inkPos = inkPos + KiMath.rotate(IPoint(0, KiMath.round(Double(size.y) * offset)), angle)
        }
        let m = textMatrix(inkPos, angle: angle, size: size, mirror: mirrored)
        var box = IPoint(advance(word, size: size, bold: bold, italic: italic), 0)
        if mirrored { box.x = -box.x }
        let nextPos = position + KiMath.rotate(box, angle)
        let runs = strokeFonts.encode(word, strokeWidth: width, fontWidth: size.x, fontHeight: size.y, bold: bold, italic: italic)
        if !runs.isEmpty {
            let dev = userToDeviceSize(size)
            let fontSize = dev.y
            var c = m.c, d = m.d
            if italic {
                var tilt = -StrokeFont.italicTilt
                if m.widening < 0 { tilt = -tilt }
                c -= m.a * tilt
                d -= m.b * tilt
            }
            // (the offsets of the glyphs' strokes in their Type 3 font taken back)
            let xCancel = PDFStrokeFontManager.xOffset * dev.x
            let yCancel = PDFStrokeFontManager.yOffset * dev.y
            let xSign = m.widening < 0 ? -1.0 : 1.0
            let e = m.e - yCancel * c - xSign * xCancel * m.a
            let f = m.f - yCancel * d - xSign * xCancel * m.b
            let tz = m.widening < 0 ? -100.0 : 100.0
            var s = "q \(Self.f(m.a)) \(Self.f(m.b)) \(Self.f(c)) \(Self.f(d)) \(Self.f(e)) \(Self.f(f)) cm BT 0 Tr \(Self.num(tz)) Tz "
            for run in runs { s += "\(run.subset.resourceName) \(Self.num(fontSize)) Tf \(Self.byteString(run.bytes)) Tj " }
            s += "ET\nQ\n"
            work(s)
        }
        return nextPos
    }

    struct Overbar {
        var start: IPoint, end: IPoint, size: IPoint
    }

    /// renderMarkupNode: a markup node's words, then its children's, overbars noted over those under one
    private func renderMarkupNode(_ node: StrokeFont.Node?, _ position: IPoint, size baseSize: IPoint, angle: EDAAngle,
                                  mirrored: Bool, width: Int, bold: Bool, italic: Bool, style: StrokeFont.Style,
                                  _ overbars: inout [Overbar]) -> IPoint {
        var next = position
        guard let node else { return next }
        var currentStyle = style
        var currentSize = baseSize
        var drawOverbar = false
        if node.kind != .root {
            if node.kind == .lowered || node.kind == .raised {
                currentStyle.insert(node.kind == .lowered ? .lowered : .raised)
                let scale = StrokeFont.superSubSize
                currentSize = IPoint(KiMath.round(Double(baseSize.x) * scale), KiMath.round(Double(baseSize.y) * scale))
            }
            if node.kind == .overbar { drawOverbar = true }
            if let content = node.content {
                for word in Self.words(content) {
                    next = renderWord(word, next, size: currentSize, angle: angle, mirrored: mirrored, width: width,
                                      bold: bold || currentStyle.contains(.bold), italic: italic || currentStyle.contains(.italic),
                                      style: currentStyle)
                }
            }
        }
        for child in node.children {
            let start = next
            next = renderMarkupNode(child, next, size: currentSize, angle: angle, mirrored: mirrored, width: width, bold: bold,
                                    italic: italic, style: currentStyle, &overbars)
            if drawOverbar { overbars.append(Overbar(start: start, end: next, size: currentSize)) }
        }
        return next
    }

    /// drawOverbars: each overbar a line above its words' baseline, a little shorter than they are
    private func drawOverbars(_ overbars: [Overbar], angle: EDAAngle) {
        for bar in overbars {
            var dir = DPoint(Double(bar.end.x - bar.start.x), Double(bar.end.y - bar.start.y))
            var len = (dir.x * dir.x + dir.y * dir.y).squareRoot()
            if len <= 1e-6 {
                let a = angle.radians
                dir = DPoint(cos(a), sin(a))
                len = 1.0
            }
            dir = DPoint(dir.x / len, dir.y / len)
            let nrm = DPoint(-dir.y, dir.x)
            var barOffset = Double(bar.size.y) * StrokeFont.overbarHeight
            barOffset += Double(bar.size.y) * 0.32
            let trim = Double(bar.size.x) * 0.1
            let off = DPoint(-barOffset * nrm.x, -barOffset * nrm.y)
            var start = DPoint(Double(bar.start.x), Double(bar.start.y))
            var end = DPoint(Double(bar.end.x), Double(bar.end.y))
            start.x += dir.x * trim + off.x
            start.y += dir.y * trim + off.y
            end.x -= dir.x * trim - off.x
            end.y -= dir.y * trim - off.y
            moveTo(IPoint(KiMath.round(start.x), KiMath.round(start.y)))
            lineTo(IPoint(KiMath.round(end.x), KiMath.round(end.y)))
            penFinish()
        }
    }

    /// PDF_PLOTTER::Text in the stroke font: the text set from where the stroke font would start drawing it, word by
    /// word, its markup's sizes and overbars as the stroke font has them
    public override func text(_ aPos: IPoint, color: PlotColor, _ aText: String, angle: EDAAngle, size aSize: IPoint, hAlign: Int,
                              vAlign: Int, penWidth aWidth: Int, italic: Bool, bold: Bool, _ data: PlotMetadata? = nil) {
        if aSize.x == 0 || aSize.y == 0 { return }
        setColor(color)
        setCurrentLineWidth(aWidth, data)
        let tSize = IPoint(abs(aSize.x), abs(aSize.y))
        let mirrored = aSize.x < 0
        var width = aWidth
        if width == 0 && bold { width = KiMath.round(Double(min(tSize.x, tSize.y)) / 5.0) }
        if width < 0 { width = -width }
        let scalars = Array(aText.unicodeScalars)
        // (GetAlignedDrawPosition: where the stroke font starts its first line, from the anchor)
        var attrs = StrokeFont.Attributes()
        attrs.size = tSize
        attrs.strokeWidth = width
        attrs.hAlign = hAlign
        attrs.vAlign = vAlign
        attrs.bold = bold
        attrs.italic = italic
        var offset = StrokeFont.linePositions(scalars, .zero, attrs).first?.1 ?? .zero
        if mirrored { offset.x = -offset.x }
        let start = aPos + KiMath.rotate(offset, angle)
        var overbars: [Overbar] = []
        if let tree = StrokeFont.MarkupParser(s: scalars).parse() {
            _ = renderMarkupNode(tree, start, size: tSize, angle: angle, mirrored: mirrored, width: width, bold: bold,
                                 italic: italic, style: [], &overbars)
            drawOverbars(overbars, angle: angle)
        } else {
            var pos = start
            for word in Self.words(scalars) {
                pos = renderWord(word, pos, size: tSize, angle: angle, mirrored: mirrored, width: width, bold: bold,
                                 italic: italic, style: [])
            }
        }
    }

    /// PDF_PLOTTER::PlotText: a board's text, as Text sets it
    override func plotText(_ aPos: IPoint, _ text: [Unicode.Scalar], _ attributes: StrokeFont.Attributes, _ data: PlotMetadata?,
                           color: PlotColor? = nil) {
        var size = attributes.size
        if size.x == 0 || size.y == 0 { return }
        if attributes.mirrored { size.x = -size.x }
        self.text(aPos, color: color ?? .unspecified, String(String.UnicodeScalarView(text)), angle: attributes.angle, size: size,
                  hAlign: attributes.hAlign, vAlign: attributes.vAlign, penWidth: attributes.strokeWidth,
                  italic: attributes.italic, bold: attributes.bold, data)
    }
}

/// PDF_STROKE_FONT_SUBSET: up to 255 of the stroke font's glyphs as a Type 3 font's, in a style (bold, italic, a
/// stroke's width and a size's ratio)
final class PDFStrokeFontSubset {
    struct Glyph {
        var unicode: UInt32
        var code: Int
        var name: String
        var stream: String
        var charProcHandle = -1
    }

    let unitsPerEm: Double
    let resourceName: String
    let cmapName: String
    var unicodeToCode: [UInt32: Int] = [:]
    var glyphs: [Glyph]
    var widths = [Double](repeating: 0, count: 256)
    var nextCode = 1
    var lastCode = 0
    var bboxMinX = 0.0, bboxMinY = 0.0, bboxMaxX = 0.0, bboxMaxY = 0.0
    var fontHandle = -1
    let strokeWidthFactor: Double
    let aspectRatio: Double

    init(unitsPerEm: Double, index: Int, strokeWidthFactor: Double, aspectRatio: Double) {
        self.unitsPerEm = unitsPerEm
        resourceName = "/KiCadStroke\(index)"
        cmapName = "KiCadStrokeCMap\(index)"
        self.strokeWidthFactor = strokeWidthFactor
        self.aspectRatio = aspectRatio
        glyphs = [Glyph(unicode: 0, code: 0, name: ".notdef", stream: "")]
    }

    var isFull: Bool { nextCode >= 256 }
    func contains(_ c: UInt32) -> Bool { unicodeToCode[c] != nil }

    /// buildGlyphStream: the glyph's strokes, upright, offset as the advanced configuration has them
    func glyphStream(_ glyph: StrokeFont.Glyph) -> String {
        let xEm = unitsPerEm * aspectRatio
        let yEm = unitsPerEm
        var s = String(format: "%.3f w 1 J 1 j ", unitsPerEm * strokeWidthFactor)
        for stroke in glyph.strokes {
            var first = true
            for p in stroke {
                let x = (p.x + PDFStrokeFontManager.xOffset) * xEm
                var y = p.y * yEm
                y = -y
                y += PDFStrokeFontManager.yOffset * yEm
                s += String(format: first ? "%.3f %.3f m " : "%.3f %.3f l ", x, y)
                first = false
            }
            if !stroke.isEmpty { s += "S " }
        }
        return s
    }

    /// EnsureGlyph: the code of a character's glyph, made where the subset has none and room for one (-1 where full)
    func ensureGlyph(_ c: UInt32) -> Int {
        if let code = unicodeToCode[c] { return code }
        if isFull { return -1 }
        // (glyphIndexForUnicode: a character the font has not drawn as a question mark)
        let question = Int(("?" as Unicode.Scalar).value) - 32
        var index = Int(c) < 32 ? question : Int(c) - 32
        if index < 0 || index >= StrokeFont.glyphCount { index = question }
        let code = nextCode
        nextCode += 1
        lastCode = max(lastCode, code)
        let glyph = StrokeFont.glyph(index)
        // (the glyph's box: from 0 or its width below nothing, from its lowest point or 0 to its highest or 0)
        var minPY = 0.0, maxPY = 0.0
        for stroke in glyph.strokes {
            for p in stroke {
                minPY = min(minPY, p.y)
                maxPY = max(maxPY, p.y)
            }
        }
        let originX = glyph.right - glyph.width, originY = minPY
        let sizeX = glyph.width, sizeY = maxPY - minPY
        let xEm = unitsPerEm * aspectRatio, yEm = unitsPerEm
        var minX = originX * xEm
        var minY = originY * yEm
        var maxX = (originX + sizeX) * xEm
        var maxY = (originY + sizeY) * yEm
        let newMinY = -maxY, newMaxY = -minY
        minY = newMinY
        maxY = newMaxY
        let yOffset = PDFStrokeFontManager.yOffset * yEm
        minY += yOffset
        maxY += yOffset
        let xOffset = PDFStrokeFontManager.xOffset * xEm
        minX += xOffset
        maxX += xOffset
        let halfStroke = unitsPerEm * strokeWidthFactor / 2.0
        minX -= halfStroke
        minY -= halfStroke
        maxX += halfStroke
        maxY += halfStroke
        let width = sizeX * xEm * 1.0
        let stream = String(format: "%.3f 0 %.3f %.3f %.3f %.3f d1 ", width, minX, minY, maxX, maxY) + glyphStream(glyph)
        widths[code] = width
        bboxMinX = min(bboxMinX, minX)
        bboxMinY = min(bboxMinY, minY)
        bboxMaxX = max(bboxMaxX, maxX)
        bboxMaxY = max(bboxMaxY, maxY)
        glyphs.append(Glyph(unicode: c, code: code, name: String(format: "g%02X", code), stream: stream))
        unicodeToCode[c] = code
        return code
    }

    func differencesArray() -> String {
        var s = "[ 0 "
        for code in 0...max(0, lastCode) {
            s += "/" + (glyphs.first { $0.code == code }?.name ?? ".notdef") + " "
        }
        return s + "]"
    }

    func widthsArray() -> String {
        var s = "["
        for code in 0...max(0, lastCode) { s += String(format: " %g", widths[code]) }
        return s + " ]"
    }

    func toUnicodeCMap() -> String {
        func hex(_ c: UInt32) -> String {
            if c <= 0xFFFF { return String(format: "%04X", c) }
            if c <= 0x10FFFF {
                let v = c - 0x10000
                return String(format: "%04X%04X", 0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF))
            }
            return "003F"
        }
        let mapped = glyphs.filter { $0.code != 0 }
        var s = "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n"
            + "/CIDSystemInfo << /Registry (KiCad) /Ordering (StrokeFont) /Supplement 0 >> def\n"
            + "/CMapName /\(cmapName) def\n/CMapType 2 def\n1 begincodespacerange\n<00> <FF>\nendcodespacerange\n"
            + "\(mapped.count) beginbfchar\n"
        for g in mapped { s += String(format: "<%02X> <", g.code) + hex(g.unicode) + ">\n" }
        s += "endbfchar\nendcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"
        return s
    }
}

/// PDF_STROKE_FONT_MANAGER: the stroke font's subsets, by style, in the order of their styles
final class PDFStrokeFontManager {
    /// ADVANCED_CFG's m_PDFStrokeFontWidthFactor, XOffset, YOffset and BoldMultiplier
    static let widthFactor = 0.12
    static let xOffset = 0.1
    static let yOffset = 0.35
    static let boldMultiplier = 1.8

    struct StyleKey: Hashable, Comparable {
        var bold: Bool, italic: Bool, strokeWidth: Int, fontWidth: Int, fontHeight: Int
        static func < (l: StyleKey, r: StyleKey) -> Bool {
            func b(_ v: Bool) -> Int { v ? 1 : 0 }
            return (b(l.bold), b(l.italic), l.strokeWidth, l.fontWidth, l.fontHeight)
                < (b(r.bold), b(r.italic), r.strokeWidth, r.fontWidth, r.fontHeight)
        }
    }

    struct Run {
        var subset: PDFStrokeFontSubset
        var bytes: [UInt8]
    }

    private var groups: [StyleKey: [PDFStrokeFontSubset]] = [:]
    private var nextSubsetIndex = 0
    let unitsPerEm = 1000.0

    /// AllSubsets: in the order of their styles (a std::map's), each style's in the order made
    var allSubsets: [PDFStrokeFontSubset] { groups.keys.sorted().flatMap { groups[$0]! } }

    func subset(for c: UInt32, strokeWidth aStrokeWidth: Int, fontWidth aFontWidth: Int, fontHeight aFontHeight: Int, bold: Bool,
                italic: Bool) -> PDFStrokeFontSubset {
        let strokeWidth = abs(aStrokeWidth), fontWidth = abs(aFontWidth), fontHeight = abs(aFontHeight)
        var factor: Double
        if strokeWidth > 0 && fontHeight > 0 {
            factor = Double(strokeWidth) / Double(fontHeight)
        } else {
            factor = Self.widthFactor
            if bold { factor *= Self.boldMultiplier }
        }
        var aspect = 1.0
        if fontHeight > 0 && fontWidth > 0 { aspect = Double(fontWidth) / Double(fontHeight) }
        let key = StyleKey(bold: bold, italic: italic, strokeWidth: strokeWidth, fontWidth: fontWidth,
                           fontHeight: strokeWidth > 0 ? fontHeight : 0)
        let group = groups[key] ?? []
        if let s = group.first(where: { $0.contains(c) }) { return s }
        for s in group where !s.isFull {
            if s.ensureGlyph(c) >= 0 { return s }
        }
        let s = PDFStrokeFontSubset(unitsPerEm: unitsPerEm, index: nextSubsetIndex, strokeWidthFactor: factor, aspectRatio: aspect)
        nextSubsetIndex += 1
        _ = s.ensureGlyph(c)
        groups[key, default: []].append(s)
        return s
    }

    /// EncodeString: a text's characters as runs of codes, a run to each subset in turn
    func encode(_ text: [Unicode.Scalar], strokeWidth: Int, fontWidth: Int, fontHeight: Int, bold: Bool, italic: Bool) -> [Run] {
        var runs: [Run] = []
        var current: PDFStrokeFontSubset?
        var bytes: [UInt8] = []
        for ch in text {
            let s = subset(for: ch.value, strokeWidth: strokeWidth, fontWidth: fontWidth, fontHeight: fontHeight, bold: bold,
                           italic: italic)
            let code = s.ensureGlyph(ch.value)
            if code < 0 { continue }
            if s !== current {
                if !bytes.isEmpty, let current { runs.append(Run(subset: current, bytes: bytes)) }
                current = s
                bytes = []
            }
            bytes.append(UInt8(code))
        }
        if !bytes.isEmpty, let current { runs.append(Run(subset: current, bytes: bytes)) }
        return runs
    }
}
