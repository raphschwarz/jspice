import SwiftUI
import CircuitKit
import KiCadKit

/// One circuit window: library | canvas, scopes and status bar | inspector.
struct EditorView: View {
    @ObservedObject var document: CircuitDocument
    @StateObject private var editor: EditorState
    @Environment(\.undoManager) private var undoManager
    /// Where the circuit is saved, once it is
    var fileURL: URL?
    /// The library: shown beside the schematic, where its parts and tools are used; put away while a board is shown,
    /// which is for building, and back as it was with the schematic
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var columnsWithSchematic = NavigationSplitViewVisibility.all

    init(document: CircuitDocument, fileURL: URL? = nil) {
        self.document = document
        self.fileURL = fileURL
        _editor = StateObject(wrappedValue: EditorState(document: document))
    }

    init(document: CircuitDocument, editor: EditorState) {
        self.document = document
        _editor = StateObject(wrappedValue: editor)
    }

    /// The view shown: the one chosen, or the schematic while there is nothing to build
    private var shown: BoardKind { document.circuit.elements.isEmpty ? .schematic : editor.board }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar(editor: editor)
                .navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 320)
        } detail: {
            VStack(spacing: 0) {
                switch shown {
                case .schematic: schematic
                case .breadboard: BreadboardView(editor: editor, circuit: document.circuit)
                case .stripboard: StripboardView(editor: editor, circuit: document.circuit)
                case .perfboard: PerfboardView(editor: editor, circuit: document.circuit)
                case .pcb: PCBView(editor: editor, board: editor.pcb, circuit: document.circuit)
                }
                // a board is for building: the panel and scopes give it their room
                let onBoard = editor.board != .schematic && !document.circuit.elements.isEmpty
                if editor.showPanel && FrontPanel.hasControls(document.circuit) && !onBoard {
                    FrontPanel(editor: editor, circuit: document.circuit)
                }
                if !document.circuit.scopes.isEmpty && !onBoard {
                    Divider()
                    ScopePanel(editor: editor, circuit: document.circuit)
                }
                if let sweep = document.circuit.dcSweep, !onBoard {
                    Divider()
                    DCSweepPanel(editor: editor, circuit: document.circuit, sweep: sweep)
                }
                Divider()
                StatusBar(editor: editor, simulation: editor.simulation)
                    .sheet(isPresented: $editor.showChipSupport) { ChipSupportSheet(editor: editor) }
                    .sheet(isPresented: Binding(get: { editor.editingSketch != nil },
                                                set: { if !$0 { editor.editingSketch = nil } })) {
                        if let id = editor.editingSketch { SketchEditorSheet(editor: editor, elementID: id) }
                    }
            }
            .toolbar { EditorToolbar(editor: editor, simulation: editor.simulation) }
            .inspector(isPresented: $editor.showInspector) {
                InspectorView(editor: editor, document: document)
                    .inspectorColumnWidth(min: 250, ideal: 290, max: 400)
            }
        }
        .sheet(isPresented: $editor.showShortcuts) { ShortcutsSheet(editor: editor) }
        .sheet(isPresented: $editor.showNewPart) { NewPartSheet(editor: editor, catalog: PartCatalog.shared) }
        .sheet(item: $editor.schematicSheet) { sheet in
            switch sheet {
            case .check: SchematicCheckSheet(editor: editor)
            case .titleBlock: TitleBlockSheet(editor: editor)
            }
        }
        .focusedSceneObject(editor)
        .onAppear {
            // (a window that opens on a board: the library put away from the start)
            if shown != .schematic { columns = .detailOnly }
            editor.undoManager = undoManager
            editor.fileURL = fileURL
            // the board looked for (or what it needs first), saved or not
            editor.pcb.setFile(fileURL)
        }
        // closing the window silences it, and lets its board go
        .onDisappear {
            editor.simulation.setSound(false)
            editor.pcb.close()
        }
        .onChange(of: undoManager) { _, manager in editor.undoManager = manager }
        .onChange(of: fileURL) { _, url in editor.fileURL = url }
        .onChange(of: document.circuit) { _, circuit in
            editor.simulation.load(circuit)
            editor.pcb.circuitChanged()
        }
        // the PCB view shown: what the board would have worked out, board or not yet
        .onChange(of: editor.board) { _, view in if view == .pcb { editor.pcb.circuitChanged() } }
        // (the library gives a board its room, and comes back with the schematic as it was left)
        .onChange(of: shown) { was, view in
            if was == .schematic && view != .schematic {
                columnsWithSchematic = columns
                columns = .detailOnly
            } else if was != .schematic && view == .schematic {
                columns = columnsWithSchematic
            }
        }
        // what is selected in the schematic is selected on the board in KiCad
        .onChange(of: editor.selection) { _, selection in editor.pcb.selectionChanged(selection) }
    }

    /// The schematic, with its welcome, tool and zoom overlays
    private var schematic: some View {
        CircuitCanvas(editor: editor, circuit: document.circuit)
            .overlay {
                if document.circuit.elements.isEmpty { WelcomeView(editor: editor) }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    ToolHUD(editor: editor)
                    ProblemBanner(simulation: editor.simulation)
                    CaptureBanner(editor: editor)
                }
                .padding(.top, 12)
                .animation(.snappy(duration: 0.2), value: editor.tool)
            }
            .overlay(alignment: .bottomTrailing) {
                if !document.circuit.elements.isEmpty {
                    ZoomControl(editor: editor).padding(12)
                }
            }
            .overlay(alignment: .top) {
                if editor.showQuickAdd {
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.06)
                            .contentShape(Rectangle())
                            .onTapGesture { editor.choose(editor.tool) }
                        QuickAddPalette(editor: editor).padding(.top, 56)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: editor.showQuickAdd)
    }
}

let speedPresets: [Double] = [1, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01, 5e-3, 2e-3, 1e-3, 5e-4, 2e-4, 1e-4, 1e-5, 1e-6]

struct EditorToolbar: ToolbarContent {
    @ObservedObject var editor: EditorState
    @ObservedObject var simulation: SimulationController

    var body: some ToolbarContent {
        // the simulation, all in one group on the left: run and reset, its speed and its sound
        ToolbarItemGroup(placement: .navigation) {
            Button {
                simulation.toggleRunning()
            } label: {
                // (as wide as "Pause" either way, so the buttons beside it stay put when it changes)
                Label {
                    ZStack(alignment: .leading) {
                        Text("Pause").hidden()
                        Text(simulation.isRunning ? "Pause" : "Run")
                    }
                } icon: {
                    Image(systemName: simulation.isRunning ? "pause.fill" : "play.fill")
                }
                .labelStyle(.titleAndIcon)
            }
            .help(simulation.isRunning ? "Pause the simulation (Space or ⌘↩)" : "Run the simulation (Space or ⌘↩)")
            Button {
                simulation.reset()
            } label: {
                Label("Reset", systemImage: "backward.end.fill")
            }
            .help("Restart from time zero, with capacitors discharged (⇧⌘↩)")
            Menu {
                Button("Automatic") { editor.updateSettings { $0.autoSpeed = true } }
                Divider()
                ForEach(speedPresets, id: \.self) { speed in
                    Button(Pacing.describe(speed: speed)) {
                        editor.updateSettings {
                            $0.autoSpeed = false
                            $0.speed = speed
                        }
                    }
                }
            } label: {
                Label(Pacing.describe(speed: simulation.status.speed), systemImage: "speedometer")
                    .labelStyle(.titleAndIcon)
            }
            .help("How fast circuit time runs compared with real time")
            Toggle(isOn: Binding(get: { simulation.soundOn }, set: { simulation.setSound($0) })) {
                Label("Sound", systemImage: simulation.soundOn ? "speaker.wave.2.fill" : "speaker.slash")
            }
            .disabled(!simulation.hasSpeaker)
            .help(simulation.hasSpeaker ? "Listen to the speaker: runs the circuit in real time at audio rate"
                                        : "Add a speaker to the circuit to listen to it")
        }
        // the five views, by name, in the middle
        ToolbarItem(placement: .principal) {
            Picker("View", selection: $editor.board) {
                Text("Schematic").help("The schematic (⌘1)").tag(BoardKind.schematic)
                Text("Breadboard").help("The circuit built on a solderless breadboard (⌘2)").tag(BoardKind.breadboard)
                Text("Stripboard").help("The circuit built on stripboard, with its bill of materials (⌘3)").tag(BoardKind.stripboard)
                Text("Perfboard").help("The circuit built on perfboard, with its bill of materials (⌘4)").tag(BoardKind.perfboard)
                Text("PCB").help("The circuit's printed circuit board (⌘5)").tag(BoardKind.pcb)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Show the schematic, the circuit built on a solderless breadboard, stripboard or perfboard, or its printed circuit board (⌘1 to ⌘5)")
        }
        // on the right, what the view shown needs, then the inspector
        ToolbarItemGroup(placement: .primaryAction) {
            if editor.board == .pcb {
                Button {
                    editor.pcbCommand { board in Task { await board.update() } }
                } label: {
                    Label("Update from Schematic", systemImage: "arrow.triangle.2.circlepath").labelStyle(.titleAndIcon)
                }
                .help("Bring the schematic's changes to the board (⌥⌘U)")
                Button {
                    editor.pcbCommand { $0.openInKiCad() }
                } label: {
                    Label("Edit in KiCad", systemImage: "square.and.pencil").labelStyle(.titleAndIcon)
                }
                .help("Open the board in KiCad's PCB editor (⌥⌘K)")
                Button {
                    editor.pcbCommand { $0.checkDesignRules() }
                } label: {
                    Label("Check Rules", systemImage: "checklist").labelStyle(.titleAndIcon)
                }
                .help("Check the board against its design rules")
            } else {
                Button {
                    editor.showQuickAdd = true
                } label: {
                    Label("Add Part", systemImage: "plus").labelStyle(.titleAndIcon)
                }
                .help("Find a part by name and place it (⌘K)")
                // (what the schematic shows: of no use to a board, which has options of its own in its bar)
                if editor.board == .schematic || editor.circuit.elements.isEmpty {
                    Menu {
                        Section("On the Schematic") {
                            Toggle("Front Panel", isOn: $editor.showPanel)
                            Toggle("Current Flow", isOn: $editor.showCurrent)
                            Toggle("Part Names and Values", isOn: $editor.showValues)
                        }
                    } label: {
                        Label("Show", systemImage: "eye").labelStyle(.titleAndIcon)
                    }
                    .help("Show the front panel, current flow as moving dots, and part names and values")
                }
            }
            Toggle(isOn: $editor.showInspector) {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help("Show or hide the inspector (⌥⌘I)")
        }
    }
}

struct StatusBar: View {
    @ObservedObject var editor: EditorState
    @ObservedObject var simulation: SimulationController

    var body: some View {
        let status = simulation.status
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle()
                    .fill(status.failed ? Color.red : simulation.isRunning ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(status.failed ? "Stopped" : simulation.isRunning ? "Running" : "Paused")
            }
            Text("t = \(SI.format(status.time, unit: "s", digits: 4))")
                .monospacedDigit()
                .frame(minWidth: 90, alignment: .leading)
            Text(status.audio ? "Real time, sound on" : Pacing.describe(speed: status.speed) + (status.automatic ? " (automatic)" : ""))
                .foregroundStyle(.secondary)
            if let problem = simulation.soundProblem {
                Label(problem, systemImage: "speaker.slash").foregroundStyle(.orange)
            }
            if simulation.playsComputerKeyboard {
                // A plays C of the octave shown: MIDI note 60 is C4
                Label("Play with A–; (A is C\(simulation.keyboardBase / 12 - 1)), Z and X change octave",
                      systemImage: "pianokeys")
                    .foregroundStyle(.secondary)
            }
            if !unsimulated.isEmpty {
                Label("Not simulated: " + unsimulated.prefix(6).joined(separator: ", ") + (unsimulated.count > 6 ? "…" : ""), systemImage: "cpu")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Parts without a simulation model: their pins are open circuits. They go to the board with their footprints.")
            }
            if simulation.isRunning && !status.failed && status.achieved < 0.85 {
                Label("Running at \(Int(status.achieved * 100)) % of that speed: the circuit is too complex for it",
                      systemImage: "tortoise.fill")
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 8)
            if let text = hoverDescription {
                Text(text).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            } else if editor.tool == .part, let part = editor.partToPlace {
                Text("Click to place \(part.symbol.name)\(part.unitCount > 1 ? ", a unit at a time" : ""). Esc to stop.").foregroundStyle(.secondary)
            } else if let tool = editor.tool {
                Text("Click or drag to place a \(tool.displayName.lowercased()). Esc to stop.").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(.bar)
    }

    /// The parts the simulation leaves out (those without a model), by name
    private var unsimulated: [String] { editor.circuit.unsimulatedParts }

    private var hoverDescription: String? {
        guard let id = editor.hovered else { return nil }
        let simulator = simulation.simulator
        guard let index = simulator.circuit.index(of: id) else { return nil }
        let element = simulator.circuit.elements[index]
        if element.kind == .part {
            return "\(element.name) · \(element.part?.value ?? "part") · not simulated (its pins are open circuits)"
        }
        let name = element.name.isEmpty ? element.kind.displayName : "\(element.name) · \(element.kind.displayName)"
        if element.kind == .wire {
            let nodeVoltage = simulator.terminalVoltages(index).first ?? 0
            return "\(name) at \(SI.format(nodeVoltage, unit: "V")) · \(SI.format(simulator.current(index), unit: "A"))"
        }
        if element.kind == .ground { return name }
        return "\(name) · \(SI.format(simulator.voltageAcross(index), unit: "V")) · \(SI.format(simulator.current(index), unit: "A"))"
    }
}

struct ProblemBanner: View {
    @ObservedObject var simulation: SimulationController

    var body: some View {
        if let problem = simulation.status.problems.first {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.88), in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                .padding(.horizontal, 24)
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var editor: EditorState
    private let featured = ["led", "rc", "lc", "memristor"].compactMap { Examples.example($0) }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("Draw a circuit")
                .font(.title2.weight(.semibold))
            Text("Pick a part in the library, then click or drag on the canvas to place it. Join parts with wires (W). The circuit simulates live as you draw.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Text("Or start from an example")
                .font(.headline)
                .padding(.top, 6)
            LazyVGrid(columns: [GridItem(.fixed(150)), GridItem(.fixed(150))], spacing: 10) {
                ForEach(featured) { example in
                    Button {
                        editor.load(example)
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: example.symbol).font(.title2)
                            Text(example.title).font(.callout).multilineTextAlignment(.center)
                        }
                        .frame(width: 136, height: 64)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(28)
        .frame(maxWidth: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
