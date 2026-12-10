import SwiftUI
import AppKit
import CircuitKit
import KiCadKit
import KiCadRouter

/// The circuit's printed circuit board as KiCad has it: copper, pads, holes, silkscreen and the connections still to
/// route, kept up to date as the board changes in KiCad's PCB editor and as the schematic changes here. Clicking a
/// part selects it in the schematic and in KiCad. Tracks are routed here with the Route tool (KiCad's router, brought
/// over: it walks round what is in the way and keeps the board's clearances), or in KiCad's editor (Edit in KiCad),
/// where the board is also laid out.
struct PCBView: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var board: BoardController
    let circuit: Circuit
    /// Points per millimetre, or nil to fit the board in the window
    @State private var scale: CGFloat?
    @AppStorage("pcbSide") private var sideName = PCBSide.front.rawValue
    private var side: PCBSide { PCBSide(rawValue: sideName) ?? .front }
    /// Whether the Net Inspector is shown
    @AppStorage("pcbNetInspector") private var showsNetInspector = false
    /// What the panel beside the board shows: the board's state and what to do with it (0), or the Appearance
    /// panel's layers (1), objects (2) or nets (3)
    @AppStorage("pcbPanelTab") private var panelTab = 0

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                bar
                Divider()
                content
                if showsNetInspector && board.availability == .board {
                    Divider()
                    PCBNetInspector(appearance: board.appearance, picture: board.picture).frame(height: 230)
                }
            }
            // (the sheets the PCB menu and the Board tab open: here, so that they open whatever the panel shows)
            .sheet(isPresented: $board.panelSheet) { PCBPanelSheet(board: board) }
            Divider()
            // one panel beside the board: its state and what to do with it, or how it is shown
            VStack(spacing: 0) {
                if board.availability == .board {
                    Picker("Panel", selection: $panelTab) {
                        Text("Board").tag(0)
                        Text("Layers").tag(1)
                        Text("Objects").tag(2)
                        Text("Nets").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(8)
                    .help("The board's state, checks and files; or its layers, objects and nets: which are shown, and how")
                    Divider()
                }
                if panelTab > 0 && board.availability == .board {
                    PCBAppearancePanel(appearance: board.appearance, sideName: $sideName, tab: panelTab - 1)
                } else {
                    PCBSidePanel(editor: editor, board: board)
                }
            }
            .frame(width: 300)
            // (the hand assembly's list is the Board tab's)
            .onReceive(board.assembly.$active) { active in if active { panelTab = 0 } }
            .sheet(isPresented: $board.sourcingSheet) { PCBSourcingSheet(board: board) }
        }
        .sheet(item: $board.limitsSheet) { maker in PCBFabricationLimitsSheet(board: board, maker: maker) }
        // View ▸ Zoom In, Zoom Out and Zoom to Fit
        .onChange(of: editor.pcbZoomSerial) { _, _ in
            if let factor = editor.pcbZoomFactor { zoom(by: factor) } else { scale = nil }
        }
    }

    /// Above the board: the tools and what acts on the whole board on the left, how the board is looked at on the
    /// right; under them the options of the tool chosen, a row of its own that scrolls sideways before it crowds
    private var bar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if board.availability == .board {
                    PCBEditBar(editing: board.editing, sizes: board.predefinedSizes, part: .tools)
                }
                if let busy = board.busy {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if board.availability == .board {
                    Picker("Side", selection: $sideName) {
                        ForEach(PCBSide.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Look at the board from the top, or from underneath (mirrored)")
                    Toggle(isOn: $showsNetInspector) { Image(systemName: "list.bullet.rectangle") }
                        .toggleStyle(.button)
                        .help("Show the Net Inspector: the board's nets and their lengths")
                    Button { board.editing.open3DView(boardFile: board.boardFile, title: board.boardName) } label: { Image(systemName: "cube") }
                        .help("3D View: the board with its footprints' 3D models, in a window of its own")
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .frame(height: 34)
            if board.availability == .board {
                Divider()
                ScrollView(.horizontal, showsIndicators: false) {
                    PCBEditBar(editing: board.editing, sizes: board.predefinedSizes, part: .options)
                        .buttonStyle(.borderless)
                        .padding(.horizontal, 12)
                }
                .frame(height: 30)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch board.availability {
        case .noKiCad(let problem):
            PCBEmptyState(symbol: "exclamationmark.triangle", title: "JSpice lays out boards with KiCad", text: problem) {
                HStack {
                    Link("Download KiCad", destination: URL(string: "https://www.kicad.org/download/")!)
                    Button("Look Again") { board.lookAgain() }
                        .help("Look for KiCad again, once it is installed")
                }
            }
        case .unsaved:
            PCBEmptyState(symbol: "doc.badge.plus", title: "Save the circuit first",
                          text: "Its board is kept beside it, a KiCad project with the circuit's name.") {
                Button("Save…") { NSApp.sendAction(#selector(NSDocument.save(_:)), to: nil, from: nil) }
            }
        case .noBoard:
            NewBoardPanel(editor: editor, board: board, design: circuit.pcb ?? PCBDesign())
        case .board:
            if let picture = board.picture {
                PCBAssemblyWatch(assembly: board.assembly) { assembly in
                    if assembly.active {
                        PCBAssemblyBoard(assembly: assembly, picture: picture, single: { canvas(picture, side: $0, background: $1) },
                                         side: { boardSide(picture, side: $0, scale: $1) })
                    } else {
                        canvas(picture)
                    }
                }
            } else {
                ProgressView("Reading the board…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// The board's size on the screen against the size that fits the window
    private var zoomLabel: String {
        guard let scale, let fitted, fitted > 0 else { return "Fit" }
        return "\(Int((scale / fitted * 100).rounded())) %"
    }

    private func zoom(by factor: CGFloat) {
        let current = scale ?? fitted ?? 8
        scale = min(80, max(1, current * factor))
    }

    @State private var fitted: CGFloat?

    /// One side of the board at a scale, as the hand assembly shows both
    private func boardSide(_ picture: KiCadBoardPicture, side: PCBSide, scale: CGFloat) -> some View {
        let view = PCBTransform(bounds: picture.bounds, scale: scale, mirrored: side == .back)
        return PCBBoardCanvas(board: board, editing: board.editing, appearance: board.appearance, assembly: board.assembly, picture: picture, view: view,
                              side: side, selected: selectedFootprints(picture)) { readout(picture, view, at: $0) }
            // (the hand assembly darkens the board's picture and has its surround darkened to match: under the
            // picture is the view's own background, so it is darkened once)
            .background(PCBPainter.background)
    }

    private func canvas(_ picture: KiCadBoardPicture, side: PCBSide? = nil, background: Color = PCBPainter.background) -> some View {
        let side = side ?? self.side
        return GeometryReader { geometry in
            let fit = max(1, min((geometry.size.width - 40) / picture.bounds.width, (geometry.size.height - 40) / picture.bounds.height))
            let s = scale ?? fit
            let view = PCBTransform(bounds: picture.bounds, scale: s, mirrored: side == .back)
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    PCBBoardCanvas(board: board, editing: board.editing, appearance: board.appearance, assembly: board.assembly, picture: picture, view: view,
                                   side: side, selected: selectedFootprints(picture)) { readout(picture, view, at: $0) }
                    .background(PCBPainter.background)
                    .overlay(alignment: .topLeading) { PCBZoomAnchor(appearance: board.appearance, view: view) }
                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                }
                .modifier(PCBZoomFollower(appearance: board.appearance, scale: $scale, size: geometry.size, proxy: proxy))
            }
            .onAppear { fitted = fit }
            .onChange(of: fit) { _, value in fitted = value }
        }
        .background(background)
        .overlay(alignment: .bottomLeading) { PCBEditMessage(editing: board.editing) }
        // (the zoom on the board itself, bottom right, where the schematic has its own)
        .overlay(alignment: .bottomTrailing) {
            ZoomCapsule(label: zoomLabel, zoomOut: { zoom(by: 0.8) }, fit: { scale = nil }, zoomIn: { zoom(by: 1.25) })
                .padding(12)
        }
    }

    private func selectedFootprints(_ picture: KiCadBoardPicture) -> Set<String> {
        guard !editor.selection.isEmpty else { return [] }
        return Set(board.partsOfFootprint.filter { !editor.selection.isDisjoint(with: $0.value) }.keys)
    }

    private func readout(_ picture: KiCadBoardPicture, _ view: PCBTransform, at pointer: CGPoint) -> String? {
        let p = view.board(pointer)
        let position = String(format: "%.2f, %.2f mm", p.x, p.y)
        if let pair = board.editing.pairPreview {
            return "Routing \(pair.positiveNet) and \(pair.negativeNet)  ·  \(String(format: "%.2f mm, gap %.2f mm", pair.width, pair.gap))  ·  \(PCBEditBar.title(pair.layer))  ·  \(position)"
        }
        if let tuning = board.editing.tuning {
            let what = board.editing.tuneMode == .skew ? "Skew" : "Length"
            let status = tuning.status == .tuned ? "tuned" : tuning.status == .tooShort ? "too short" : "too long"
            return "Tuning \(tuning.nets.filter { !$0.isEmpty }.joined(separator: " and "))  ·  \(what) \(String(format: "%.3f mm", tuning.length)), \(status)  ·  \(position)"
        }
        if let pattern = board.editing.selectedPattern, board.editing.tool == .select {
            let what = pattern.mode == .skew ? "skew" : "length"
            let status = pattern.status == .tuned ? "tuned" : pattern.status == .tooShort ? "too short" : "too long"
            return "Tuning pattern of \(pattern.nets.filter { !$0.isEmpty }.joined(separator: " and "))  ·  its \(what) \(String(format: "%.3f mm", pattern.length)), \(status)  ·  \(position)"
        }
        if let preview = board.editing.preview {
            return "Routing \(preview.net ?? "no net")  ·  \(String(format: "%.2f mm", preview.width))  ·  \(PCBEditBar.title(preview.layer))  ·  \(position)"
        }
        if let wire = board.editing.hoveredAirwire, board.editing.tool == .select {
            return "Click to route \(wire.net)\(wire.ends.isEmpty ? "" : ": " + wire.ends.joined(separator: " to "))"
        }
        if let pad = picture.pad(at: p), let footprint = picture.footprints.first(where: { $0.uuid == pad.footprint }) {
            return "\(footprint.reference) pad \(pad.number)  ·  \(pad.net ?? "no net")  ·  \(position)"
        }
        if let footprint = picture.footprint(at: p) {
            return "\(footprint.reference)  ·  \(footprint.value)  ·  \(footprint.libID)\(footprint.isOnBack ? "  ·  underneath" : "")"
        }
        return position
    }
}

enum PCBSide: String, CaseIterable, Identifiable {
    case front, back
    var id: Self { self }
    var title: String { self == .front ? "Top" : "Bottom" }
}

/// Where a point of the board is drawn
struct PCBTransform {
    var bounds: KiCadBox
    var scale: CGFloat
    /// Seen from underneath
    var mirrored: Bool

    var size: CGSize { CGSize(width: bounds.width * scale, height: bounds.height * scale) }

    func point(_ p: KiCadPoint) -> CGPoint {
        CGPoint(x: (mirrored ? bounds.maxX - p.x : p.x - bounds.minX) * scale, y: (p.y - bounds.minY) * scale)
    }

    func board(_ p: CGPoint) -> KiCadPoint {
        KiCadPoint(mirrored ? bounds.maxX - p.x / scale : bounds.minX + p.x / scale, bounds.minY + p.y / scale)
    }

    func path(_ points: [KiCadPoint], closed: Bool) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: point(first))
        for p in points.dropFirst() { path.addLine(to: point(p)) }
        if closed { path.closeSubpath() }
        return path
    }
}

/// The board drawn as KiCad's PCB editor draws it, in its colours
struct PCBPainter {
    let picture: KiCadBoardPicture
    let view: PCBTransform
    let side: PCBSide
    let selected: Set<String>
    let drc: KiCadFabrication.DRCReport?
    /// Tracks and vias not drawn, by id (those the track being routed has shoved aside, drawn where they now go)
    var hidden: Set<String> = []
    /// What the Appearance panel shows of the board and how, the nets highlighted (none: everything, as it is)
    var display: PCBDisplay?

    /// Round the board: a neutral dark, as the window's own dark surfaces are (not KiCad's blue-black)
    static let backgroundLevel = 0.11
    static let background = Color(white: backgroundLevel)
    static let substrate = Color(red: 0.05, green: 0.16, blue: 0.13)
    static let front = Color(red: 0.784, green: 0.204, blue: 0.204)
    static let back = Color(red: 0.302, green: 0.498, blue: 0.769)
    static let inner: [Color] = [Color(red: 0.5, green: 0.78, blue: 0.5), Color(red: 0.81, green: 0.49, blue: 0.17),
                                 Color(red: 0.31, green: 0.8, blue: 0.8), Color(red: 0.86, green: 0.38, blue: 0.55)]
    static let plated = Color(red: 0.89, green: 0.72, blue: 0.18)
    static let via = Color(white: 0.85)
    static let hole = Color(white: 0.1)
    static let frontSilk = Color(red: 0.95, green: 0.93, blue: 0.63)
    static let backSilk = Color(red: 0.91, green: 0.7, blue: 0.65)
    static let edge = Color(red: 0.82, green: 0.82, blue: 0.8)

    func color(_ layer: String) -> Color { Self.color(layer) }

    /// A board's text drawn in KiCad's font, moved by `offset` (mm)
    static func drawText(_ text: KiCadBoardPicture.Text, in context: GraphicsContext, view: PCBTransform, color: Color,
                         offset: KiCadPoint = .zero) {
        guard let strokes = PCBTextStrokes.shared.strokes(text) else { return }
        func at(_ p: IPoint) -> CGPoint { view.point(KiCadPoint(Double(p.x) / 1e6 + offset.x, Double(p.y) / 1e6 + offset.y)) }
        var path = Path()
        for seg in strokes.segments {
            path.move(to: at(seg.a))
            path.addLine(to: at(seg.b))
        }
        context.stroke(path, with: .color(color.opacity(0.9)),
                       style: StrokeStyle(lineWidth: max(0.5, Double(strokes.width) / 1e6 * view.scale), lineCap: .round, lineJoin: .round))
    }

    static func color(_ layer: String) -> Color {
        switch layer {
        case "F.Cu": return front
        case "B.Cu": return back
        default:
            let n = Int(layer.dropFirst(2).prefix { $0.isNumber }) ?? 1
            return inner[(n - 1) % inner.count]
        }
    }

    func draw(_ context: GraphicsContext) {
        let s = view.scale
        // (only what the appearance shows)
        let picture = display?.visible(self.picture) ?? self.picture
        let a = display?.appearance ?? KiCadBoardAppearance()
        // the board itself
        let closed = picture.outline.filter(\.closed)
        if !closed.isEmpty {
            var shape = Path()
            for line in closed { shape.addPath(view.path(line.points, closed: true)) }
            context.fill(shape, with: .color(Self.substrate), style: FillStyle(eoFill: true))
        } else if let box = KiCadBox(picture.outline.flatMap(\.points)) {
            context.fill(view.path([KiCadPoint(box.minX, box.minY), KiCadPoint(box.maxX, box.minY), KiCadPoint(box.maxX, box.maxY),
                                    KiCadPoint(box.minX, box.maxY)], closed: true), with: .color(Self.substrate))
        }

        // copper, the far side first, dimmed
        let near = side == .front ? "F.Cu" : "B.Cu"
        var layers = picture.copperLayers
        if side == .front { layers.reverse() }
        for layer in layers {
            let dim = layer != near
            let tint = color(layer).opacity((dim ? 0.45 : 0.9) * (display?.alpha(layer) ?? 1))
            for zone in picture.zones where zone.layer == layer && !zone.isRuleArea {
                if zone.fills.isEmpty {
                    context.stroke(view.path(zone.outline, closed: true), with: .color(tint), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                } else {
                    var fill = Path()
                    for polygon in zone.fills { fill.addPath(view.path(polygon, closed: true)) }
                    // (a net's own colour, or its class's, in the net colour mode All: PCB_RENDER_SETTINGS::GetColor)
                    let zoneColor = display?.copperColor(zone.net) ?? color(layer)
                    context.fill(fill, with: .color(zoneColor.opacity((dim ? 0.25 : 0.5) * (display?.alpha(layer) ?? 1) * a.zoneOpacity / 0.6)))
                }
            }
            // rule areas (keepouts) on the layer: outlined, as KiCad draws them, in red
            for zone in picture.zones where zone.layer == layer && zone.isRuleArea {
                let outline = view.path(zone.outline, closed: true)
                context.fill(outline, with: .color(Color.red.opacity(dim ? 0.05 : 0.1)))
                context.stroke(outline, with: .color(Color.red.opacity(dim ? 0.4 : 0.8)), style: StrokeStyle(lineWidth: 1, dash: [6, 3]))
            }
            for track in picture.tracks where track.layer == layer && !hidden.contains(track.uuid) {
                let trackColor = display?.copperColor(track.net).map { $0.opacity((dim ? 0.45 : 0.9) * (display?.alpha(layer) ?? 1)) } ?? tint
                context.stroke(view.path(track.points, closed: false), with: .color(trackColor.opacity(a.trackOpacity)),
                               style: StrokeStyle(lineWidth: max(0.5, track.width * s), lineCap: .round, lineJoin: .round))
            }
            let padSide = layer == "F.Cu" ? "F" : layer == "B.Cu" ? "B" : nil
            if let padSide {
                var pads = Path()
                for pad in picture.pads where pad.sides == padSide {
                    if let c = display?.copperColor(pad.net) {
                        context.fill(view.path(pad.outline, closed: true),
                                     with: .color(c.opacity((dim ? 0.45 : 0.9) * (display?.alpha(layer) ?? 1) * a.padOpacity)))
                    } else {
                        pads.addPath(view.path(pad.outline, closed: true))
                    }
                }
                context.fill(pads, with: .color(tint.opacity(a.padOpacity)))
            }
        }
        // plated through the board
        var plated = Path()
        for pad in picture.pads where pad.sides == "FB" {
            if let c = display?.copperColor(pad.net) {
                context.fill(view.path(pad.outline, closed: true), with: .color(c.opacity(a.padOpacity)))
            } else {
                plated.addPath(view.path(pad.outline, closed: true))
            }
        }
        context.fill(plated, with: .color(Self.plated.opacity(a.padOpacity)))
        for via in picture.vias where !hidden.contains(via.uuid) {
            let c = view.point(via.center), r = via.size * s / 2
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                         with: .color((display?.copperColor(via.net) ?? Self.via).opacity(a.viaOpacity)))
        }
        // holes
        var holes = Path()
        for pad in picture.pads {
            guard let drill = pad.drill else { continue }
            let c = view.point(pad.center)
            let (w, h) = (drill.width * s, drill.height * s)
            if abs(w - h) < 0.01 {
                holes.addEllipse(in: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h))
            } else {
                // an oval hole, turned with its pad
                let slot = Path(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerRadius: min(w, h) / 2)
                let angle = view.mirrored ? pad.angle : -pad.angle
                holes.addPath(slot.applying(CGAffineTransform(rotationAngle: angle * .pi / 180).concatenating(CGAffineTransform(translationX: c.x, y: c.y))))
            }
        }
        for via in picture.vias where !hidden.contains(via.uuid) {
            let c = view.point(via.center), r = via.drill * s / 2
            holes.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        }
        context.fill(holes, with: .color(Self.hole))

        // silkscreen, this side's
        let silkLayer = side == .front ? "F.SilkS" : "B.SilkS"
        let silk = (side == .front ? Self.frontSilk : Self.backSilk).opacity(display?.alpha(silkLayer) ?? 1)
        for line in picture.silkscreen where line.layer == silkLayer {
            let path = view.path(line.points, closed: line.closed)
            if line.filled { context.fill(path, with: .color(silk.opacity(0.85))) }
            context.stroke(path, with: .color(silk.opacity(0.85)), style: StrokeStyle(lineWidth: max(0.5, line.width * s), lineCap: .round, lineJoin: .round))
        }
        // the board's own texts in KiCad's font: this side's silkscreen's, the copper's in its layer's colour, the
        // others' dimmed (the other side's silkscreen left out); those being dragged drawn where they go
        for text in picture.texts where !(text.layer.hasSuffix("SilkS") && text.layer != silkLayer) && !hidden.contains(text.uuid) {
            Self.drawText(text, in: context, view: view, color: text.layer == silkLayer ? silk : text.layer.hasSuffix(".Cu")
                          ? Self.color(text.layer) : Color.white.opacity(0.55))
        }
        // the edge
        for line in picture.outline {
            context.stroke(view.path(line.points, closed: line.closed), with: .color(Self.edge),
                           style: StrokeStyle(lineWidth: max(1, line.width * s), lineCap: .round, lineJoin: .round))
        }

        // references, on this side's parts (the other side's dimmed), kept upright
        for footprint in picture.footprints {
            guard let label = footprint.label else { continue }
            let mine = footprint.isOnBack == (side == .back)
            let height = max(7, label.height * s)
            var angle = label.angle.truncatingRemainder(dividingBy: 360)
            if angle < 0 { angle += 360 }
            if angle > 90 && angle <= 270 { angle -= 180 }
            var text = context
            let at = view.point(label.visible ? label.at : footprint.box.center)
            text.translateBy(x: at.x, y: at.y)
            text.rotate(by: .degrees(view.mirrored ? angle : -angle))
            text.draw(Text(footprint.reference).font(.system(size: height, weight: .medium)).foregroundStyle((mine ? silk : Color.white).opacity(mine ? 1 : 0.4)),
                      at: .zero)
        }

        // the parts selected, here and in the schematic
        for footprint in picture.footprints where selected.contains(footprint.uuid) {
            let box = footprint.box
            let a = view.point(KiCadPoint(box.minX, box.minY)), b = view.point(KiCadPoint(box.maxX, box.maxY))
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -2, dy: -2)
            context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(Color.accentColor.opacity(0.18)))
            context.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(Color.accentColor), lineWidth: 1.5)
        }

        // the connections still to route, each net's in its colour where the Nets tab gives it one (RATSNEST_VIEW_ITEM)
        var byNet: [String: Path] = [:]
        for wire in picture.airwires {
            byNet[wire.net, default: Path()].move(to: view.point(wire.from))
            byNet[wire.net, default: Path()].addLine(to: view.point(wire.to))
        }
        for (net, airwires) in byNet {
            let wireColor = display?.ratsnestColor(net) ?? Color.white.opacity(0.7)
            context.stroke(airwires, with: .color(wireColor), lineWidth: 0.8)
        }

        // the nets highlighted (the rest darkened)
        display?.drawHighlight(context, picture, view)

        // what the design rules check found
        if let drc {
            for violation in drc.violations + drc.unconnected {
                guard let position = violation.items.compactMap(\.position).first else { continue }
                let c = view.point(position)
                let mark = Path { p in
                    p.move(to: CGPoint(x: c.x, y: c.y - 7))
                    p.addLine(to: CGPoint(x: c.x + 6, y: c.y + 5))
                    p.addLine(to: CGPoint(x: c.x - 6, y: c.y + 5))
                    p.closeSubpath()
                }
                let tint: Color = violation.severity == "error" ? .red : .orange
                context.fill(mark, with: .color(tint.opacity(0.85)))
                context.stroke(mark, with: .color(.white), lineWidth: 0.8)
            }
        }
    }
}

/// The board drawn, and what is being done to it here: the track being routed, the tracks and vias selected. The
/// pointer and the keys drive the tool chosen (KiCad's keys: V via, / posture, ⌫ back a step, Esc stop, End finish,
/// W width, Page Up and Down the layer).
struct PCBBoardCanvas: View {
    @ObservedObject var board: BoardController
    @ObservedObject var editing: PCBEditing
    @ObservedObject var appearance: PCBAppearance
    /// Building the board by hand: its value's places lit
    @ObservedObject var assembly: PCBAssembly
    /// The board as it is (all of it: what is shown of it is `shown`)
    let picture: KiCadBoardPicture
    let view: PCBTransform
    let side: PCBSide
    let selected: Set<String>
    let readout: (CGPoint) -> String?
    @FocusState private var focused: Bool

    /// The footprints selected: those of the parts selected in the schematic, and those selected here
    private var footprints: Set<String> { selected.union(editing.footprintSelection) }
    /// What the Appearance panel shows of the board, which is what the pointer picks from
    private var shown: KiCadBoardPicture { appearance.display.visible(picture) }

    var body: some View {
        Canvas { context, _ in
            let draggedTexts = editing.draggingTexts ? Set(editing.dragging?.uuids ?? []) : []
            PCBPainter(picture: picture, view: view, side: side, selected: footprints, drc: board.drc ?? editing.quickDRC,
                       hidden: (editing.preview?.moved ?? []).union(editing.dragPreview?.moved ?? []).union(editing.pairPreview?.moved ?? [])
                           .union(draggedTexts).union(editing.footprintDragPreview?.moved ?? []),
                       display: appearance.display)
                .draw(context)
            // the board's other graphics, its dimensions, and what the graphics tools are doing (PCBGraphics.swift)
            PCBGraphicsPainter(picture: picture, view: view, graphics: editing.graphics, selection: editing.selection,
                               dragging: draggedTexts.isEmpty ? nil : (draggedTexts, editing.dragging?.delta ?? .zero))
                .draw(context)
            // building it by hand: the value's places lit, the rest darkened, the parts placed ticked
            if assembly.active {
                let lit = HandAssembly.lines(picture.footprints).first { $0.id == assembly.current }?.footprints ?? []
                PCBAssemblyPainter(picture: picture, view: view, side: side, lit: Set(lit), placed: assembly.placed).draw(context)
            }
            // the board's texts being dragged, where they go, and those selected, boxed
            for text in picture.texts where draggedTexts.contains(text.uuid) {
                PCBPainter.drawText(text, in: context, view: view, color: .white, offset: editing.dragging?.delta ?? .zero)
            }
            for text in picture.texts where editing.selection.contains(text.uuid) {
                guard let box = PCBTextStrokes.shared.box(text) else { continue }
                let a = view.point(KiCadPoint(box.minX, box.minY)), b = view.point(KiCadPoint(box.maxX, box.maxY))
                let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -2, dy: -2)
                context.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(Color.accentColor), lineWidth: 1.5)
            }
            PCBEditPainter(picture: picture, view: view, preview: editing.preview, drag: editing.dragPreview ?? editing.footprintDragTracks, pair: editing.pairPreview,
                           selection: editing.selection,
                           dragging: editing.dragging, airwire: editing.tool == .select ? editing.hoveredAirwire : nil,
                           zone: editing.tool == .zone ? (editing.zoneCorners, editing.zonePreview, editing.layer, editing.zoneKind == .keepout) : nil,
                           tuning: editing.tuning, pattern: editing.tool == .select ? editing.selectedPattern : nil)
                .draw(context)
            // the zone selected, and the point editor's handles on it
            if editing.tool == .select, let outline = editing.zoneOutlineShown {
                PCBZoneHandles(outline: outline, view: view).draw(context)
            }
            // the box being drawn to select with: solid taking what is wholly in it, dashed what it touches
            if let area = editing.selectionArea {
                let a = view.point(area.from), b = view.point(area.to)
                let rect = Path(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
                context.fill(rect, with: .color(Color.accentColor.opacity(0.12)))
                context.stroke(rect, with: .color(Color.accentColor), style: StrokeStyle(lineWidth: 1, dash: area.touching ? [5, 3] : []))
            }
        }
        .frame(width: view.size.width, height: view.size.height)
        .overlay {
            BoardHoverReadout(text: readout) { pointer in
                guard let pointer else {
                    if editing.hoveredAirwire != nil { editing.hoveredAirwire = nil }
                    return
                }
                let p = view.board(pointer)
                editing.graphics.scale = view.scale
                editing.pointerMoved(p)
                // (a line of the ratsnest under the pointer, where a click routes it: not over a track, which it selects)
                let wire = editing.tool == .select && picture.copper(at: p, layers: picture.copperLayers, slop: 3 / view.scale) == nil
                    ? picture.airwire(at: p, slop: 3 / view.scale) : nil
                if wire != editing.hoveredAirwire { editing.hoveredAirwire = wire }
            }
        }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { drag in
                let flags = NSEvent.modifierFlags
                if editing.zoneDragChanged(from: view.board(drag.startLocation), to: view.board(drag.location), in: picture, slop: 5 / view.scale,
                                           pixel: 1 / view.scale, fixedLength: flags.contains(.command), free: flags.contains(.shift)) { return }
                // (an edit point of the graphic selected dragged, as KiCad's point editor drags it)
                if editing.graphics.dragChanged(from: view.board(drag.startLocation), to: view.board(drag.location)) { return }
                editing.dragChanged(from: view.board(drag.startLocation), to: view.board(drag.location), in: picture,
                                    selected: footprints, leftward: drag.location.x < drag.startLocation.x,
                                    moveOnly: NSEvent.modifierFlags.contains(.option))
            }
            .onEnded { drag in
                if editing.zoneDragEnded(at: view.board(drag.location)) { return }
                if editing.graphics.dragEnded() { return }
                let flags = NSEvent.modifierFlags
                let mode = PCBEditing.AreaSelection(shift: flags.contains(.shift), command: flags.contains(.command))
                guard editing.selectionArea != nil else {
                    editing.dragEnded(at: view.board(drag.location), force: flags.contains(.command))
                    return
                }
                Task {
                    guard let chosen = await editing.endSelectionArea(footprints: footprints, mode: mode) else { return }
                    editing.footprintSelection = chosen
                    board.select(footprints: chosen)
                }
            })
        .onTapGesture(coordinateSpace: .local) { location in
            focused = true
            let p = view.board(location)
            let flags = NSEvent.modifierFlags
            let extending = flags.contains(.command) || flags.contains(.shift)
            let picture = shown
            // (the highlight tool: the net there highlighted)
            if appearance.highlightTool && !editing.isDragging && !editing.isRouting {
                appearance.highlightNet(at: p, scale: view.scale, picture: picture)
                return
            }
            // (a track or via being dragged with the pointer: kept there)
            if editing.isDragging {
                Task { await editing.fixDrag(at: p) }
                return
            }
            switch editing.tool {
            case .route, .pair:
                editing.click(at: p, double: (NSApp.currentEvent?.clickCount ?? 1) >= 2)
            case .zone:
                editing.zoneClick(at: p, double: (NSApp.currentEvent?.clickCount ?? 1) >= 2)
            case .tune:
                editing.tuneClick(at: p)
            case .via:
                editing.viaClick(at: p)
            case .text:
                editing.textClick(at: p)
            case .footprint:
                editing.footprintClick(at: p)
            case .draw, .dimension, .measure:
                editing.graphics.click(at: p, double: (NSApp.currentEvent?.clickCount ?? 1) >= 2)
            case .select:
                // a tuning pattern (a click on one of its tracks, as KiCad selects one), else a track or via, else a
                // connection still to route (routed), else a part
                if !extending { editing.patternSelection = nil }
                if !extending { editing.deselectZone() }
                if !extending, let pattern = editing.pattern(at: p, in: picture, slop: 3 / view.scale) {
                    editing.patternSelection = pattern
                    editing.selection = []
                    board.select(footprint: nil, extending: false)
                    editing.footprintSelection = []
                } else if editing.select(at: p, in: picture, slop: 3 / view.scale, extending: extending) {
                    if !extending {
                        board.select(footprint: nil, extending: false)
                        editing.footprintSelection = []
                    }
                } else if let text = PCBTextStrokes.shared.text(at: p, in: picture, layers: Set(picture.texts.map(\.layer))) {
                    // a text of the board's own
                    if extending { editing.selection.formSymmetricDifference([text]) } else {
                        editing.selection = [text]
                        board.select(footprint: nil, extending: false)
                        editing.footprintSelection = []
                    }
                } else if let item = editing.graphics.item(at: p) {
                    // a graphic or dimension of the board's own (a graphic selected alone shows its edit points)
                    if extending { editing.selection.formSymmetricDifference([item]) } else {
                        editing.selection = [item]
                        board.select(footprint: nil, extending: false)
                        editing.footprintSelection = []
                    }
                } else if !extending, let wire = picture.airwire(at: p, slop: 3 / view.scale) {
                    editing.routeConnection(wire)
                } else {
                    let footprint = picture.footprint(at: p)
                    board.select(footprint: footprint?.uuid, extending: extending)
                    if let uuid = footprint?.uuid {
                        if extending { editing.footprintSelection.formSymmetricDifference([uuid]) } else { editing.footprintSelection = [uuid] }
                    } else if !extending {
                        editing.footprintSelection = []
                        // (else the zone there, by its outline or its fill)
                        editing.selectZone(at: p, slop: 3 / view.scale)
                    }
                }
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in key(press) ? .handled : .ignored }
        .modifier(PCBClipboardCommands(board: board, editing: editing, footprints: footprints, scale: Double(view.scale)))
        .onDeleteCommand {
            if editing.undoZoneCorner() || editing.graphics.back() { return }
            if editing.deleteZoneSelection(slop: 5 / view.scale) { return }
            editing.isRouting ? editing.undoSegment() : editing.deleteSelection()
        }
        .onChange(of: editing.tool) { _, _ in focused = true }
        .onAppear { if editing.tool != .select { focused = true } }
    }

    private func key(_ press: KeyPress) -> Bool {
        // KiCad's keys for its drawing tools and its measure tool (⌃⇧L, ⌃⇧A, ⌃⇧C, ⌃⇧P, ⌃⇧H, ⌃⇧M)
        if press.modifiers.contains(.control) && press.modifiers.contains(.shift) && !press.modifiers.contains(.command) && !editing.isRouting {
            let kinds: [String: PCBGraphicsEditing.Kind] = ["l": .line, "a": .arc, "c": .circle, "p": .polygon]
            let key = press.characters.lowercased()
            if let kind = kinds[key] {
                editing.graphics.kind = kind
                editing.tool = .draw
                return true
            }
            if key == "h" {
                editing.graphics.dimensionKind = .orthogonal
                editing.tool = .dimension
                return true
            }
            if key == "m" {
                editing.tool = .measure
                return true
            }
        }
        // the menus' keys (⌘ and ⌥) left to them
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return false }
        // (a zone's handles and corners, properties and locks: PCBZoneEditing.swift, PCBProperties.swift)
        if editing.propertiesKey(press, footprints: footprints) { return true }
        switch press.key {
        case .escape:
            if editing.isDragging {
                editing.cancelDrag()
            } else if editing.cancelFootprintDrag() {
                // (the footprint drag dropped)
            } else if editing.isRouting {
                editing.stop()
            } else if editing.cancelZone() {
                // (the zone being drawn dropped)
            } else if editing.tuning != nil {
                editing.cancelTuning()
            } else if editing.graphics.escape() {
                // (the graphic or dimension being drawn dropped, or the ruler taken away)
            } else if editing.tool != .select {
                editing.tool = .select
            } else {
                editing.selection = []
                editing.footprintSelection = []
                editing.patternSelection = nil
                board.select(footprint: nil, extending: false)
            }
            return true
        case .delete, .deleteForward:
            if editing.undoZoneCorner() || editing.graphics.back() { return true }
            if editing.deleteZoneSelection(slop: 5 / view.scale) { return true }
            if editing.isRouting { editing.undoSegment() } else { editing.deleteSelection() }
            return true
        case .return, .end:
            guard editing.isRouting else { return false }
            editing.finishToRatsnest()
            return true
        case .pageUp:
            editing.stepLayer(-1)
            return true
        case .pageDown:
            editing.stepLayer(1)
            return true
        default:
            break
        }
        // (KiCad's Highlight Net at the pointer, Clear Net Highlighting, and the high contrast mode)
        switch press.characters {
        case "`":
            if let p = editing.pointer { appearance.highlightNet(at: p, scale: view.scale, picture: shown) }
            return true
        case "~":
            appearance.clearHighlight()
            return true
        case "h" where !editing.isRouting, "H" where !editing.isRouting:
            appearance.toggleHighContrast()
            return true
        default:
            break
        }
        switch press.characters.lowercased() {
        case "x": editing.tool = .route
        case "6": editing.tool = .pair
        case "z" where !editing.isRouting: editing.tool = .zone
        case "a" where !editing.isRouting: editing.tool = .footprint
        case "7" where !editing.isRouting, "8" where !editing.isRouting, "9" where !editing.isRouting:
            editing.tuneMode = press.characters == "7" ? .single : press.characters == "8" ? .diffPair : .skew
            editing.tool = .tune
        case "1" where editing.tuning != nil: editing.stepTuning(spacing: 1)
        case "2" where editing.tuning != nil: editing.stepTuning(spacing: -1)
        case "3" where editing.tuning != nil: editing.stepTuning(amplitude: 1)
        case "4" where editing.tuning != nil: editing.stepTuning(amplitude: -1)
        case "d" where !editing.isRouting: editing.dragAtPointer(freeAngle: false)
        case "g" where !editing.isRouting: editing.dragAtPointer(freeAngle: true)
        case "v" where press.modifiers.contains(.shift) && !editing.isRouting: editing.tool = .via
        case "v": editing.placeVia()
        case "/": editing.flipPosture()
        case "w" where editing.tool == .draw: editing.graphics.stepWidth(!press.modifiers.contains(.shift))
        case "w": editing.stepWidth(press.modifiers.contains(.shift) ? -1 : 1)
        case "b": editing.fillZones()
        case "i", "u": editing.selectNets(in: picture)
        case "r" where editing.tool == .select: editing.rotate(footprints)
        case "f" where editing.tool == .select: editing.flip(footprints)
        case "+", "=": editing.stepLayer(1)
        case "-": editing.stepLayer(-1)
        default: return false
        }
        return true
    }
}

/// The track being routed (its fixed part, the part following the pointer, the via to be placed at its end, the line
/// on to where it should go next, its net's pads), and the tracks and vias selected
struct PCBEditPainter {
    let picture: KiCadBoardPicture
    let view: PCBTransform
    let preview: BoardEditing.Preview?
    /// A track or via being dragged, as it now goes
    var drag: BoardEditing.DragPreview?
    /// A differential pair being routed, as it now goes
    var pair: BoardEditing.PairPreview?
    let selection: Set<String>
    var dragging: (uuids: [String], delta: KiCadPoint)?
    /// The connection still to route under the pointer, which a click routes
    var airwire: KiCadConnectivity.Airwire?
    /// The zone being drawn: its corners, the pointer, its layer, and whether it is a rule area
    var zone: (corners: [KiCadPoint], preview: [KiCadPoint], layer: String, keepout: Bool)?
    /// The length tuning under way
    var tuning: BoardEditing.TuningPreview?
    /// The tuning pattern selected
    var pattern: BoardEditing.TuningPatternInfo?

    func draw(_ context: GraphicsContext) {
        let s = view.scale
        if let pattern {
            // its tracks, the outline its meanders keep within and the line it was placed over, dashed, as KiCad draws
            // a pattern selected
            let members = Set(pattern.members)
            for track in picture.tracks where members.contains(track.uuid) {
                let path = view.path(track.points, closed: false)
                let w = max(0.5, track.width * s)
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: w + 3, lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(PCBPainter.color(track.layer)), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            if pattern.outline.count > 2 {
                context.stroke(view.path(pattern.outline, closed: true), with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            }
            if pattern.baseLine.count > 1 {
                context.stroke(view.path(pattern.baseLine, closed: false), with: .color(Color.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
        }
        if let tuning {
            // the meandered line (a pair's two), outlined green when tuned, orange when still short, red when long
            let mark: Color = tuning.status == .tuned ? .green : tuning.status == .tooShort ? .orange : .red
            let w = max(0.5, tuning.width * s)
            for line in tuning.lines where line.count > 1 {
                let path = view.path(line, closed: false)
                context.stroke(path, with: .color(mark.opacity(0.7)), style: StrokeStyle(lineWidth: w + 3, lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(PCBPainter.color(tuning.layer)), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
        }
        if let zone, !zone.corners.isEmpty {
            // its sides so far, the leader to the pointer and the loop back to the first dashed (at 45° or 90° in
            // those line modes), its corners marked
            let color = zone.keepout ? Color.red : PCBPainter.color(zone.layer)
            let placed = view.path(zone.corners, closed: false)
            context.fill(view.path(zone.preview, closed: true), with: .color(color.opacity(0.18)))
            context.stroke(placed, with: .color(color), lineWidth: 1.5)
            if zone.preview.count > zone.corners.count, let last = zone.corners.last, let first = zone.corners.first {
                context.stroke(view.path([last] + zone.preview.dropFirst(zone.corners.count) + [first], closed: false), with: .color(color),
                               style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
            }
            for corner in zone.corners {
                let c = view.point(corner)
                context.stroke(Path(CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(.white), lineWidth: 1)
            }
        }
        if let airwire {
            var line = Path()
            line.move(to: view.point(airwire.from))
            line.addLine(to: view.point(airwire.to))
            context.stroke(line, with: .color(.yellow), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            for end in [airwire.from, airwire.to] {
                let c = view.point(end)
                context.stroke(Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)), with: .color(.yellow), lineWidth: 1.5)
            }
        }
        // footprints being dragged: their pads and outline where they would go
        if let (uuids, d) = dragging {
            let moving = Set(uuids)
            func moved(_ points: [KiCadPoint]) -> [KiCadPoint] { points.map { KiCadPoint($0.x + d.x, $0.y + d.y) } }
            var pads = Path()
            for pad in picture.pads where moving.contains(pad.footprint) { pads.addPath(view.path(moved(pad.outline), closed: true)) }
            context.fill(pads, with: .color(Color.white.opacity(0.35)))
            context.stroke(pads, with: .color(.white), lineWidth: 1)
            for footprint in picture.footprints where moving.contains(footprint.uuid) {
                let b = footprint.box
                let corners = moved([KiCadPoint(b.minX, b.minY), KiCadPoint(b.maxX, b.minY), KiCadPoint(b.maxX, b.maxY), KiCadPoint(b.minX, b.maxY)])
                context.stroke(view.path(corners, closed: true), with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        if !selection.isEmpty {
            for track in picture.tracks where selection.contains(track.uuid) {
                let path = view.path(track.points, closed: false)
                let w = max(0.5, track.width * s)
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: w + 3, lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(PCBPainter.color(track.layer)), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            for via in picture.vias where selection.contains(via.uuid) {
                let c = view.point(via.center), r = via.size * s / 2 + 1.5
                context.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(.white), lineWidth: 2)
            }
        }
        if let drag {
            // what is dragged, and what it has shoved aside, where it now goes; outlined in red where it is in the way
            for track in drag.tracks {
                let path = view.path(track.points, closed: false)
                let w = max(0.5, track.width * s)
                if drag.violates {
                    context.stroke(path, with: .color(Color.red.opacity(0.8)), style: StrokeStyle(lineWidth: w + 3, lineCap: .round, lineJoin: .round))
                }
                context.stroke(path, with: .color(PCBPainter.color(track.layer)), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            for via in drag.vias {
                let c = view.point(via.center), r = via.size * s / 2
                let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                context.fill(ring, with: .color(PCBPainter.via))
                context.stroke(ring, with: .color(drag.violates ? Color.red : Color.white), lineWidth: 1)
            }
        }
        if let pair {
            // the pair's nets' pads, to see where it goes; what it has shoved aside; its two lines and their vias
            var pads = Path()
            for pad in picture.pads where pad.net == pair.positiveNet || pad.net == pair.negativeNet {
                pads.addPath(view.path(pad.outline, closed: true))
            }
            context.stroke(pads, with: .color(Color.white.opacity(0.9)), lineWidth: 1.2)
            for track in pair.shovedTracks {
                context.stroke(view.path(track.points, closed: false), with: .color(PCBPainter.color(track.layer).opacity(0.9)),
                               style: StrokeStyle(lineWidth: max(0.5, track.width * s), lineCap: .round, lineJoin: .round))
            }
            for via in pair.shovedVias {
                let c = view.point(via.center), r = via.size * s / 2
                context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(PCBPainter.via))
            }
            let w = max(0.5, pair.width * s)
            for line in [pair.positive, pair.negative] where line.count > 1 {
                let path = view.path(line, closed: false)
                context.stroke(path, with: .color(pair.clear ? Color.white.opacity(0.35) : Color.red.opacity(0.7)),
                               style: StrokeStyle(lineWidth: w + 2, lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(PCBPainter.color(pair.layer)), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            }
            for via in [pair.positiveVia, pair.negativeVia].compactMap({ $0 }) {
                let c = view.point(via), r = pair.viaSize * s / 2
                let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                context.fill(ring, with: .color(PCBPainter.via))
                context.stroke(ring, with: .color(Color.white), lineWidth: 1)
            }
        }
        guard let preview else { return }
        // what the track has shoved aside, where it now goes
        for track in preview.shovedTracks {
            context.stroke(view.path(track.points, closed: false), with: .color(PCBPainter.color(track.layer).opacity(0.9)),
                           style: StrokeStyle(lineWidth: max(0.5, track.width * s), lineCap: .round, lineJoin: .round))
        }
        for via in preview.shovedVias {
            let c = view.point(via.center), r = via.size * s / 2
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(PCBPainter.via))
        }
        let color = PCBPainter.color(preview.layer)
        // the net's pads, to see where it goes
        if let net = preview.net {
            var pads = Path()
            for pad in picture.pads where pad.net == net { pads.addPath(view.path(pad.outline, closed: true)) }
            context.stroke(pads, with: .color(Color.white.opacity(0.9)), lineWidth: 1.2)
        }
        let w = max(0.5, preview.width * s)
        let style = StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round)
        if preview.tail.count > 1 { context.stroke(view.path(preview.tail, closed: false), with: .color(color), style: style) }
        if preview.head.count > 1 {
            let head = view.path(preview.head, closed: false)
            context.stroke(head, with: .color(Color.white.opacity(0.35)), style: StrokeStyle(lineWidth: w + 2, lineCap: .round, lineJoin: .round))
            context.stroke(head, with: .color(color), style: style)
        }
        if let via = preview.via {
            let c = view.point(via), r = preview.viaSize * s / 2
            let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            context.fill(ring, with: .color(PCBPainter.via))
            context.stroke(ring, with: .color(.white), lineWidth: 1)
        }
        if let target = preview.target, let end = preview.head.last ?? preview.tail.last {
            var line = Path()
            line.move(to: view.point(end))
            line.addLine(to: view.point(target))
            context.stroke(line, with: .color(Color.yellow.opacity(0.9)), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
        }
    }
}

/// The tools of the PCB view, and the routing tool's layer and width; undo and redo of what was done here
struct PCBEditBar: View {
    /// The bar's two rows: the tools and what acts on the whole board, always the same; and under them the options of
    /// the tool chosen and of what is selected
    enum Part { case tools, options }

    @ObservedObject var editing: PCBEditing
    /// The project's pre-defined sizes, which the width menu offers as KiCad's does
    var sizes = KiCadProject.PredefinedSizes()
    var part = Part.tools

    static func trackTitle(_ width: Double) -> String { String(format: "Track %g mm", width) }
    static func viaTitle(_ via: KiCadProject.PredefinedSizes.Via) -> String { String(format: "Via %g mm, hole %g mm", via.diameter, via.drill) }

    /// What the width menu shows: the width chosen from its list, the pre-defined one, or the net class's
    private var widthTitle: String {
        if let w = editing.width { return String(format: "%.2f mm", w) }
        let i = editing.sizeChoice.track
        if i > 0 && i <= sizes.trackWidths.count { return Self.trackTitle(sizes.trackWidths[i - 1]) }
        return "Net class width"
    }

    static func help(_ tool: PCBEditing.Tool) -> String {
        switch tool {
        case .select:
            return "Select and move parts (drag; R rotates, F flips), select tracks and vias (⌫ deletes them); drag a track or via (or D, G at any angle) and the router moves it"
        case .route:
            return "Route tracks (X): click a pad, click to fix, double-click to finish; V via, / posture, Esc stop"
        case .pair:
            return "Route differential pairs (6): click a pad of a pair's net (USB_P and USB_N, D+ and D-), both tracks follow at the net class's pair width and gap; V vias, / posture, Esc stop"
        case .via:
            return "Add vias (⇧V): click to place one onto the track, pad or zone there, of its net; refused where the design rules keep it off other copper"
        case .tune:
            return "Tune a track's length (7), a differential pair's (8) or its skew (9): click the track, move along it, click to keep the meanders; 1 2 spacing, 3 4 amplitude, Esc drops it"
        case .text:
            return "Add text: click to place the words typed in beside the tool, on the layer chosen (in the board's text style for the layer; mirrored underneath); drag a text with the select tool to move it, R turns it, ⌫ deletes it"
        case .footprint:
            return "Place a footprint (A): look for one of KiCad's libraries' beside the tool, click to place it (a part of the board alone, not in the schematic: a logo, a test point, a fiducial)"
        case .draw:
            return "Draw lines, arcs, rectangles, circles and polygons (⌃⇧L, ⌃⇧A, ⌃⇧C, ⌃⇧P) on any layer, with the layer's pen (W, ⇧W wider, narrower); on Board Outline they are the board's edge; a graphic selected shows its points to drag"
        case .dimension:
            return "Draw dimensions (⌃⇧H): aligned, orthogonal, center, radial and leader, in the board's dimension settings"
        case .measure:
            return "Measure (⌃⇧M): click two points for the distance between them, its x and y and its angle (⇧ holds it to 45°); it changes nothing"
        case .zone:
            return "Draw a zone (Z): click its corners, double-click the last: a copper zone of a net, filled round everything else, or a rule area keeping tracks, vias, pads or pours out (⌫ takes a corner back, Esc drops it)"
        }
    }

    static func textLayerTitle(_ layer: String) -> String { PCBNames.layer(layer) }

    static func title(_ layer: String) -> String {
        switch layer {
        case "F.Cu": return "Top"
        case "B.Cu": return "Bottom"
        default: return "Inner " + String(layer.dropFirst(2).prefix { $0.isNumber })
        }
    }

    var body: some View {
        switch part {
        case .tools: tools
        case .options: options
        }
    }

    /// The options of the tool chosen, and of the tracks, vias and other items selected
    private var options: some View {
        HStack(spacing: 8) {
            if editing.tool.routes {
                Menu {
                    Button("Net Class Values") {
                        editing.width = nil
                        editing.sizeChoice = .init()
                    }
                    // the project's pre-defined sizes (Board Setup), as KiCad's track width menu lists them
                    if !sizes.trackWidths.isEmpty || !sizes.vias.isEmpty {
                        Section("Pre-defined Sizes") {
                            ForEach(Array(sizes.trackWidths.enumerated()), id: \.offset) { i, w in
                                Toggle(Self.trackTitle(w), isOn: Binding(
                                    get: { editing.width == nil && editing.sizeChoice.track == i + 1 },
                                    set: { _ in
                                        editing.width = nil
                                        editing.sizeChoice.track = i + 1
                                    }))
                            }
                            ForEach(Array(sizes.vias.enumerated()), id: \.offset) { i, v in
                                Toggle(Self.viaTitle(v), isOn: Binding(get: { editing.sizeChoice.via == i + 1 },
                                                                       set: { _ in editing.sizeChoice.via = i + 1 }))
                            }
                        }
                    }
                    Divider()
                    ForEach(PCBEditing.widths, id: \.self) { w in
                        Button(String(format: "%.2f mm", w)) { editing.width = w }
                    }
                } label: {
                    Text(widthTitle)
                }
                .fixedSize()
                .help("The width of new tracks (W, ⇧W) and the size of their vias: their net class's, one of the project's pre-defined sizes (Board Setup), or a width chosen here")
                // (the router's settings, set once and seldom changed: a menu away, as KiCad keeps them in a dialog)
                Menu {
                    Picker("Other Nets' Tracks in the Way", selection: $editing.shove) {
                        Text("Walk Around").tag(false)
                        Text("Shove").tag(true)
                    }
                    .pickerStyle(.inline)
                    Picker("Corners", selection: $editing.corners) {
                        Text("45°").tag(Direction45.CornerMode.mitered45)
                        Text("45° Rounded").tag(Direction45.CornerMode.rounded45)
                        Text("90°").tag(Direction45.CornerMode.mitered90)
                        Text("90° Rounded").tag(Direction45.CornerMode.rounded90)
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Override Locks", isOn: $editing.overridesLocks)
                } label: {
                    Label("Routing Options", systemImage: "slider.horizontal.3")
                }
                .fixedSize()
                .help("The router's settings: what a new track does with other nets' tracks and vias in its way (walks round them, or shoves them aside), the corners it takes (45° or 90°, mitred or rounded into arcs), and whether locked items are moved, dragged and deleted as the others are")
            }
            if editing.tool == .select && !editing.selection.isEmpty {
                Menu("Width") {
                    // (the project's pre-defined widths first, as KiCad's Edit Track & Via Properties offers them)
                    if !sizes.trackWidths.isEmpty {
                        Section("Pre-defined Sizes") {
                            ForEach(Array(sizes.trackWidths.enumerated()), id: \.offset) { _, w in
                                Button(Self.trackTitle(w)) { editing.resizeSelection(width: w) }
                            }
                        }
                        Divider()
                    }
                    ForEach(PCBEditing.widths, id: \.self) { w in
                        Button(String(format: "%.2f mm", w)) { editing.resizeSelection(width: w) }
                    }
                }
                .fixedSize()
                .help("The width of the tracks selected")
                Menu("Via Size") {
                    if !sizes.vias.isEmpty {
                        Section("Pre-defined Sizes") {
                            ForEach(Array(sizes.vias.enumerated()), id: \.offset) { _, v in
                                Button(Self.viaTitle(v)) { editing.resizeSelection(via: (v.diameter, v.drill)) }
                            }
                        }
                        Divider()
                    }
                    ForEach(PCBEditing.viaSizes, id: \.self) { v in
                        Button(String(format: "%.2f / %.2f mm", v.diameter, v.drill)) { editing.resizeSelection(via: (v.diameter, v.drill)) }
                    }
                }
                .fixedSize()
                .help("The diameter and drill of the vias selected")
            }
            PCBPropertiesBar(editing: editing)
            if editing.tool == .select, let pattern = editing.selectedPattern {
                // (the tuning pattern selected: its target and largest amplitude, as its properties panel sets them)
                Text(pattern.mode == .skew ? "Skew" : "Length").foregroundStyle(.secondary)
                TextField("Target", value: Binding<Double?>(
                    get: { pattern.target.opt >= Double(MeanderSettings.lengthUnconstrained) / 1e6 ? nil : pattern.target.opt },
                    set: { editing.setPatternTarget($0) }), format: .number.precision(.fractionLength(0...3)))
                    .frame(width: 70)
                    .help(pattern.mode == .skew ? "The skew the pattern is tuned to, mm (the positive line longer by it), within 0.1 mm"
                          : "The length the pattern is tuned to, mm, within 0.1 mm (empty: as long as its meanders make it)")
                Text("mm").foregroundStyle(.secondary)
                TextField("Amplitude", value: Binding<Double>(
                    get: { Double(pattern.settings.maxAmplitude) / 1e6 },
                    set: { editing.setPatternAmplitude($0) }), format: .number.precision(.fractionLength(0...3)))
                    .frame(width: 60)
                    .help("The meanders' largest amplitude, mm")
                Button("Delete Pattern") { editing.deleteSelectedPattern() }
                    .help("The pattern deleted, its line made straight again along the line it was placed over")
            }
            if editing.tool == .tune {
                Picker("Tune", selection: $editing.tuneMode) {
                    Text("Track Length").tag(BoardRouter.TuningMode.single)
                    Text("Pair Length").tag(BoardRouter.TuningMode.diffPair)
                    Text("Pair Skew").tag(BoardRouter.TuningMode.skew)
                }
                .labelsHidden()
                .fixedSize()
                .help("What to tune: a track's length (7), a differential pair's (8), or the skew between its two lines (9)")
                if editing.tuneMode == .skew {
                    TextField("Skew", value: $editing.tuneSkew, format: .number.precision(.fractionLength(0...3)))
                        .frame(width: 70)
                        .help("The skew to reach, mm (the positive line longer by it), within 0.1 mm")
                } else {
                    TextField("Length", value: $editing.tuneLength, format: .number.precision(.fractionLength(0...3)))
                        .frame(width: 70)
                        .help("The length to reach, mm, within 0.1 mm")
                }
                Text("mm").foregroundStyle(.secondary)
            }
            if editing.tool == .text {
                TextField("Text", text: $editing.textToPlace)
                    .frame(width: 150)
                    .help("The words to place")
                Picker("Layer", selection: $editing.textLayer) {
                    ForEach(["F.SilkS", "B.SilkS"] + editing.layers + ["F.Fab", "B.Fab", "Dwgs.User", "Cmts.User"], id: \.self) { layer in
                        Text(Self.textLayerTitle(layer)).tag(layer)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("The layer the text goes on")
            }
            if editing.tool == .footprint {
                PCBFootprintSearch(editing: editing)
            }
            PCBGraphicsBar(editing: editing, graphics: editing.graphics)
            if editing.tool == .zone {
                Picker("Zone", selection: $editing.zoneKind) {
                    Text("Copper Zone").tag(PCBEditing.ZoneKind.copper)
                    Text("Rule Area").tag(PCBEditing.ZoneKind.keepout)
                }
                .labelsHidden()
                .fixedSize()
                .help("A copper zone of a net, or a rule area that keeps things out")
                if editing.zoneKind == .copper {
                    Picker("Net", selection: $editing.zoneNet) {
                        Text("Ground").tag(String?.none)
                        Divider()
                        ForEach(editing.nets, id: \.self) { net in Text(net).tag(Optional(net)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("The zone's net: by default the board's ground")
                } else {
                    Toggle("Tracks", isOn: $editing.zoneKeepout.tracks).help("Keep tracks out of the rule area")
                    Toggle("Vias", isOn: $editing.zoneKeepout.vias).help("Keep vias out of the rule area")
                    Toggle("Pads", isOn: $editing.zoneKeepout.pads).help("Keep pads out of the rule area")
                    Toggle("Pours", isOn: $editing.zoneKeepout.copperPour).help("Keep copper pours out of the rule area")
                    Toggle("Footprints", isOn: $editing.zoneKeepout.footprints).help("Keep footprints out of the rule area")
                }
            }
        }
    }

    /// The tools, and what acts on the whole board: routing everything, pours and the like, undo and redo
    /// The tools of every day, each a click away; the others in the menu beside them, which shows the one chosen
    static let everydayTools: [PCBEditing.Tool] = [.select, .route, .via, .zone, .text]
    static let furtherTools: [PCBEditing.Tool] = [.pair, .tune, .footprint, .draw, .dimension, .measure]

    private var tools: some View {
        HStack(spacing: 8) {
            Picker("Tool", selection: Binding<PCBEditing.Tool?>(
                get: { Self.everydayTools.contains(editing.tool) ? editing.tool : nil },
                set: { if let tool = $0 { editing.tool = tool } })) {
                ForEach(Self.everydayTools) { tool in
                    Image(systemName: tool.symbol).help(Self.help(tool)).tag(Optional(tool))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Menu {
                ForEach(Self.furtherTools) { tool in
                    Toggle(isOn: Binding(get: { editing.tool == tool }, set: { if $0 { editing.tool = tool } })) {
                        Label(tool.title, systemImage: tool.symbol)
                    }
                }
            } label: {
                if Self.furtherTools.contains(editing.tool) {
                    Label(editing.tool.title, systemImage: editing.tool.symbol).labelStyle(.titleAndIcon)
                } else {
                    Image(systemName: "ellipsis.circle")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(Self.furtherTools.contains(editing.tool) ? Self.help(editing.tool)
                  : "More tools: differential pairs (6), length tuning (7, 8, 9), footprints (A), graphics, dimensions and measuring; the one chosen is shown here")
            // (the copper layer worked on: always here, whatever the tool and whatever the panel beside the board shows)
            Picker("Layer", selection: $editing.layer) {
                ForEach(editing.layers, id: \.self) { layer in
                    Label { Text(PCBNames.layer(layer)) } icon: { Image(systemName: "square.fill").foregroundStyle(PCBPainter.color(layer)) }
                        .tag(layer)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("The active copper layer: where tracks are routed and zones drawn (Page Up, Page Down); changed while routing, a via takes the track there")
            Menu {
                Button("Route All Connections") { editing.routeAll() }
                Button("Route All but Ground (for a Pour)") { editing.routeAll(groundToo: false) }
            } label: {
                Image(systemName: "wand.and.rays")
            } primaryAction: {
                editing.routeAll()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(editing.isRouting)
            .help("Route every connection still to route with the router, one at a time as you would, in one change (undo takes it back)")
            Menu {
                // (what is done most first; the rest by what it is about)
                Button("Fill Zones") { editing.fillZones() }
                Menu("Ground Pour") {
                    Button("On the Bottom") { editing.addPour(layers: [editing.layers.last ?? "B.Cu"]) }
                    Button("On the Top") { editing.addPour(layers: [editing.layers.first ?? "F.Cu"]) }
                    Button("On Both Sides") {
                        editing.addPour(layers: [editing.layers.first ?? "F.Cu", editing.layers.last ?? "B.Cu"])
                    }
                    if editing.layers.count > 2 {
                        Button("On Every Layer") { editing.addPour(layers: editing.layers) }
                    }
                    Divider()
                    Button("Stitch Ground Pours") { editing.stitchPours() }
                    Button("Remove Pours") { editing.removePours() }
                }
                Divider()
                Button("Teardrops…") { editing.editTeardrops() }
                Button("Remove Teardrops") { editing.removeTeardrops() }
                Button("Update All Tuning Patterns") { editing.updateAllPatterns() }
                    .disabled(editing.patterns.isEmpty)
                Divider()
                Button("Fit Outline to Parts") { editing.fitOutline() }
                Menu("Mounting Holes") {
                    ForEach(BoardEditing.mountingHoles, id: \.screw) { hole in
                        Button(hole.screw) { editing.addMountingHoles(screw: hole.screw) }
                    }
                }
            } label: {
                Image(systemName: "square.on.square.dashed")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(editing.isRouting)
            .help("What is done to the whole board: its zones filled again (B), ground pours, teardrops, tuning patterns, its outline fitted to its parts, mounting holes")
            Button { editing.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .sheet(isPresented: Binding(get: { editing.teardropSettings != nil }, set: { if !$0 { editing.teardropSettings = nil } })) {
                    PCBTeardropSheet(editing: editing, settings: editing.teardropSettings ?? TeardropSettings())
                }
                .confirmationDialog("Select Net:", isPresented: Binding(get: { editing.viaNetChoice != nil },
                                                                      set: { if !$0 { editing.viaNetChoice = nil } })) {
                    ForEach(editing.viaNetChoice?.nets ?? [], id: \.self) { net in
                        Button(net) { if let at = editing.viaNetChoice?.at { editing.viaClick(at: at, net: net) } }
                    }
                } message: {
                    Text("The via is where the fills of several nets' zones meet: which net is it of?")
                }
                .disabled(editing.undoName == nil || editing.isRouting)
                .help(editing.undoName.map { "Undo \($0)" } ?? "Undo")
            Button { editing.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(editing.redoName == nil || editing.isRouting)
                .help(editing.redoName.map { "Redo \($0)" } ?? "Redo")
        }
    }
}

/// How to go on with the tool, or what it could not do
struct PCBEditMessage: View {
    @ObservedObject var editing: PCBEditing

    var body: some View {
        if let message = editing.message {
            Text(message)
                .font(.caption)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .padding(10)
                .allowsHitTesting(false)
        }
    }
}

/// A net class's widths and gaps (mm), and the nets it takes, edited where they are shown: the router takes them as
/// they are entered, and the board's KiCad project keeps them
struct PCBNetClassRow: View {
    @ObservedObject var board: BoardController
    let netClass: KiCadProject.NetClass
    @State private var edited: KiCadProject.NetClass
    @State private var nets: String
    @State private var impedance = false

    init(board: BoardController, netClass: KiCadProject.NetClass) {
        self.board = board
        self.netClass = netClass
        _edited = State(initialValue: netClass)
        _nets = State(initialValue: netClass.patterns.joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(netClass.name).font(.callout.weight(.medium)).foregroundStyle(.primary)
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 3) {
                GridRow {
                    Text("Track").foregroundStyle(.secondary)
                    field(\.trackWidth, "The width of its tracks")
                    Text("Gap").foregroundStyle(.secondary)
                    field(\.clearance, "How far its copper keeps from other nets'")
                }
                GridRow {
                    Text("Via").foregroundStyle(.secondary)
                    field(\.viaDiameter, "Its vias' diameter")
                    Text("Drill").foregroundStyle(.secondary)
                    field(\.viaDrill, "Its vias' hole")
                }
            }
            .font(.caption)
            if netClass.name != "Default" {
                TextField("Nets", text: $nets, prompt: Text("Nets: GND, +*V"))
                    .font(.caption)
                    .onSubmit { commit() }
                    .help("The nets it takes: names, or patterns such as +*V, separated by commas")
            }
            Button("Width for Impedance…") { impedance = true }
                .controlSize(.small)
                .help("The track width (or a differential pair's width and gap) for a target impedance on a layer, worked out from the board's own stackup, and applied to this net class")
        }
        .sheet(isPresented: $impedance) {
            PCBImpedanceSheet(board: board, netClass: netClass)
        }
        .onChange(of: netClass) { _, value in
            edited = value
            nets = value.patterns.joined(separator: ", ")
        }
    }

    private func field(_ key: WritableKeyPath<KiCadProject.NetClass, Double>, _ help: String) -> some View {
        TextField("", value: Binding(get: { edited[keyPath: key] }, set: { edited[keyPath: key] = $0 }),
                  format: .number.precision(.fractionLength(0...3)))
            .labelsHidden()
            .frame(width: 52, alignment: .leading)
            .onSubmit { commit() }
            .help(help + " (mm)")
    }

    private func commit() {
        var next = edited
        next.patterns = nets.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard next != netClass, next.trackWidth > 0, next.clearance >= 0, next.viaDiameter > next.viaDrill, next.viaDrill > 0 else {
            if next != netClass { NSSound.beep() }
            return
        }
        board.setNetClass(next)
    }
}

/// The board's copper layer count, changed where the board's size is (KiCad's Board Setup, Physical Stackup: the
/// stackup brought to the new layers as KiCad brings it, the items on the layers removed taken away once the user
/// says so)
struct PCBCopperLayersRow: View {
    @ObservedObject var board: BoardController
    @ObservedObject var editing: PCBEditing
    let copperLayers: Int

    var body: some View {
        Picker("Copper layers", selection: Binding(get: { copperLayers },
                                                   set: { n in if n != copperLayers { editing.requestCopperLayers(n) } })) {
            ForEach(BoardEditing.copperLayerCounts, id: \.self) { Text("\($0)").tag($0) }
        }
        .help("The number of copper layers: the stackup follows (the board as thick as it was, 0.1 mm prepregs), and the tracks, vias and drawings on layers taken away are deleted")
        .disabled(editing.isRouting || board.busy != nil)
        .alert("Delete the items on the layers removed?", isPresented: Binding(
            get: { editing.copperLayersToConfirm != nil },
            set: { if !$0 { editing.copperLayersToConfirm = nil } })) {
            Button("Delete and Change", role: .destructive) { editing.confirmCopperLayers() }
            Button("Cancel", role: .cancel) { editing.copperLayersToConfirm = nil }
        } message: {
            let ask = editing.copperLayersToConfirm
            Text("\(ask?.items ?? 0) item\(ask?.items == 1 ? " is" : "s are") on the copper layers \(ask?.count ?? 0) layers leave out. Their tracks, vias, drawings and texts are deleted, and zones taken off them.")
        }
    }
}

/// The board's setup, seldom changed and put away until asked for: the project's pre-defined track widths and via
/// sizes (KiCad's Board Setup, Pre-defined Sizes), which the routing tool's width menu offers, and the stackup's and
/// the rules' editors
struct PCBBoardSetupSection: View {
    @ObservedObject var board: BoardController
    @ObservedObject var editing: PCBEditing
    /// Put away until asked for: it is seldom changed
    @AppStorage("pcbPanelSetup") private var shows = false
    @State private var width: Double?
    @State private var diameter: Double?
    @State private var drill: Double?

    var body: some View {
        Section("Board setup", isExpanded: $shows) {
            let sizes = board.predefinedSizes
            ForEach(Array(sizes.trackWidths.enumerated()), id: \.offset) { i, w in
                row(PCBEditBar.trackTitle(w)) { $0.trackWidths.remove(at: i) }
            }
            HStack {
                TextField("Track width", value: $width, format: .number.precision(.fractionLength(0...4)),
                          prompt: Text("Width"))
                    .textFieldStyle(.roundedBorder).labelsHidden()
                    .frame(width: 60)
                Text("mm").foregroundStyle(.secondary)
                Spacer()
                Button("Add Track Width") {
                    guard let w = width else { return }
                    change { $0.trackWidths.append(w) }
                    width = nil
                }
                .disabled(width == nil)
            }
            .help("A track width for the routing tool's width menu (Board Setup ▸ Pre-defined Sizes)")
            ForEach(Array(sizes.vias.enumerated()), id: \.offset) { i, v in
                row(PCBEditBar.viaTitle(v)) { $0.vias.remove(at: i) }
            }
            HStack {
                TextField("Via diameter", value: $diameter, format: .number.precision(.fractionLength(0...4)),
                          prompt: Text("Via"))
                    .textFieldStyle(.roundedBorder).labelsHidden()
                    .frame(width: 52)
                TextField("Via hole", value: $drill, format: .number.precision(.fractionLength(0...4)),
                          prompt: Text("Hole"))
                    .textFieldStyle(.roundedBorder).labelsHidden()
                    .frame(width: 52)
                Text("mm").foregroundStyle(.secondary)
                Spacer()
                Button("Add Via Size") {
                    guard let d = diameter, let h = drill else { return }
                    change { $0.vias.append(.init(diameter: d, drill: h)) }
                    diameter = nil
                    drill = nil
                }
                .disabled(diameter == nil || drill == nil)
            }
            .help("A via's diameter and hole for the routing tool's width menu (Board Setup ▸ Pre-defined Sizes); the hole smaller than the via")
            PCBSetupEditorsRow(board: board, editing: editing)
        }
    }

    private func row(_ title: String, remove: @escaping (inout KiCadProject.PredefinedSizes) -> Void) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            Button { change(remove) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Take it out of the project's pre-defined sizes")
        }
    }

    /// The project's pre-defined sizes changed (sorted as KiCad's Board Setup sorts them), refused as KiCad refuses
    /// a via's hole as large as the via
    private func change(_ body: (inout KiCadProject.PredefinedSizes) -> Void) {
        var sizes = board.predefinedSizes
        body(&sizes)
        guard sizes.problem == nil else {
            NSSound.beep()
            return
        }
        board.setPredefinedSizes(sizes)
    }
}

/// The board's size and its corners' radius, typed in beside it when its outline is one rectangle (as a new board's
/// is): the outline is drawn again from its top left corner
struct PCBOutlineRow: View {
    @ObservedObject var editing: PCBEditing
    let width: Double
    let height: Double
    /// nil: an outline other than one rectangle, shown as it is
    let radius: Double?
    @State private var edited: (width: Double, height: Double, radius: Double)

    init(editing: PCBEditing, width: Double, height: Double, radius: Double?) {
        self.editing = editing
        self.width = width
        self.height = height
        self.radius = radius
        _edited = State(initialValue: (width, height, radius ?? 0))
    }

    var body: some View {
        if radius != nil {
            LabeledContent("Board") {
                HStack(spacing: 4) {
                    field(\.width, "Its width")
                    Text("×").foregroundStyle(.secondary)
                    field(\.height, "Its height")
                    Text("mm").foregroundStyle(.secondary)
                }
                .fixedSize()
            }
            .onChange(of: width) { _, value in edited.width = value }
            .onChange(of: height) { _, value in edited.height = value }
            .onChange(of: radius) { _, value in edited.radius = value ?? 0 }
            LabeledContent("Corners") {
                HStack(spacing: 4) {
                    field(\.radius, "Its corners' radius, 0 for square corners")
                    Text("mm").foregroundStyle(.secondary)
                }
            }
        } else {
            LabeledContent("Board", value: String(format: "%.1f × %.1f mm", width, height))
        }
    }

    private func field(_ key: WritableKeyPath<(width: Double, height: Double, radius: Double), Double>, _ help: String) -> some View {
        TextField("", value: Binding(get: { edited[keyPath: key] }, set: { edited[keyPath: key] = $0 }),
                  format: .number.precision(.fractionLength(0...2)))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 46)
            .onSubmit { commit() }
            .help(help + " (mm)")
    }

    private func commit() {
        let e = edited
        guard e.width != width || e.height != height || e.radius != (radius ?? 0) else { return }
        guard e.width > 0, e.height > 0, e.radius >= 0, e.radius <= min(e.width, e.height) / 2 else {
            NSSound.beep()
            edited = (width, height, radius ?? 0)
            return
        }
        editing.setOutline(width: e.width, height: e.height, radius: e.radius)
    }
}

/// What the PCB view shows where it has no board to show
struct PCBEmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            actions()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A new board for the circuit: its parts' style and its copper layers chosen, then made beside the circuit's file
struct NewBoardPanel: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var board: BoardController
    let design: PCBDesign

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "cpu").font(.system(size: 40)).foregroundStyle(.tint)
            Text("Make a printed circuit board").font(.title2.weight(.semibold))
            Text("The board is a KiCad project beside the circuit's file (\(board.boardName)), its parts placed in the schematic's order inside an outline round them. Lay it out and route it in KiCad's PCB editor: changes to the schematic go to the board, and changes to the board come back, as you make them.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 520)
            Form {
                Picker("Parts", selection: Binding(get: { design.style }, set: { style in
                    editor.editBoard("Board Parts' Style") { $0.style = style }
                })) {
                    ForEach(PCBDesign.Style.allCases) { Text($0.title).tag($0) }
                }
                .help("The footprints for parts that have none of their own: leaded parts through holes, or surface-mount parts (0805, SOT-23, SOIC)")
                Picker("Copper layers", selection: Binding(get: { design.copperLayers }, set: { layers in
                    editor.editBoard("Board Layers") { $0.copperLayers = layers }
                })) {
                    Text("2").tag(2)
                    Text("4").tag(4)
                    Text("6").tag(6)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(width: 380, height: 130)
            if !board.unassigned.isEmpty {
                Label("No footprint for \(board.unassigned.joined(separator: ", ")): choose them in the inspector, or place them in KiCad.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .frame(maxWidth: 520)
            }
            Button {
                board.createBoard()
            } label: {
                Label("Make Board", systemImage: "plus.rectangle.on.rectangle").padding(.horizontal, 8)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(board.busy != nil)
            if let failure = board.failure {
                Text(failure).foregroundStyle(.red).frame(maxWidth: 520)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Beside the board: how it and the schematic stand, what is waiting for the user's word, what the updates did, the
/// design rules check, and the parts
struct PCBSidePanel: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var board: BoardController
    /// The sections put away or not: the parts shown, what is seldom looked at put away until asked for
    @AppStorage("pcbPanelParts") private var showsParts = true
    @AppStorage("pcbPanelNetClasses") private var showsNetClasses = false
    @AppStorage("pcbPanelChanges") private var showsChanges = false

    /// From the top: what is wrong; the board's state, and what waits for the user's word; what to do with the board,
    /// in the order of making one (design, fabrication, assembly); what the checks found; then its parts, and its
    /// setup, seldom changed
    var body: some View {
        List {
            if let failure = board.failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    if board.isOpenInKiCad && !board.isLive {
                        Button("Write the Board's File Anyway") { Task { await board.update(force: true) } }
                            .help("KiCad will not see the change until it reads the file again (File ▸ Revert)")
                    }
                }
            }
            PCBAssemblyHost(editor: editor, board: board, assembly: board.assembly)
            if board.availability == .board { status }
            if !board.removed.isEmpty {
                Section("Deleted on the board") {
                    ForEach(board.removed, id: \.self) { change in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(change.description)
                            HStack {
                                Button("Delete from Schematic") { board.deleteFromSchematic(change) }
                                Button("Put Back") { board.putBack(change) }
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            if !board.warnings.isEmpty || !board.unassigned.isEmpty {
                Section("To look at") {
                    ForEach(board.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    if !board.unassigned.isEmpty {
                        Label("No footprint for \(board.unassigned.joined(separator: ", ")): choose one in the inspector.", systemImage: "questionmark.square.dashed")
                            .foregroundStyle(.orange)
                    }
                }
            }
            if board.availability == .board { actions }
            PCBDRCSection(board: board, editing: board.editing)
            if let picture = board.picture, !picture.footprints.isEmpty { parts(picture) }
            if board.availability == .board && !board.netClasses.isEmpty {
                Section("Net classes", isExpanded: $showsNetClasses) {
                    ForEach(board.netClasses, id: \.name) { PCBNetClassRow(board: board, netClass: $0) }
                }
            }
            if board.availability == .board, board.picture != nil {
                PCBBoardSetupSection(board: board, editing: board.editing)
            }
            if !board.notes.isEmpty {
                Section("Notes") {
                    ForEach(board.notes, id: \.self) { Text($0).font(.callout) }
                }
            }
            if !board.log.isEmpty {
                Section("Changes", isExpanded: $showsChanges) {
                    ForEach(board.log.prefix(30)) { entry in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.text).font(.callout)
                            Text(entry.date, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder private var status: some View {
        Section {
            if board.isLive {
                Label("Open in KiCad: changes go both ways as you make them", systemImage: "link").foregroundStyle(.green)
            } else if board.isOpenInKiCad {
                VStack(alignment: .leading, spacing: 6) {
                    Label("KiCad has the board open, but JSpice can't reach it: turn on KiCad's API in its Preferences ▸ Plugins (Enable KiCad API).",
                          systemImage: "link.badge.plus")
                        .foregroundStyle(.orange)
                    if !board.apiEnabled {
                        Button("Turn On KiCad's API") { board.enableAPI() }.controlSize(.small)
                    }
                }
            } else {
                Label(board.boardName, systemImage: "doc").foregroundStyle(.secondary)
            }
            if board.pending.isEmpty && board.removed.isEmpty {
                Label("The schematic and the board agree", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else if !board.pending.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(board.pending.count) change\(board.pending.count == 1 ? "" : "s") to take to the board", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.orange)
                    ForEach(board.pending.prefix(6), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    Button("Update Board") { Task { await board.update() } }.controlSize(.small)
                }
            }
            if let picture = board.picture {
                let unrouted = picture.airwires.count
                Label(unrouted == 0 ? "Every connection routed" : "\(unrouted) connection\(unrouted == 1 ? "" : "s") to route",
                      systemImage: unrouted == 0 ? "checkmark.circle" : "point.topleft.down.to.point.bottomright.curvepath")
                if let size = picture.boardSize {
                    PCBOutlineRow(editing: board.editing, width: size.width, height: size.height, radius: picture.outlineCornerRadius)
                }
                PCBCopperLayersRow(board: board, editing: board.editing, copperLayers: picture.copperLayers.count)
            }
        }
    }

    /// A button as the others of the list are, with a mark that it opens a menu: the menu popped up under the pointer
    /// (a SwiftUI Menu in a list is drawn smaller and grey, as if it could not be chosen)
    private func menuButton(_ title: String, systemImage: String, help: String, items: @escaping () -> [PopUpMenu.Item]) -> some View {
        Button {
            PopUpMenu.show(items())
        } label: {
            HStack(spacing: 4) {
                Label(title, systemImage: systemImage)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .disabled(board.busy != nil)
        .help(help)
    }

    /// The board houses to make the fabrication files for, with KiCad (`port` false) or JSpice's own writers
    private func fabricationItems(port: Bool) -> [PopUpMenu.Item] {
        func make(_ maker: KiCadFabrication.Maker) -> PopUpMenu.Item {
            PopUpMenu.Item.action(maker.title + "…", { if port { board.fabricateWithoutKiCad(maker) } else { board.fabricate(maker) } })
        }
        var items: [PopUpMenu.Item] = KiCadFabrication.Maker.allCases.filter { $0 != .generic }.map { make($0) }
        items.append(PopUpMenu.Item.separator)
        items.append(make(.generic))
        return items
    }

    /// What to do with the board, in the order of making one
    @ViewBuilder private var actions: some View {
        Section("Design") {
            Button("Edit in KiCad", systemImage: "square.and.pencil") { board.openInKiCad() }
                .help("Lay out and route the board in KiCad's PCB editor: what you change there comes back here, and what you change in the schematic goes there (⌥⌘K)")
            Button("Check Design Rules", systemImage: "checklist") { board.checkDesignRules() }
                .disabled(board.busy != nil)
                .help("KiCad's full design rules check of the board; what it finds is listed below and marked on the board")
            menuButton("Board House Limits", systemImage: "ruler",
                       help: "A board house's manufacturing limits against the board's rules, and applied to them") {
                KiCadFabrication.Maker.allCases.filter { !$0.services.isEmpty }.map { maker in
                    PopUpMenu.Item.action(maker.title + "…", { board.limitsSheet = maker })
                }
            }
        }
        .buttonStyle(.borderless)
        Section("Fabrication") {
            menuButton("Fabrication Files", systemImage: "shippingbox",
                       help: "The files a board house makes the board from: Gerbers, drill files, and for assembly its positions and bill of materials") {
                // (JSpice's own writers: no STEP model and no picture, which need KiCad; where KiCad is not installed
                // the items above are made by them already, and the submenu would only say the same twice)
                var items = fabricationItems(port: false)
                if case .noKiCad = board.availability { return items }
                items += [PopUpMenu.Item.separator, PopUpMenu.Item.submenu("Without KiCad", fabricationItems(port: true))]
                return items
            }
            Button("Panelize…", systemImage: "square.grid.2x2") { board.panelSheet = true }
                .disabled(board.busy != nil)
                .help("A panel of copies of the board on tabs or V-cuts, with rails, fiducials and tooling holes, for a board house or an assembly line")
        }
        .buttonStyle(.borderless)
        Section("Assembly") {
            Button("Parts, Stock and Prices…", systemImage: "cart") { board.sourcingSheet = true }
                .disabled(board.busy != nil)
                .help("The board's parts looked up at a supplier of your choice (Octopart through Nexar, or Mouser), with your own key: stock, prices and what the order comes to")
            Button("Hand Assembly", systemImage: "hand.point.up.left") { board.assembly.active.toggle() }
                .help("Building the board by hand: the parts in the order of soldering them, one value at a time lit on the board, each place ticked off as it is placed")
        }
        .buttonStyle(.borderless)
    }

    private func parts(_ picture: KiCadBoardPicture) -> some View {
        Section("Parts", isExpanded: $showsParts) {
            ForEach(picture.footprints.sorted { $0.reference.localizedStandardCompare($1.reference) == .orderedAscending }, id: \.uuid) { footprint in
                let parts = board.partsOfFootprint[footprint.uuid] ?? []
                Button {
                    board.select(footprint: footprint.uuid, extending: false)
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(footprint.reference).font(.callout.weight(.medium)).foregroundStyle(.primary).frame(width: 44, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(footprint.value + (footprint.isDNP ? "  (not fitted)" : "")).font(.callout).foregroundStyle(.primary)
                            Text(footprint.libID.split(separator: ":").last.map(String.init) ?? footprint.libID)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if parts.isEmpty {
                            Text("board only").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(!parts.isEmpty && !editor.selection.isDisjoint(with: parts) ? Color.accentColor.opacity(0.2) : nil)
            }
        }
    }
}


/// What the design rules check found: KiCad's, when asked for and the board has not changed since, else JSpice's
/// own, made again as the board changes
struct PCBDRCSection: View {
    @ObservedObject var board: BoardController
    @ObservedObject var editing: PCBEditing

    var body: some View {
        if let drc = board.drc {
            section(drc, title: "Design rules check")
        } else if let drc = editing.quickDRC {
            section(drc, title: "Design rules, as you edit")
        }
    }

    private func section(_ drc: KiCadFabrication.DRCReport, title: String) -> some View {
        Section(title) {
            if drc.isClean {
                Label("No problems", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else {
                if !drc.violations.isEmpty {
                    Label("\(drc.errors.count) errors, \(drc.violations.count - drc.errors.count) warnings", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(drc.errors.isEmpty ? Color.orange : Color.red)
                }
                if !drc.unconnected.isEmpty {
                    Label("\(drc.unconnected.count) connections not yet routed", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                ForEach(Array(drc.violations.prefix(40).enumerated()), id: \.offset) { _, violation in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(violation.description).font(.callout).foregroundStyle(violation.severity == "error" ? Color.red : Color.primary)
                        ForEach(Array(violation.items.prefix(2).enumerated()), id: \.offset) { _, item in
                            Text(item.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
            }
            if board.drc == nil {
                Text("Checked as you work: clearances, track widths, holes, the board's edges and connections. Check Design Rules runs KiCad's full check.")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The footprint tool's search of KiCad's libraries: the words typed in looked for in the footprints' ids, and the one
/// to place chosen of those found
struct PCBFootprintSearch: View {
    @ObservedObject var editing: PCBEditing
    @State private var query = ""

    var body: some View {
        TextField("Search Footprints", text: $query)
            .frame(width: 150)
            .onSubmit { editing.searchFootprints(query) }
            .onChange(of: query) { _, words in if words.count >= 2 { editing.searchFootprints(words) } }
            .help("Words of the footprint's library and name to look for, as R_0805, TestPoint or Logo")
        Picker("Footprint", selection: $editing.footprintToPlace) {
            if editing.footprintMatches.isEmpty { Text("None found").tag(String?.none) }
            ForEach(editing.footprintMatches, id: \.self) { id in Text(id).tag(Optional(id)) }
        }
        .labelsHidden()
        .frame(maxWidth: 260)
        .help("The footprint a click places")
    }
}

/// KiCad's Set Teardrops dialog, as far as JSpice makes teardrops: what gets them (vias, plated and surface pads, track
/// ends), and for round shapes, other shapes and track ends how long and wide they are, at most, and whether their
/// sides curve; Add makes them all again with these
struct PCBTeardropSheet: View {
    @ObservedObject var editing: PCBEditing
    @State var settings: TeardropSettings
    @Environment(\.dismiss) private var dismiss

    private static let targets = [(0, "Round pads and vias"), (1, "Other pads"), (2, "Track ends")]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Teardrops").font(.headline)
            HStack(spacing: 16) {
                Toggle("Vias", isOn: $settings.vias)
                Toggle("Plated pads", isOn: $settings.pthPads)
                Toggle("Surface pads", isOn: $settings.smdPads)
                Toggle("Track ends", isOn: $settings.trackToTrack)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    Text("Length").foregroundStyle(.secondary)
                    Text("Width").foregroundStyle(.secondary)
                    Text("Longest, mm").foregroundStyle(.secondary)
                    Text("Widest, mm").foregroundStyle(.secondary)
                    Text("")
                }
                ForEach(Self.targets, id: \.0) { target in
                    GridRow {
                        Text(target.1)
                        TextField("", value: ratio(target.0, \.bestLengthRatio), format: .percent.precision(.fractionLength(0...1)))
                            .frame(width: 64)
                        TextField("", value: ratio(target.0, \.bestWidthRatio), format: .percent.precision(.fractionLength(0...1)))
                            .frame(width: 64)
                        TextField("", value: millimetres(target.0, \.maxLength), format: .number.precision(.fractionLength(0...3)))
                            .frame(width: 64)
                        TextField("", value: millimetres(target.0, \.maxWidth), format: .number.precision(.fractionLength(0...3)))
                            .frame(width: 64)
                        Toggle("Curved", isOn: Binding(get: { settings[target.0].curvedEdges }, set: { settings[target.0].curvedEdges = $0 }))
                    }
                }
            }
            Text("Lengths and widths are parts of the pad's or via's size.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { editing.teardropSettings = nil; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Teardrops") { editing.addTeardrops(settings) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 560)
    }

    private func ratio(_ target: Int, _ key: WritableKeyPath<TeardropParameters, Double>) -> Binding<Double> {
        Binding(get: { settings[target][keyPath: key] }, set: { settings[target][keyPath: key] = $0 })
    }

    private func millimetres(_ target: Int, _ key: WritableKeyPath<TeardropParameters, Int>) -> Binding<Double> {
        Binding(get: { Double(settings[target][keyPath: key]) / 1e6 },
                set: { settings[target][keyPath: key] = Int(($0 * 1e6).rounded()) })
    }
}
