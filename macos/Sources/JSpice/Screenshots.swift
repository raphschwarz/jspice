import AppKit
import SwiftUI
import CircuitKit
import KiCadKit
import KiCadRouter

/// `JSpice --screenshots <directory>` opens example circuits in real windows, lets them simulate, saves a PNG of each
/// window and quits. Used by CI to check the interface without a person at the screen.
@MainActor
enum ScreenshotRunner {
    private static var delegate: Delegate?

    struct Shot {
        let name: String
        let example: String?
        let dark: Bool
        let seconds: Double
        var select: ElementKind?
        var closeSwitches = false
        /// Redraw the example with Tidy Up first
        var tidy = false
        /// A part being placed (shows the tool HUD)
        var tool: ElementKind?
        /// The quick-add palette open
        var quickAdd = false
        /// The part to show the frequency response of, in place of the example's scopes
        var response: String?
        /// The circuit as built on a board, in place of the schematic
        var board: BoardKind = .schematic
        /// A circuit and its KiCad board, saved as name.jspice and name.kicad_pcb (relative to the working directory),
        /// in place of the example, for the PCB view
        var pcb: String?
        /// Tracks routed on the board in the PCB view first
        var route: Routing?
        /// The tab of the panel beside the board: Board (0), Layers (1), Objects (2), Nets (3)
        var panel = 0
        /// The hand assembly on, its first value lit
        var assembly = false
        /// The net inspector open under the board
        var netInspector = false
    }

    enum Routing {
        /// A track being routed, half way
        case one
        /// The board's connections routed, one by one
        case all
    }

    static let shots: [Shot] = [
        Shot(name: "1-led-light", example: "led", dark: false, seconds: 1, select: .led),
        Shot(name: "2-rc-light", example: "rc", dark: false, seconds: 2.5, select: .capacitor, closeSwitches: true),
        Shot(name: "3-lowpass-dark", example: "lowpass", dark: true, seconds: 3),
        Shot(name: "4-cmos-dark", example: "cmos", dark: true, seconds: 1, select: .nmos),
        Shot(name: "5-memristor-light", example: "memristor", dark: false, seconds: 4, select: .memristor),
        Shot(name: "6-lc-dark", example: "lc", dark: true, seconds: 2, closeSwitches: true),
        Shot(name: "7-new-light", example: nil, dark: false, seconds: 0.5),
        Shot(name: "9-blinker-dark", example: "blinker", dark: true, seconds: 3, select: .npn),
        Shot(name: "10-opamp-light", example: "opamp", dark: false, seconds: 2, select: .opAmp),
        Shot(name: "11-dimmer-light", example: "dimmer", dark: false, seconds: 1.5, select: .potentiometer),
        Shot(name: "12-zener-dark", example: "zener", dark: true, seconds: 2),
        Shot(name: "13-lfo-dark", example: "lfo", dark: true, seconds: 3, select: .opAmp),
        Shot(name: "14-vca-light", example: "vca", dark: false, seconds: 3, select: .ota),
        Shot(name: "15-555-light", example: "555", dark: false, seconds: 3, select: .timer555),
        Shot(name: "16-sample-hold-dark", example: "sh", dark: true, seconds: 3, select: .analogSwitch),
        Shot(name: "17-schmitt-light", example: "schmitt", dark: false, seconds: 2, select: .schmittInverter),
        Shot(name: "18-netlist-light", example: "netlist", dark: false, seconds: 1),
        Shot(name: "20-tidy-lfo-dark", example: "lfo", dark: true, seconds: 2, tidy: true),
        Shot(name: "21-tidy-555-light", example: "555", dark: false, seconds: 2, tidy: true),
        Shot(name: "22-tidy-vca-light", example: "vca", dark: false, seconds: 2, tidy: true),
        Shot(name: "23-tremolo-dark", example: "tremolo", dark: true, seconds: 1.5, select: .speaker),
        Shot(name: "24-beeper-light", example: "beeper", dark: false, seconds: 1, select: .timer555),
        Shot(name: "25-synth-light", example: "synth", dark: false, seconds: 1, select: .ota),
        Shot(name: "26-vco-dark", example: "vco", dark: true, seconds: 1, select: .pnp),
        Shot(name: "27-filter-light", example: "vcf", dark: false, seconds: 1, select: .potentiometer),
        Shot(name: "28-voice-dark", example: "voice", dark: true, seconds: 1, select: .keyboardGate),
        Shot(name: "29-acid-light", example: "acid", dark: false, seconds: 1, select: .keyboardPitch),
        Shot(name: "30-panel-dark", example: "tone", dark: true, seconds: 1.5),
        Shot(name: "31-chorus-light", example: "chorus", dark: false, seconds: 0.5, select: .delayLine),
        Shot(name: "32-fuzz-dark", example: "fuzz", dark: true, seconds: 0.5, select: .npn),
        Shot(name: "33-lpg-light", example: "lpg", dark: false, seconds: 0.6, select: .vactrol),
        Shot(name: "34-ringmod-dark", example: "ringmod", dark: true, seconds: 0.3, select: .multiplier),
        Shot(name: "35-quickadd-light", example: "overdrive", dark: false, seconds: 0.5, quickAdd: true),
        Shot(name: "36-tool-dark", example: "opamp", dark: true, seconds: 0.5, tool: .resistor),
        Shot(name: "37-chipvoice-dark", example: "chipvoice", dark: true, seconds: 1, select: .vcf),
        Shot(name: "38-random-light", example: "random", dark: false, seconds: 1.5, select: .sampleHold),
        Shot(name: "39-pwm-dark", example: "pwm", dark: true, seconds: 1, select: .comparator),
        Shot(name: "40-arduino-knob-light", example: "arduino-knob", dark: false, seconds: 1, select: .atmega328p),
        Shot(name: "41-arduino-melody-dark", example: "arduino-melody", dark: true, seconds: 1, select: .atmega328p),
        Shot(name: "42-mega-bargraph-light", example: "arduino-mega-bargraph", dark: false, seconds: 0.5, select: .atmega2560),
        Shot(name: "43-attiny85-dimmer-dark", example: "attiny85-dimmer", dark: true, seconds: 0.5, select: .attiny85),
        Shot(name: "44-pico-knob-light", example: "pico-knob", dark: false, seconds: 2.5, select: .rp2040),
        Shot(name: "45-cmos-sequencer-dark", example: "cmos-sequencer", dark: true, seconds: 2, select: .analogMux),
        Shot(name: "46-baby10-light", example: "baby10", dark: false, seconds: 1.5, select: .decadeCounter),
        Shot(name: "47-cmos-drone-dark", example: "cmos-drone", dark: true, seconds: 1, select: .logicGate),
        Shot(name: "48-pll-octave-light", example: "pll-octave", dark: false, seconds: 2, select: .pll),
        Shot(name: "49-cmos-fuzz-dark", example: "cmos-fuzz", dark: true, seconds: 1, select: .unbufferedInverter),
        Shot(name: "50-pt2399-echo-light", example: "pt2399-echo", dark: false, seconds: 2, select: .digitalDelay),
        Shot(name: "51-arduino-dac-dark", example: "arduino-dac", dark: true, seconds: 1.5, select: .dac),
        Shot(name: "52-response-netlist-light", example: "netlist", dark: false, seconds: 1, response: "U1"),
        Shot(name: "53-response-filter-dark", example: "vcf", dark: true, seconds: 1, select: .potentiometer, response: "SPK1"),
        Shot(name: "54-response-fuzz-light", example: "fuzz", dark: false, seconds: 1, response: "SPK1"),
        Shot(name: "55-blocks-dark", example: "blocks", dark: true, seconds: 1.5, select: .block),
        Shot(name: "56-breadboard-fuzz-light", example: "fuzz", dark: false, seconds: 3, board: .breadboard),
        Shot(name: "57-breadboard-vcf-dark", example: "vcf", dark: true, seconds: 3, board: .breadboard),
        Shot(name: "58-stripboard-fuzz-light", example: "fuzz", dark: false, seconds: 3, board: .stripboard),
        Shot(name: "59-stripboard-netlist-dark", example: "netlist", dark: true, seconds: 3, board: .stripboard),
        Shot(name: "60-perfboard-fuzz-light", example: "fuzz", dark: false, seconds: 3, board: .perfboard),
        Shot(name: "61-pcb-blinker-dark", example: nil, dark: true, seconds: 1.5, select: .npn, board: .pcb, pcb: "docs/pcb/blinker"),
        Shot(name: "62-pcb-blinker-light", example: nil, dark: false, seconds: 1.5, select: .capacitor, board: .pcb, pcb: "docs/pcb/blinker"),
        Shot(name: "63-pcb-routing-dark", example: nil, dark: true, seconds: 1, board: .pcb, pcb: "docs/pcb/blinker", route: .one),
        Shot(name: "64-pcb-routed-light", example: nil, dark: false, seconds: 1, board: .pcb, pcb: "docs/pcb/blinker", route: .all),
        Shot(name: "67-pcb-layers-dark", example: nil, dark: true, seconds: 1.5, board: .pcb, pcb: "docs/pcb/blinker", panel: 1),
        Shot(name: "68-pcb-objects-light", example: nil, dark: false, seconds: 1.5, board: .pcb, pcb: "docs/pcb/blinker", panel: 2),
        Shot(name: "69-pcb-nets-dark", example: nil, dark: true, seconds: 1.5, board: .pcb, pcb: "docs/pcb/blinker", panel: 3),
        Shot(name: "70-pcb-assembly-light", example: nil, dark: false, seconds: 1.5, board: .pcb, pcb: "docs/pcb/blinker", assembly: true),
        Shot(name: "86-pcb-net-inspector-light", example: nil, dark: false, seconds: 1.5, board: .pcb, pcb: "docs/pcb/blinker", netInspector: true),
    ]

    static func run(outputDirectory: String, selfTest: Bool, drawings: Bool = false) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = Delegate(output: URL(fileURLWithPath: outputDirectory, isDirectory: true), selfTest: selfTest, drawings: drawings)
        self.delegate = delegate
        app.delegate = delegate
        app.run()
    }

    private final class Delegate: NSObject, NSApplicationDelegate {
        let output: URL
        let selfTest: Bool
        let drawings: Bool

        init(output: URL, selfTest: Bool, drawings: Bool) {
            self.output = output
            self.selfTest = selfTest
            self.drawings = drawings
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            Task { @MainActor in
                if selfTest {
                    let passed = await InteractionTest.run(screenshots: output)
                    exit(passed ? 0 : 1)
                }
                if drawings {
                    await ScreenshotRunner.drawings(to: output)
                    NSApp.terminate(nil)
                    return
                }
                await ScreenshotRunner.capture(to: output)
                NSApp.terminate(nil)
            }
        }
    }

    /// The examples drawn for schematic capture to read back (`JSpice --render-drawings <directory>`)
    static let drawingExamples = ["divider", "lowpass", "rc", "opamp", "blinker", "555", "dimmer", "tone", "fuzz",
                                  "overdrive", "lfo", "vcf"]

    /// Each of `drawingExamples` as its schematic alone, as a PNG and a PDF named for the example: drawings of known
    /// circuits for `jspice-mcp --capture-eval` to score schematic capture on
    static func drawings(to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .aqua)
        for id in drawingExamples {
            guard var circuit = Examples.example(id)?.circuit else { continue }
            circuit.scopes = []
            let document = CircuitDocument(circuit: circuit)
            let editor = EditorState(document: document)
            editor.showCurrent = false
            editor.showValues = true
            editor.showPanel = false
            editor.showInspector = false
            let controller = NSHostingController(rootView: EditorView(document: document, editor: editor))
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .resizable]
            window.setContentSize(NSSize(width: 1600, height: 1000))
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            try? await Task.sleep(nanoseconds: 800_000_000)
            editor.requestFit()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if let canvas = editor.canvas {
                try? canvas.dataWithPDF(inside: canvas.bounds).write(to: directory.appendingPathComponent("\(id).pdf"))
                if let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
                    canvas.cacheDisplay(in: canvas.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("\(id).png"))
                }
            }
            window.orderOut(nil)
            window.close()
        }
    }

    /// A Sallen-Key low-pass filter as an AI agent would describe it, laid out from its netlist
    private static func netlistDemo() -> Circuit {
        let parts = [
            NetlistPart(kind: .acVoltage, name: "VIN", params: ["amplitude": 1, "frequency": 200], connections: ["plus": "in", "minus": "GND"]),
            NetlistPart(kind: .resistor, name: "R1", params: ["resistance": 10_000], connections: ["a": "in", "b": "mid"]),
            NetlistPart(kind: .resistor, name: "R2", params: ["resistance": 10_000], connections: ["a": "mid", "b": "plus"]),
            NetlistPart(kind: .capacitor, name: "C1", params: ["capacitance": 22e-9], connections: ["a": "mid", "b": "out"]),
            NetlistPart(kind: .capacitor, name: "C2", params: ["capacitance": 10e-9], connections: ["a": "plus", "b": "GND"]),
            NetlistPart(kind: .opAmp, name: "U1", params: Examples.model(.opAmp, "TL072"),
                        connections: ["plus": "plus", "minus": "out", "out": "out"]),
        ]
        return (try? SchematicLayout.layout(parts)) ?? Circuit()
    }

    /// Tracks routed in the PCB view as a person would route them: from one end of a connection still to make, to its
    /// other end, clicked there (double-clicked, if the click did not finish it)
    static func route(_ board: BoardController, _ routing: Routing) async {
        let editing = board.editing
        editing.tool = .route
        await editing.prepareNow()
        var tried = Set<KiCadConnectivity.Airwire>()
        while let wire = board.picture?.airwires.first(where: { !tried.contains($0) }), tried.count < 16 {
            tried.insert(wire)
            await editing.clickNow(at: wire.from)
            guard editing.isRouting else { continue }
            let mid = KiCadPoint((wire.from.x + wire.to.x) / 2 + 1.5, (wire.from.y + wire.to.y) / 2 - 1)
            await editing.moveNow(to: mid)
            if routing == .one {
                await editing.moveNow(to: KiCadPoint((mid.x + wire.to.x) / 2, (mid.y + wire.to.y) / 2))
                return
            }
            await editing.moveNow(to: wire.to)
            await editing.clickNow(at: wire.to)
            if editing.isRouting { await editing.clickNow(at: wire.to, double: true) }
            // (a track that cannot get there stopped, what is fixed of it kept, before the next is started)
            if editing.isRouting { await editing.stopNow() }
            await editing.settled()
        }
        editing.tool = .select
    }

    private static func capture(to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for shot in shots {
            NSApp.appearance = NSAppearance(named: shot.dark ? .darkAqua : .aqua)
            let example = shot.example.flatMap { Examples.example($0) }
            var circuit = example?.circuit ?? (shot.example == "netlist" ? netlistDemo() : Circuit())
            var board: KiCadBoard?
            if let pcb = shot.pcb {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: pcb + ".jspice")),
                      let saved = try? JSONDecoder().decode(Circuit.self, from: data),
                      let read = try? KiCadBoard.read(URL(fileURLWithPath: pcb + ".kicad_pcb")) else { continue }
                circuit = saved
                board = read
            }
            if shot.tidy, let tidied = try? SchematicLayout.tidy(circuit) { circuit = tidied }
            if let name = shot.response, let element = circuit.elements.first(where: { $0.name == name }) {
                circuit.scopes = [ScopeSpec(elementID: element.id, quantity: .voltage, plot: .frequencyResponse)]
            }
            if shot.closeSwitches {
                for i in circuit.elements.indices where circuit.elements[i].kind == .toggleSwitch {
                    circuit.elements[i].closed = true
                }
            }
            let document = CircuitDocument(circuit: circuit)
            let editor = EditorState(document: document)
            if let kind = shot.select, let element = circuit.elements.first(where: { $0.kind == kind }) {
                editor.selection = [element.id]
            }
            editor.tool = shot.tool
            editor.board = shot.board
            // (the panel beside the board on the tab asked for; the hand assembly on or off)
            UserDefaults.standard.set(shot.panel, forKey: "pcbPanelTab")
            UserDefaults.standard.set(shot.netInspector, forKey: "pcbNetInspector")
            editor.pcb.assembly.active = shot.assembly
            if let board, let pcb = shot.pcb {
                // (to route: the board without its tracks and vias)
                if shot.route != nil { for item in board.copperItems { board.root.remove(item) } }
                let project = (try? Data(contentsOf: URL(fileURLWithPath: pcb + ".kicad_pro")))
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                editor.pcb.show(board, name: URL(fileURLWithPath: pcb).lastPathComponent + ".kicad_pcb", project: project)
            }

            let controller = NSHostingController(rootView: EditorView(document: document, editor: editor))
            controller.sceneBridgingOptions = [.toolbars, .title]
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.title = example?.title ?? shot.pcb.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Untitled"
            window.setContentSize(NSSize(width: 1440, height: 900))
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            if shot.quickAdd {
                try? await Task.sleep(nanoseconds: 300_000_000)
                editor.showQuickAdd = true
            }
            if let routing = shot.route {
                try? await Task.sleep(nanoseconds: 800_000_000)
                await route(editor.pcb, routing)
            }

            // let it lay out and simulate in real time
            try? await Task.sleep(nanoseconds: UInt64((shot.seconds + 1) * 1_000_000_000))
            InteractionTest.capture(window, to: directory.appendingPathComponent("\(shot.name).png"))
            window.orderOut(nil)
            window.close()
        }
        UserDefaults.standard.removeObject(forKey: "pcbPanelTab")
        UserDefaults.standard.removeObject(forKey: "pcbNetInspector")
        await dialogs(to: directory)
    }

    /// A window on the blinker's board in the PCB view, or on its schematic, for a sheet to open on
    private static func dialogWindow(board shown: BoardKind) -> (window: NSWindow, editor: EditorState)? {
        let pcb = "docs/pcb/blinker"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: pcb + ".jspice")),
              let circuit = try? JSONDecoder().decode(Circuit.self, from: data),
              let board = try? KiCadBoard.read(URL(fileURLWithPath: pcb + ".kicad_pcb")) else { return nil }
        let document = CircuitDocument(circuit: circuit)
        let editor = EditorState(document: document)
        editor.board = shown
        let project = (try? Data(contentsOf: URL(fileURLWithPath: pcb + ".kicad_pro")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        editor.pcb.show(board, name: "blinker.kicad_pcb", project: project)
        let controller = NSHostingController(rootView: EditorView(document: document, editor: editor))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "blinker"
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return (window, editor)
    }

    /// The app's sheets, each opened as its command opens it and photographed alone (the window under it is in the
    /// other screenshots), and the Settings window: what a person meets one step behind the views
    private static func dialogs(to directory: URL) async {
        typealias Open = @MainActor (EditorState) async -> Void
        let onBoard: [(name: String, dark: Bool, open: Open)] = [
            ("71-sheet-panelize-light", false, { $0.pcb.panelSheet = true }),
            ("72-sheet-parts-prices-dark", true, { $0.pcb.sourcingSheet = true }),
            ("73-sheet-board-house-limits-light", false, { $0.pcb.limitsSheet = .jlcpcb }),
            ("74-sheet-stackup-dark", true, { $0.pcb.editing.openStackup() }),
            ("75-sheet-footprint-properties-light", false, { editor in
                guard let footprint = editor.pcb.picture?.footprints.first?.uuid else { return }
                editor.pcb.editing.editProperties(footprints: [footprint], atPointer: false)
            }),
            ("76-sheet-pad-properties-dark", true, { editor in
                guard let pad = editor.pcb.picture?.pads.first else { return }
                editor.pcb.editing.pointerMoved(pad.center)
                editor.pcb.editing.editProperties(footprints: [])
            }),
            ("77-sheet-teardrops-light", false, { $0.pcb.editing.editTeardrops() }),
            ("78-sheet-array-dark", true, { editor in
                guard let footprint = editor.pcb.picture?.footprints.first?.uuid else { return }
                editor.pcb.editing.openArray(footprints: [footprint])
            }),
            ("79-sheet-rules-light", false, { $0.pcb.editing.openRulesEditor() }),
        ]
        let onSchematic: [(name: String, dark: Bool, open: Open)] = [
            ("80-sheet-title-block-dark", true, { $0.schematicSheet = .titleBlock }),
            ("81-sheet-check-schematic-light", false, { $0.checkSchematic() }),
            ("82-sheet-shortcuts-dark", true, { $0.showShortcuts = true }),
            ("83-sheet-new-part-light", false, { $0.showNewPart = true }),
        ]
        for (shown, list) in [(BoardKind.pcb, onBoard), (BoardKind.schematic, onSchematic)] {
            for dialog in list {
                NSApp.appearance = NSAppearance(named: dialog.dark ? .darkAqua : .aqua)
                guard let (window, editor) = dialogWindow(board: shown) else { return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await dialog.open(editor)
                // (a sheet that waits for the board's engine: up to six seconds for it to come down)
                for _ in 0..<12 where window.attachedSheet == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if let sheet = window.attachedSheet {
                    InteractionTest.capture(sheet, to: directory.appendingPathComponent("\(dialog.name).png"))
                    window.endSheet(sheet)
                } else {
                    print("no sheet opened for \(dialog.name)")
                }
                window.orderOut(nil)
                window.close()
            }
        }
        // the sheet opened from a net class's row, and the Settings window: each in a window of its own
        if let (window, editor) = dialogWindow(board: .pcb) {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let netClass = editor.pcb.netClasses.first ?? KiCadProject.NetClass(name: "Default", trackWidth: 0.2, clearance: 0.2)
            var views = [("84-sheet-impedance-dark", true, AnyView(PCBImpedanceSheet(board: editor.pcb, netClass: netClass))),
                         ("85-settings-light", false, AnyView(SettingsView()))]
            // the footprint editor, on the board's first footprint
            if let footprint = editor.pcb.picture?.footprints.first?.uuid,
               let model = await editor.pcb.editing.footprintEditor(for: footprint) {
                views.append(("87-footprint-editor-dark", true, AnyView(PCBFootprintEditorSheet(model: model))))
            }
            // the properties sheets' second pages, each with the values its command reads, and a copper zone's sheet
            // (the board has no zone: one as the zone tool would start it)
            let editing = editor.pcb.editing
            func read(_ open: () -> Void) async -> PCBPropertiesSheet? {
                open()
                for _ in 0..<12 where editing.propertiesSheet == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                defer { editing.propertiesSheet = nil }
                return editing.propertiesSheet
            }
            if let footprint = editor.pcb.picture?.footprints.first?.uuid,
               case .footprint(let uuid, let p)? = await read({ editing.editProperties(footprints: [footprint], atPointer: false) }) {
                views.append(("89-sheet-footprint-clearances-light", false,
                              AnyView(PCBFootprintPropertiesSheet(editing: editing, uuid: uuid, p: p, page: 1))))
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            if let pad = editor.pcb.picture?.pads.first,
               case .pad(let uuid, let p)? = await read({
                   editing.pointerMoved(pad.center)
                   editing.editProperties(footprints: [])
               }) {
                views.append(("90-sheet-pad-clearances-dark", true, AnyView(PCBPadPropertiesSheet(editing: editing, uuid: uuid, p: p, page: 1))))
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            var zone = ZoneProperties()
            zone.net = editing.nets.first
            views.append(("91-sheet-zone-properties-light", false, AnyView(PCBZonePropertiesSheet(editing: editing, uuid: "", p: zone))))
            for (name, dark, view) in views {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let own = NSWindow(contentViewController: NSHostingController(rootView: view))
                own.styleMask = [.titled, .closable]
                own.title = name.hasPrefix("85") ? "Settings" : ""
                own.center()
                own.makeKeyAndOrderFront(nil)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                InteractionTest.capture(own, to: directory.appendingPathComponent("\(name).png"))
                own.orderOut(nil)
                own.close()
            }
            // the Board tab whole, its sections that are put away opened: in a window without a frame, which may be
            // taller than the screen
            let defaults = UserDefaults.standard
            let sections = ["pcbPanelNetClasses", "pcbPanelSetup"]
            let kept = sections.map { defaults.object(forKey: $0) }
            for key in sections { defaults.set(true, forKey: key) }
            NSApp.appearance = NSAppearance(named: .aqua)
            let tab = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 1500), styleMask: [.borderless], backing: .buffered, defer: false)
            tab.isReleasedWhenClosed = false
            tab.contentViewController = NSHostingController(rootView: PCBSidePanel(editor: editor, board: editor.pcb).frame(width: 320, height: 1500))
            if let screen = NSScreen.main { tab.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX, y: screen.visibleFrame.maxY)) }
            tab.orderFront(nil)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            InteractionTest.capture(tab, to: directory.appendingPathComponent("92-pcb-board-tab-whole-light.png"))
            tab.orderOut(nil)
            tab.close()
            for (key, value) in zip(sections, kept) { defaults.set(value, forKey: key) }
            // the 3D view, which opens a window of its own
            NSApp.appearance = NSAppearance(named: .aqua)
            let before = Set(NSApp.windows.map(\.windowNumber))
            func opened() -> NSWindow? { NSApp.windows.first { !before.contains($0.windowNumber) && $0.isVisible } }
            editor.pcb.editing.open3DView(boardFile: nil, title: "blinker")
            for _ in 0..<16 where opened() == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
            if let view3D = opened() {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                InteractionTest.capture(view3D, to: directory.appendingPathComponent("88-3d-view-light.png"))
                view3D.close()
            } else {
                print("no 3D view opened")
            }
            window.orderOut(nil)
            window.close()
        }
    }

}

/// `JSpice --render-icon <directory>` writes the app icon as an .iconset folder for `iconutil`.
enum IconRenderer {
    static func writeIconSet(to path: String) {
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sizes: [(String, Int)] = [
            ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
            ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
            ("icon_512x512", 512), ("icon_512x512@2x", 1024),
        ]
        for (name, size) in sizes {
            if let data = render(size: size) {
                try? data.write(to: directory.appendingPathComponent("\(name).png"))
            }
        }
    }

    static func render(size: Int) -> Data? {
        let s = CGFloat(size)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // macOS icon grid: an 824/1024 rounded square, centred
        let inset = s * 100 / 1024
        let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let shape = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(gray: 0, alpha: 0.35))
        ctx.addPath(shape)
        ctx.setFillColor(CGColor(srgbRed: 0.05, green: 0.1, blue: 0.25, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        if let gradient = CGGradient(colorsSpace: space,
                                     colors: [CGColor(srgbRed: 0.16, green: 0.45, blue: 0.95, alpha: 1),
                                              CGColor(srgbRed: 0.07, green: 0.13, blue: 0.42, alpha: 1)] as CFArray,
                                     locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
        }
        // grid dots
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.12))
        let spacing = tile.width / 10
        let dot = max(0.6, s * 0.006)
        for i in 1..<10 {
            for j in 1..<10 {
                ctx.fillEllipse(in: CGRect(x: tile.minX + CGFloat(i) * spacing - dot, y: tile.minY + CGFloat(j) * spacing - dot,
                                           width: 2 * dot, height: 2 * dot))
            }
        }
        // a resistor in a wire, with current flowing through it
        let y = tile.midY
        let left = tile.minX + tile.width * 0.1
        let right = tile.maxX - tile.width * 0.1
        let bodyHalf = tile.width * 0.2
        let amplitude = tile.width * 0.1
        let path = CGMutablePath()
        path.move(to: CGPoint(x: left, y: y))
        path.addLine(to: CGPoint(x: tile.midX - bodyHalf, y: y))
        for k in 0..<6 {
            let x = tile.midX - bodyHalf + 2 * bodyHalf * CGFloat(2 * k + 1) / 12
            path.addLine(to: CGPoint(x: x, y: y + (k % 2 == 0 ? amplitude : -amplitude)))
        }
        path.addLine(to: CGPoint(x: tile.midX + bodyHalf, y: y))
        path.addLine(to: CGPoint(x: right, y: y))
        ctx.addPath(path)
        ctx.setLineWidth(max(1, s * 0.035))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(CGColor(srgbRed: 0.45, green: 0.95, blue: 0.6, alpha: 1))
        ctx.strokePath()
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.84, blue: 0.1, alpha: 1))
        let r = max(1, s * 0.03)
        for x in [left + tile.width * 0.08, tile.midX + bodyHalf + tile.width * 0.1] {
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        ctx.restoreGState()

        guard let image = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
