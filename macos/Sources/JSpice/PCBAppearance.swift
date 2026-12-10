// After KiCad 10.0.8: pcbnew/tools/pcb_selection_tool.cpp (Selectable and isOnVisibleFootprintSide: what the
// display's visibility leaves the pointer), pcbnew/pcb_painter.cpp (PCB_RENDER_SETTINGS::GetColor: highlighted
// nets, the high contrast mode's dimming, the nets' colours on copper), pcbnew/widgets/appearance_controls.cpp (the
// Appearance panel's rows, objects and presets, its Nets tab) and pcbnew/ratsnest/ratsnest_view_item.cpp (which nets'
// ratsnest is drawn, and in which colour).
// Copyright The KiCad Developers, see KiCad's AUTHORS.txt.
// GNU General Public License version 3 or later, as KiCad (see KICAD-NOTICE.md).

import SwiftUI
import AppKit
import KiCadLink
import KiCadKit
import KiCadRouter

/// The board's appearance as KiCad's Appearance panel sets it (APPEARANCE_CONTROLS, through KiCadKit's
/// KiCadAppearanceControls): which layers and objects are shown, their opacity, how inactive layers look, the layer
/// worked on, kept for each board in its project's local settings (the .kicad_prl) as KiCad keeps them, so that
/// KiCad's PCB editor and JSpice share them; and the nets highlighted (KiCad's Highlight Net, NetHighlight) and the
/// board's nets as KiCad's Net Inspector lists them (NetInspector), worked out again as the board changes.
@MainActor
final class PCBAppearance: ObservableObject {
    /// The panel's state: the appearance, the board's layers, the preset chosen
    @Published private(set) var controls = KiCadAppearanceControls(opening: KiCadBoardAppearance(), boardLayers: [0, 2])
    /// The board's layers in the Appearance panel's order: id, the board's name for it, tooltip
    @Published private(set) var layers: [(id: Int, name: String, tooltip: String)] = []
    /// The nets highlighted (BOARD::GetHighLightNetCodes), by name
    @Published private(set) var highlighted: Set<String> = []
    /// The board's nets as KiCad's Net Inspector lists them, once worked out
    @Published private(set) var inspector: NetInspector?
    /// The net inspector's own settings (filter, grouping, sorting), kept in the local settings too
    @Published var inspectorSettings = NetInspector.Settings() {
        didSet { if inspectorSettings != oldValue { save() } }
    }
    /// A box of the board (mm) the view is asked to show (a net picked in the net inspector)
    @Published var zoomRequest: KiCadBox?
    /// How many times it has been asked (each a new request, even of the same box)
    @Published private(set) var zoomCount = 0
    /// The highlight tool chosen: a click highlights the net there (KiCad's Highlight Net tool)
    @Published var highlightTool = false
    /// The board's nets as the Appearance panel's Nets tab has them (NetDisplay): their colours and the net classes',
    /// and which nets' ratsnest is hidden
    @Published private(set) var nets: NetDisplay?

    weak var controller: BoardController?
    /// The local settings file as read (the rest of it kept as it was), which the board's are written into
    private var original = KiCadLocalSettings()
    private var picker: NetHighlight?
    private var generation = 0
    private var saving: Task<Void, Never>?
    private var savingColors: Task<Void, Never>?
    /// The board file whose local settings were read
    private var readFor: URL??

    var board: KiCadBoardAppearance { controls.appearance }

    /// What the display shows and how, for drawing the board and picking from it
    var display: PCBDisplay {
        PCBDisplay(appearance: controls.appearance, enabled: controls.boardLayers, highlighted: highlighted, nets: nets)
    }

    // MARK: - Following the board

    /// The board was read again: its layers, its net picker and its nets' lengths made again from it; its local
    /// settings read where they have not been yet (as KiCad takes them as it opens a board)
    func boardChanged() {
        generation += 1
        let mine = generation
        Task {
            guard let controller, let (board, project) = await controller.boardForEditing() else { return }
            let enabled = KiCadLayers.enabled(board)
            let ids = Set(enabled.map(\.id))
            let opening = readFor != .some(controller.boardFile)
            if opening {
                readFor = .some(controller.boardFile)
                original = KiCadLocalSettings(text: await controller.localSettingsText())
                controls = KiCadAppearanceControls(opening: original.board, boardLayers: ids)
                inspectorSettings = NetInspector.Settings(localSettings: original.original)
            } else if ids != controls.boardLayers {
                controls = KiCadAppearanceControls(opening: controls.closed, boardLayers: ids)
            }
            let names = Dictionary(enabled.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            layers = KiCadLayers.appearanceOrder(enabled.map(\.id)).map { ($0.id, names[$0.id] ?? "", $0.tooltip) }
            syncEditingLayer()
            let local = original.board
            let (made, picked, shown) = await Task.detached { () -> (NetInspector, NetHighlight, NetDisplay) in
                (NetInspector(board: board, project: project), NetHighlight(board: board, project: project),
                 NetDisplay(board: board, project: project, appearance: local))
            }.value
            guard mine == generation else { return }
            inspector = made
            picker = picked
            // (the nets' colours and hidden ratsnest taken from the project's settings as the board is opened, as KiCad
            // takes them; kept, by the nets' names, as it changes)
            var display = shown
            if !opening, let old = nets { display.keep(old) }
            nets = display
        }
    }

    /// The board closed: its settings forgotten
    func close() {
        readFor = nil
        inspector = nil
        picker = nil
        nets = nil
        highlighted = []
    }

    // MARK: - Changing it

    func toggleLayer(_ id: Int) {
        controls.toggleLayer(id)
        save()
    }

    func setVisible(_ item: KiCadBoardAppearance.Item, _ on: Bool) {
        controls.setVisible(item, on)
        save()
    }

    /// An object's opacity slider (0 to 100)
    func setOpacity(_ item: KiCadBoardAppearance.Item, percent: Int) {
        controls.setOpacity(item, slider: percent)
        save()
    }

    func opacity(_ item: KiCadBoardAppearance.Item) -> Double {
        switch item {
        case .tracks: return board.trackOpacity
        case .vias: return board.viaOpacity
        case .pads: return board.padOpacity
        case .zones: return board.zoneOpacity
        case .bitmaps: return board.imageOpacity
        case .shapes: return board.shapeOpacity
        default: return 1
        }
    }

    func setHighContrast(_ mode: KiCadBoardAppearance.HighContrast) {
        controls.setHighContrast(mode)
        save()
    }

    /// The H key (PCB_CONTROL::HighContrastMode): inactive layers dimmed, or shown as they are again
    func toggleHighContrast() {
        setHighContrast(board.highContrast == .normal ? .dimmed : .normal)
    }

    /// The layer worked on (a click on a layer's name); a copper one is the routing tools' layer too
    func setActiveLayer(_ id: Int) {
        guard id != board.activeLayer else { return }
        controls.setActiveLayer(id)
        save()
        syncEditingLayer()
    }

    /// The routing tools' layer changed (their layer picker, Page Up and Down): the active layer too
    func editingLayerChanged(_ name: String) {
        guard let id = KiCadLayers.ids[name], id != board.activeLayer, controls.boardLayers.contains(id) else { return }
        controls.setActiveLayer(id)
        save()
    }

    private func syncEditingLayer() {
        guard KiCadLayers.isCopper(board.activeLayer), let name = KiCadLayers.names[board.activeLayer],
              let editing = controller?.editing, editing.layers.contains(name), editing.layer != name else { return }
        editing.layer = name
    }

    /// A built-in layer preset; whether it shows the board from underneath
    @discardableResult
    func apply(_ preset: KiCadBoardAppearance.Preset) -> Bool {
        controls.applyPreset(preset.name)
        save()
        syncEditingLayer()
        return controls.flipped
    }

    /// The local settings written to the board's .kicad_prl as KiCad writes them, a moment after the last change
    private func save() {
        saving?.cancel()
        var settings = original
        settings.board = controls.closed
        // (the hidden nets as saveProjectSettings takes them from the view's, the hidden classes as the panel keeps them)
        if let nets {
            settings.board.hiddenNets = nets.hiddenNetNames
            settings.board.hiddenNetclasses = nets.hiddenNetclassNames
        }
        inspectorSettings.write(into: &settings.original)
        let target = controller
        saving = Task { [weak target] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await target?.saveLocalSettings(settings)
        }
    }

    // MARK: - The Nets tab (KiCad's APPEARANCE_CONTROLS, through NetDisplay)

    /// The net colour mode (NET_COLOR_MODE): the nets' and classes' colours on all copper, the ratsnest only, or none
    var netColorMode: NetDisplay.ColorMode { NetDisplay.ColorMode(rawValue: board.netColorMode) ?? .ratsnest }

    func setNetColorMode(_ mode: NetDisplay.ColorMode) {
        controls.setNetColorMode(mode.rawValue)
        save()
    }

    /// A net's colour set with its swatch, or taken off (UNSPECIFIED)
    func setNetColor(_ code: Int, _ color: KiCadColor) {
        nets?.setNetColor(code, color)
        saveColors()
    }

    /// A net's eye clicked: its ratsnest shown or hidden
    func toggleNet(_ code: Int) {
        nets?.toggleNet(code)
        save()
    }

    /// Hide Net in Ratsnest or Show Net in Ratsnest, of a net by its name
    func hideNetInRatsnest(_ name: String, hide: Bool) {
        guard let code = nets?.netCodes[name], code > 0 else { return }
        nets?.hideNetInRatsnest(code, hide: hide)
        save()
    }

    func showAllNets() {
        nets?.showAllNets()
        save()
    }

    func hideOtherNets(_ code: Int) {
        nets?.hideOtherNets(code)
        save()
    }

    /// A net class's eye clicked: the ratsnest of its nets shown or hidden, the class kept hidden or not
    func showNetclass(_ name: String, _ show: Bool) {
        nets?.showNetclass(name, show)
        controls.setNetclassHidden(name, !show)
        save()
    }

    func showAllNetclasses() {
        nets?.showAllNetclasses()
        for row in nets?.classRows ?? [] { controls.setNetclassHidden(row.name, false) }
        save()
    }

    func hideOtherNetclasses(_ name: String) {
        nets?.hideOtherNetclasses(name)
        for row in nets?.classRows ?? [] { controls.setNetclassHidden(row.name, row.name != name) }
        save()
    }

    /// A net class's colour set with its swatch, or taken off (UNSPECIFIED)
    func setNetclassColor(_ name: String, _ color: KiCadColor) {
        nets?.setNetclassColor(name, color)
        saveColors()
    }

    /// The project's colours written as KiCad writes them as the board closes, a moment after the last change
    private func saveColors() {
        savingColors?.cancel()
        guard let colors = nets?.closedColors else { return }
        let target = controller
        savingColors = Task { [weak target] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            target?.setNetColors(colors)
        }
    }

    // MARK: - Highlighting nets

    /// KiCad's Highlight Net at a point (the ` key, or a click with the highlight tool): the net of what is there
    /// (pads, tracks, vias, copper drawings, else zones; else a line of the ratsnest) highlighted, or its highlight
    /// taken off if it was the one highlighted; nothing highlighted where nothing is. `scale`: the view's points to
    /// the millimetre (the pick's accuracy is five of them)
    func highlightNet(at p: KiCadPoint, scale: Double, picture: KiCadBoardPicture) {
        let point = IPoint(KiMath.round(p.x * 1e6), KiMath.round(p.y * 1e6))
        var name: String?
        if picker != nil {
            let guide = NetHighlight.Guide(appearance: board, accuracy: NetHighlight.Guide.accuracy(pointsPerMillimetre: scale))
            name = picker!.pick(at: point, guide: guide)?.name
        }
        if name == nil, board.isVisible(.ratsnest), let wire = picture.airwire(at: p, slop: 5 / scale) { name = wire.net }
        guard let name, !name.isEmpty else {
            clearHighlight()
            return
        }
        if highlighted == [name] { clearHighlight() } else { highlight(name) }
    }

    func highlight(_ name: String) {
        highlighted = [name]
        controller?.netHighlighted(name)
    }

    /// KiCad's Clear Net Highlighting (~)
    func clearHighlight() {
        guard !highlighted.isEmpty else { return }
        highlighted = []
        controller?.netHighlighted(nil)
    }

    /// A net picked in the net inspector: highlighted, and the view zoomed to its copper
    func show(_ net: NetInspector.Net, in picture: KiCadBoardPicture) {
        highlight(net.name)
        var points: [KiCadPoint] = []
        for t in picture.tracks where t.net == net.name { points += t.points }
        for v in picture.vias where v.net == net.name { points.append(v.center) }
        for p in picture.pads where p.net == net.name { points += p.outline }
        if let box = KiCadBox(points) {
            zoomRequest = box.inflated(max(1, max(box.width, box.height) * 0.15))
            zoomCount += 1
        }
    }
}

/// What the display shows and how (the board's appearance, its layers, the nets highlighted), for drawing the board
/// and finding what is under the pointer as KiCad's display does: a hidden layer's items, hidden objects and, in high
/// contrast's hide mode, everything off the active layer are neither drawn nor picked (as PCB_SELECTION_TOOL::
/// Selectable leaves them out); inactive layers dimmed; with a net highlighted, the rest darkened by half and the net
/// brightened by half (PCB_RENDER_SETTINGS::GetColor)
struct PCBDisplay {
    var appearance = KiCadBoardAppearance()
    /// The board's layers, by id (none: every one)
    var enabled: Set<Int> = []
    var highlighted: Set<String> = []
    /// The nets' colours and hidden ratsnest (the Nets tab's)
    var nets: NetDisplay?

    private var colorMode: NetDisplay.ColorMode { NetDisplay.ColorMode(rawValue: appearance.netColorMode) ?? .ratsnest }

    /// The colour a net's copper is drawn in instead of its layer's (PCB_RENDER_SETTINGS::GetColor: in the net colour
    /// mode All, the net's own colour, else its class's), if any
    func copperColor(_ net: String?) -> Color? {
        guard let net, let nets, let code = nets.netCodes[net], let c = nets.copperColor(code, mode: colorMode) else { return nil }
        return Color(red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }

    /// Whether a net's ratsnest is drawn (RATSNEST_VIEW_ITEM::ViewDraw: not a net hidden in the ratsnest)
    func showsRatsnest(_ net: String) -> Bool {
        guard let nets, let code = nets.netCodes[net] else { return true }
        return nets.showsRatsnest(code)
    }

    /// The colour a net's ratsnest is drawn in (ViewDraw: in the net colour modes but None, the net's colour, else its
    /// class's, else the theme's ratsnest colour; halved with nets highlighted, a highlighted net's brightened)
    func ratsnestColor(_ net: String) -> Color {
        let base = KiCadColor(KiCadColorTheme.ratsnest)
        let c = nets.flatMap { n in n.netCodes[net].map { code in
            n.ratsnestColor(code, mode: colorMode, base: base, highlighted: highlighted.contains(net), dimmed: !highlighted.isEmpty)
        } } ?? base
        return Color(red: c.r, green: c.g, blue: c.b, opacity: c.a)
    }

    /// BOARD::IsLayerVisible of a layer by its name
    func layerVisible(_ name: String) -> Bool {
        guard let id = KiCadLayers.ids[name] else { return true }
        return (enabled.isEmpty || enabled.contains(id)) && appearance.visibleLayers.contains(id)
    }

    func isVisible(_ item: KiCadBoardAppearance.Item) -> Bool { appearance.isVisible(item) }

    /// Whether a layer is the active one (the high contrast layer)
    func isActive(_ layer: String) -> Bool { KiCadLayers.ids[layer] == appearance.activeLayer }

    /// How much of a layer's colour shows: a fifth off the active layer with inactive layers dimmed
    /// (COLOR4D::Mix( background, m_hiContrastFactor )), the board's edges at least 0.3 of it
    func alpha(_ layer: String) -> Double {
        guard appearance.highContrast == .dimmed, !isActive(layer) else { return 1 }
        return layer == "Edge.Cuts" ? max(KiCadColorTheme.hiContrastFactor, 0.3) : KiCadColorTheme.hiContrastFactor
    }

    /// The board as the display shows it: what is shown of it, which is also all the pointer can pick
    func visible(_ picture: KiCadBoardPicture) -> KiCadBoardPicture {
        var p = picture
        let hide = appearance.highContrast == .hidden
        func shown(_ layer: String) -> Bool { layerVisible(layer) && (!hide || isActive(layer)) }
        let back = Set(picture.footprints.filter(\.isOnBack).map(\.uuid))
        func footprintShown(_ uuid: String) -> Bool {
            back.contains(uuid) ? isVisible(.footprintsBack) : isVisible(.footprintsFront)
        }
        p.tracks = isVisible(.tracks) && appearance.trackOpacity > 0 ? picture.tracks.filter { shown($0.layer) } : []
        p.vias = isVisible(.vias) && appearance.viaOpacity > 0
            ? picture.vias.filter { v in (v.layers.isEmpty ? picture.copperLayers : v.layers).contains(where: shown) } : []
        let bottom = picture.copperLayers.last ?? "B.Cu"
        p.pads = isVisible(.pads) && appearance.padOpacity > 0 ? picture.pads.filter { pad in
            // (the Render tab's footprint switches by the pad's own side, through the board on either, as KiCad
            // 10.0.8's Selectable has them for box selection too: isOnVisibleFootprintSide, after PAD::ViewGetLOD)
            let front = pad.sides.contains("F"), back = pad.sides.contains("B")
            guard (!front && !back) || (front && isVisible(.footprintsFront)) || (back && isVisible(.footprintsBack)) else {
                return false
            }
            if pad.sides == "FB" { return picture.copperLayers.contains(where: shown) }
            return (pad.sides.contains("F") && shown("F.Cu")) || (pad.sides.contains("B") && shown(bottom))
        } : []
        p.zones = isVisible(.zones) && appearance.zoneOpacity > 0 ? picture.zones.filter { shown($0.layer) } : []
        p.texts = picture.texts.filter { shown($0.layer) }
        p.silkscreen = picture.silkscreen.filter { shown($0.layer) }
        // (the board's edges never hidden by high contrast: they help working on another layer)
        p.outline = layerVisible("Edge.Cuts") ? picture.outline : []
        let references = isVisible(.footprintReferences) && isVisible(.footprintText)
        p.footprints = picture.footprints.filter { footprintShown($0.uuid) }.map { f in
            var f = f
            if !references || !shown(f.isOnBack ? "B.SilkS" : "F.SilkS") { f.label = nil }
            return f
        }
        // (the ratsnest of a net hidden in it neither drawn nor picked)
        p.airwires = isVisible(.ratsnest) ? picture.airwires.filter { showsRatsnest($0.net) } : []
        return p
    }

    /// The highlighted nets drawn over what is drawn: everything darkened by half first, then the nets' copper in its
    /// layers' colours brightened by half
    func drawHighlight(_ context: GraphicsContext, _ picture: KiCadBoardPicture, _ view: PCBTransform) {
        guard !highlighted.isEmpty else { return }
        let size = view.size
        context.fill(Path(CGRect(x: -size.width, y: -size.height, width: 3 * size.width, height: 3 * size.height)),
                     with: .color(.black.opacity(1 - KiCadColorTheme.highlightFactor)))
        func color(_ layer: String, _ opacity: Double) -> Color {
            let c = KiCadColorTheme.brightened(KiCadColorTheme.layer(KiCadLayers.ids[layer] ?? 0), KiCadColorTheme.highlightFactor)
            return Color(red: c.r, green: c.g, blue: c.b, opacity: opacity * alpha(layer))
        }
        let s = view.scale
        for layer in picture.copperLayers.reversed() {
            for zone in picture.zones where zone.layer == layer && !zone.isRuleArea && zone.net.map(highlighted.contains) == true {
                var fill = Path()
                for polygon in zone.fills { fill.addPath(view.path(polygon, closed: true)) }
                context.fill(fill, with: .color(color(layer, appearance.zoneOpacity)))
            }
            for track in picture.tracks where track.layer == layer && track.net.map(highlighted.contains) == true {
                context.stroke(view.path(track.points, closed: false), with: .color(color(layer, appearance.trackOpacity)),
                               style: StrokeStyle(lineWidth: max(0.5, track.width * s), lineCap: .round, lineJoin: .round))
            }
        }
        for pad in picture.pads where pad.net.map(highlighted.contains) == true {
            let layer = pad.sides == "B" ? (picture.copperLayers.last ?? "B.Cu") : "F.Cu"
            context.fill(view.path(pad.outline, closed: true), with: .color(color(layer, appearance.padOpacity)))
        }
        for via in picture.vias where via.net.map(highlighted.contains) == true {
            let c = view.point(via.center), r = via.size * s / 2
            let w = KiCadColorTheme.brightened(KiCadColorTheme.viaHoleWalls, KiCadColorTheme.highlightFactor)
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                         with: .color(Color(red: w.r, green: w.g, blue: w.b, opacity: appearance.viaOpacity)))
            let h = via.drill * s / 2
            context.fill(Path(ellipseIn: CGRect(x: c.x - h, y: c.y - h, width: 2 * h, height: 2 * h)), with: .color(PCBPainter.hole))
        }
        for wire in picture.airwires where highlighted.contains(wire.net) {
            var line = Path()
            line.move(to: view.point(wire.from))
            line.addLine(to: view.point(wire.to))
            context.stroke(line, with: .color(.white), lineWidth: 1.2)
        }
    }
}

/// Where the board view is to be scrolled to: the middle of the box the net inspector asked to be shown
struct PCBZoomAnchor: View {
    @ObservedObject var appearance: PCBAppearance
    let view: PCBTransform

    var body: some View {
        if let box = appearance.zoomRequest {
            let c = view.point(box.center)
            Color.clear.frame(width: 1, height: 1).offset(x: c.x, y: c.y).id("zoom")
        }
    }
}

/// The board view zoomed and scrolled to the box the net inspector asks to be shown
struct PCBZoomFollower: ViewModifier {
    @ObservedObject var appearance: PCBAppearance
    @Binding var scale: CGFloat?
    let size: CGSize
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content.onChange(of: appearance.zoomCount) { _, _ in
            guard let box = appearance.zoomRequest else { return }
            scale = min(80, max(1, min((size.width - 40) / max(box.width, 0.1), (size.height - 40) / max(box.height, 0.1))))
            // (once the board is drawn at that scale)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                proxy.scrollTo("zoom", anchor: .center)
            }
        }
    }
}

extension BoardController {
    /// The board's project's local settings file (beside the board, the project's name with .kicad_prl)
    var localSettingsFile: URL? { boardFile.map { $0.deletingPathExtension().appendingPathExtension("kicad_prl") } }

    /// The local settings' text as the file has it, if there is one
    func localSettingsText() async -> String? {
        guard let file = localSettingsFile else { return nil }
        return await Task.detached { try? String(contentsOf: file, encoding: .utf8) }.value
    }

    /// The local settings written as KiCad writes them (KiCad's editor, open on the board, writes its own as it closes)
    func saveLocalSettings(_ settings: KiCadLocalSettings) async {
        guard let file = localSettingsFile else { return }
        let text = settings.text(projectName: file.deletingPathExtension().lastPathComponent)
        await Task.detached {
            if (try? String(contentsOf: file, encoding: .utf8)) != text { try? text.write(to: file, atomically: true, encoding: .utf8) }
        }.value
    }

    /// A net highlighted here (or none): highlighted in KiCad's editor too, where it is open (cross-probing)
    func netHighlighted(_ net: String?) {
        guard isOpenInKiCad || isLive else { return }
        Task.detached { KiCadCrossProbe.highlight(net: net) }
    }
}

/// The Appearance panel beside the board (APPEARANCE_CONTROLS): its Layers tab (each layer's colour, eye and name; a
/// click on the name makes it the active layer), its Objects tab (each object's eye, and opacity where KiCad has
/// it), the inactive layers' mode, the built-in layer presets, and the highlight tool
struct PCBAppearancePanel: View {
    @ObservedObject var appearance: PCBAppearance
    /// The side the board is seen from, which the back presets turn to
    @Binding var sideName: String
    /// Its tab, chosen in the panel beside the board: layers (0), objects (1) or nets (2)
    let tab: Int

    /// A list as the Board tab's is, of rows that read alike: a colour, a name, and at the row's end its eye; under
    /// it what holds for the whole tab
    var body: some View {
        VStack(spacing: 0) {
            List {
                if tab == 0 { layerRows } else if tab == 1 { objectRows } else { netRows }
            }
            .listStyle(.sidebar)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if tab == 2 { netOptions }
                options
            }
            .padding(10)
        }
    }

    /// A row's eye: shown or hidden
    private func eye(_ visible: Bool, help: String, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            Image(systemName: visible ? "eye" : "eye.slash").frame(width: 20)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(visible ? .secondary : .tertiary)
        .help(help)
    }

    private func layerRow(_ layer: (id: Int, name: String, tooltip: String)) -> some View {
        let active = appearance.board.activeLayer == layer.id
        let visible = appearance.board.visibleLayers.contains(layer.id)
        let title = PCBNames.layer(id: layer.id, name: layer.name)
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Self.swiftUI(KiCadColorTheme.layer(layer.id)))
                .frame(width: 14, height: 14)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.separator, lineWidth: 0.5))
            Text(title)
                .fontWeight(active ? .semibold : .regular)
                .foregroundStyle(visible ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            eye(visible, help: visible ? "Hide \(title)" : "Show \(title)") { appearance.toggleLayer(layer.id) }
        }
        .contentShape(Rectangle())
        .onTapGesture { appearance.setActiveLayer(layer.id) }
        .listRowBackground(active ? Color.accentColor.opacity(0.2) : nil)
        .help(active ? "\(title): the layer worked on" : "\(title): click to work on it")
    }

    /// The Layers tab: the copper layers, then the others; a click on a layer makes it the one worked on
    @ViewBuilder private var layerRows: some View {
        Section("Copper") {
            ForEach(appearance.layers.filter { KiCadLayers.isCopper($0.id) }, id: \.id) { layerRow($0) }
        }
        Section("Other Layers") {
            ForEach(appearance.layers.filter { !KiCadLayers.isCopper($0.id) }, id: \.id) { layerRow($0) }
        }
    }

    /// The Objects tab's rows in their groups (KiCad's list of them, parted where it has a line)
    private static let objectGroups: [(title: String, rows: [(item: KiCadBoardAppearance.Item, title: String, eye: Bool, opacity: Bool)])] = {
        let titles = ["Board", "Footprints", "Guides and Checks"]
        var groups: [[(item: KiCadBoardAppearance.Item, title: String, eye: Bool, opacity: Bool)]] = [[]]
        for row in KiCadBoardAppearance.objectRows {
            if let item = row.item {
                groups[groups.count - 1].append((item: item, title: row.title, eye: row.eye, opacity: row.opacity))
            } else {
                groups.append([])
            }
        }
        return groups.enumerated().filter { !$0.element.isEmpty }
            .map { (title: titles.indices.contains($0.offset) ? titles[$0.offset] : "More", rows: $0.element) }
    }()

    /// The Objects tab: each object's eye, and how opaque it is where that can be set
    private var objectRows: some View {
        ForEach(Self.objectGroups, id: \.title) { group in
            Section(group.title) {
                ForEach(group.rows, id: \.title) { row in
                    let name = PCBNames.objects[row.title] ?? (title: row.title, help: "Show \(row.title.lowercased())")
                    let on = appearance.board.isVisible(row.item)
                    HStack(spacing: 8) {
                        if let c = KiCadColorTheme.item(row.item) {
                            RoundedRectangle(cornerRadius: 3).fill(Self.swiftUI(c)).frame(width: 14, height: 14)
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.separator, lineWidth: 0.5))
                        } else {
                            Color.clear.frame(width: 14, height: 14)
                        }
                        Text(name.title).foregroundStyle(!row.eye || on ? .primary : .secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        if row.opacity {
                            Slider(value: Binding(get: { appearance.opacity(row.item) * 100 },
                                                  set: { appearance.setOpacity(row.item, percent: Int($0.rounded())) }), in: 0...100)
                                .controlSize(.mini)
                                .frame(width: 70)
                                .help("How opaque")
                        }
                        if row.eye {
                            eye(on, help: on ? "Hide" : "Show") { appearance.setVisible(row.item, !on) }
                        } else {
                            Color.clear.frame(width: 20, height: 14)
                        }
                    }
                    .help(name.help)
                }
            }
        }
    }

    /// The Nets tab: the board's nets, each with its colour, its name and the eye of its unrouted connections; then
    /// its net classes the same (the default class with no colour of its own)
    @ViewBuilder private var netRows: some View {
        if let nets = appearance.nets {
            Section("Nets") {
                ForEach(nets.rows) { row in
                    HStack(spacing: 8) {
                        swatch(row.color, opacity: false) { appearance.setNetColor(row.code, $0) }
                        Text(row.name).foregroundStyle(row.visible ? .primary : .secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        eye(row.visible, help: row.visible ? "Hide \(row.name)'s unrouted connections" : "Show \(row.name)'s unrouted connections") {
                            appearance.toggleNet(row.code)
                        }
                    }
                    .contextMenu {
                        Button("Highlight \(row.name)") { appearance.highlight(row.name) }
                        Button("Clear Net Color") { appearance.setNetColor(row.code, .unspecified) }
                        Divider()
                        Button("Show All Nets") { appearance.showAllNets() }
                        Button("Hide All Other Nets") { appearance.hideOtherNets(row.code) }
                    }
                }
            }
            Section("Net Classes") {
                ForEach(nets.classRows) { row in
                    HStack(spacing: 8) {
                        if row.isDefault {
                            Color.clear.frame(width: 14, height: 14)
                        } else {
                            swatch(row.color, opacity: true) { appearance.setNetclassColor(row.name, $0) }
                        }
                        Text(row.name).foregroundStyle(row.visible ? .primary : .secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        eye(row.visible, help: "Show or hide the unrouted connections of the nets in \(row.name)") {
                            appearance.showNetclass(row.name, !row.visible)
                        }
                    }
                    .contextMenu {
                        if !row.isDefault {
                            Button("Clear Net Class Color") { appearance.setNetclassColor(row.name, .unspecified) }
                            Divider()
                        }
                        Button("Show All Net Classes") { appearance.showAllNetclasses() }
                        Button("Hide All Other Net Classes") { appearance.hideOtherNetclasses(row.name) }
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
    }

    /// A colour's swatch, as a layer's is; a net with no colour of its own has an empty, dashed one. A click opens the
    /// system's colour panel to choose one, with opacity or not
    private func swatch(_ color: KiCadColor, opacity: Bool, set: @escaping (KiCadColor) -> Void) -> some View {
        let none = color.isUnspecified
        return Button {
            let now = none ? nil : NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: color.a)
            PCBColorPanel.shared.choose(now, opacity: opacity) { new in
                guard let c = new.usingColorSpace(.sRGB) else { return }
                set(KiCadColor(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent),
                               a: opacity ? Double(c.alphaComponent) : 1))
            }
        } label: {
            RoundedRectangle(cornerRadius: 3)
                .fill(none ? Color.clear : Color(red: color.r, green: color.g, blue: color.b, opacity: max(color.a, 0.2)))
                .frame(width: 14, height: 14)
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(none ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.separator),
                                  style: StrokeStyle(lineWidth: none ? 1 : 0.5, dash: none ? [2, 2] : [])))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(none ? "No color of its own: click to choose one" : "Click to change its color")
    }

    /// The Nets tab's display option: where the nets' colours are shown
    private var netOptions: some View {
        LabeledContent("Net Colors") {
            Picker("Net Colors", selection: Binding(get: { appearance.netColorMode }, set: { appearance.setNetColorMode($0) })) {
                Text("All").tag(NetDisplay.ColorMode.all)
                Text("Unrouted").tag(NetDisplay.ColorMode.ratsnest)
                Text("Off").tag(NetDisplay.ColorMode.off)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .help("Where the nets' and net classes' colors are shown: on all their copper, on their unrouted connections only, or nowhere")
    }

    /// What holds whatever the tab: how the layers not worked on are shown, the sets of layers to show at once, and
    /// the highlighter
    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Other Layers") {
                Picker("Other Layers", selection: Binding(get: { appearance.board.highContrast },
                                                          set: { appearance.setHighContrast($0) })) {
                    Text("Normal").tag(KiCadBoardAppearance.HighContrast.normal)
                    Text("Dim").tag(KiCadBoardAppearance.HighContrast.dimmed)
                    Text("Hide").tag(KiCadBoardAppearance.HighContrast.hidden)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .help("The layers other than the one worked on: shown as they are, dimmed, or hidden. H dims them, or shows them as they are again.")
            HStack {
                Menu {
                    ForEach(KiCadBoardAppearance.presets, id: \.name) { preset in
                        Button(PCBNames.preset(preset.name)) {
                            sideName = (appearance.apply(preset) ? PCBSide.back : PCBSide.front).rawValue
                        }
                    }
                } label: {
                    Text(appearance.controls.preset.map(PCBNames.preset) ?? "Show Layers")
                }
                .help("Sets of layers to show at once: all, the copper, one side's (the bottom's seen from underneath), a side's assembly view")
                Toggle(isOn: $appearance.highlightTool) { Image(systemName: "highlighter") }
                    .toggleStyle(.button)
                    .help("Highlight a net: click something to highlight its net, click it again or click nothing to stop (or ` over it, ~ to clear)")
            }
        }
        .font(.callout)
    }

    static func swiftUI(_ c: KiCadColorTheme.RGBA) -> Color { Color(red: c.r, green: c.g, blue: c.b, opacity: max(c.a, 0.2)) }
}

/// The system's colour panel for a swatch: the swatch clicked last is the one its colour goes to
@MainActor final class PCBColorPanel: NSObject {
    static let shared = PCBColorPanel()
    private var set: ((NSColor) -> Void)?

    func choose(_ color: NSColor?, opacity: Bool, set: @escaping (NSColor) -> Void) {
        let panel = NSColorPanel.shared
        // (showing the swatch's colour in the panel is not a choice of it)
        self.set = nil
        panel.showsAlpha = opacity
        if let color { panel.color = color }
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        self.set = set
        panel.orderFront(nil)
    }

    @objc private func changed(_ sender: NSColorPanel) { set?(sender.color) }
}
