import AppKit
import SwiftUI
import CircuitKit
import KiCadKit
import KiCadRouter

@main
enum Launcher {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "--screenshots"), i + 1 < arguments.count {
            ScreenshotRunner.run(outputDirectory: arguments[i + 1], selfTest: false)
            return
        }
        if let i = arguments.firstIndex(of: "--self-test"), i + 1 < arguments.count {
            ScreenshotRunner.run(outputDirectory: arguments[i + 1], selfTest: true)
            return
        }
        if let i = arguments.firstIndex(of: "--render-drawings"), i + 1 < arguments.count {
            ScreenshotRunner.run(outputDirectory: arguments[i + 1], selfTest: false, drawings: true)
            return
        }
        if let i = arguments.firstIndex(of: "--render-icon"), i + 1 < arguments.count {
            IconRenderer.writeIconSet(to: arguments[i + 1])
            return
        }
        AutomationBridge.shared.start()
        MIDIInput.shared.start()
        JSpiceApp.main()
    }
}

struct JSpiceApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: { CircuitDocument() }) { file in
            EditorView(document: file.document, fileURL: file.fileURL)
        }
        .defaultSize(width: 1320, height: 840)
        .commands { CircuitCommands() }
        Settings { SettingsView() }
    }
}

/// The menus, each with what belongs to it: File opens examples and imports and exports; Edit changes the selection;
/// View chooses what the window shows; Circuit adds parts and checks the schematic; Simulation runs the circuit;
/// Microcontroller programs its chips; PCB lays out, checks and makes the board
struct CircuitCommands: Commands {
    @FocusedObject private var editor: EditorState?

    /// Fabrication files written by KiCad (with a STEP model and a picture of the board), or by JSpice's own writers
    private func fabricate(_ maker: KiCadFabrication.Maker, withKiCad: Bool) {
        editor?.pcbCommand { withKiCad ? $0.fabricate(maker) : $0.fabricateWithoutKiCad(maker) }
    }

    var body: some Commands {
        // File: examples, and everything that comes in from or goes out to another program
        CommandGroup(after: .newItem) {
            Menu("Open Example") {
                ForEach(Examples.all) { example in
                    Button(example.title) { editor?.load(example) }
                }
            }
            .disabled(editor == nil)
        }
        CommandGroup(replacing: .importExport) {
            Menu("Import") {
                Button("SPICE Netlist…") { editor?.importSpice() }
                Button("Schematic from Image or PDF…") { editor?.importSchematic() }
                Divider()
                Button("Maker's Model…") { editor?.importMakerModel() }
                Menu("Download Maker's Model") {
                    ForEach(MakerModelCatalog.models) { model in
                        Button("\(model.part) — \(model.maker)") { editor?.downloadMakerModel(model) }
                    }
                }
            }
            .disabled(editor == nil)
            // grouped by what the export is for: a picture, a sound, or a file for another program
            Menu("Export") {
                Section("Picture") {
                    Button("Image…") { editor?.exportImage() }
                        .keyboardShortcut("e", modifiers: [.command, .shift])
                    Button("Schematic PDF…") { editor?.exportSchematicPDF() }
                }
                Section("Sound") {
                    Button("Sound…") { editor?.exportSound() }
                    Button("Audio Unit…") { editor?.exportAudioUnit() }
                }
                Section("For Other Programs") {
                    Button("SPICE Netlist…") { editor?.exportSpice() }
                    Button("KiCad Netlist…") { editor?.exportKiCad() }
                    Button("KiCad Schematic…") { editor?.exportKiCadSchematic() }
                }
            }
            .disabled(editor == nil)
        }
        // Edit: everything that changes the selection in place, on the schematic and on the board alike
        CommandGroup(after: .pasteboard) {
            // (KiCad's Paste Special on the board: PCBClipboard.swift)
            Button("Paste Special…") { editor?.pcbCommand { $0.editing.pasteSpecial() } }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(editor?.board != .pcb)
            // (on the board, KiCad's Duplicate: PCBClipboard.swift)
            Button("Duplicate") {
                if editor?.board == .pcb {
                    editor?.pcbCommand { $0.editing.duplicateSelection(footprints: $0.selectedFootprints) }
                } else {
                    editor?.duplicateSelection()
                }
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(editor == nil || (editor?.board != .pcb && editor?.selection.isEmpty ?? true))
            Divider()
            // (on the board, its footprints turned or put on the other side, as R and F do there; the schematic's
            // symbols stay as they are)
            Button("Rotate") {
                if editor?.board == .pcb {
                    editor?.pcbCommand { $0.editing.rotate($0.selectedFootprints) }
                } else {
                    editor?.rotateSelection()
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(editor == nil || (editor?.board != .pcb && editor?.selection.isEmpty ?? true))
            Button(editor?.board == .pcb ? "Flip to Other Side" : "Flip") {
                if editor?.board == .pcb {
                    editor?.pcbCommand { $0.editing.flip($0.selectedFootprints) }
                } else {
                    editor?.flipSelection()
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(editor == nil || (editor?.board != .pcb && !(editor?.canFlipSelection ?? false)))
            Divider()
            // (KiCad's Align and Distribute and Create Array on the board: PCBArray.swift)
            Menu("Align and Distribute") {
                ForEach(BoardEditing.Alignment.allCases, id: \.self) { how in
                    if how == .distributeHorizontallyCenters { Divider() }
                    Button(how.title) { editor?.pcbCommand { $0.editing.align(how, footprints: $0.selectedFootprints) } }
                }
            }
            .disabled(editor?.board != .pcb)
            Button("Create Array…") { editor?.pcbCommand { $0.editing.openArray(footprints: $0.selectedFootprints) } }
                .disabled(editor?.board != .pcb)
            Button("Tidy Up") { editor?.tidyUp() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(editor?.circuit.elements.isEmpty ?? true)
        }
        // View: which view of the circuit, what the schematic shows, and the zoom of whichever is shown
        CommandGroup(after: .toolbar) {
            Section("Show") {
                ForEach(Array(BoardKind.allCases.enumerated()), id: \.element) { index, kind in
                    Toggle(kind.rawValue, isOn: Binding(get: { editor?.board == kind }, set: { if $0 { editor?.board = kind } }))
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                        .disabled(editor == nil)
                }
            }
            Section("On the Schematic") {
                Toggle("Front Panel", isOn: Binding(get: { editor?.showPanel ?? false }, set: { editor?.showPanel = $0 }))
                    .disabled(editor?.board != .schematic)
                Toggle("Current Flow", isOn: Binding(get: { editor?.showCurrent ?? false }, set: { editor?.showCurrent = $0 }))
                    .disabled(editor?.board != .schematic)
                Toggle("Part Names and Values", isOn: Binding(get: { editor?.showValues ?? false }, set: { editor?.showValues = $0 }))
                    .disabled(editor?.board != .schematic)
            }
            Divider()
            Toggle("Inspector", isOn: Binding(get: { editor?.showInspector ?? false }, set: { editor?.showInspector = $0 }))
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(editor == nil)
            Divider()
            Button("Zoom In") { editor?.zoomCommand(by: 1.25) }
                .keyboardShortcut("=", modifiers: .command)
                .disabled(editor == nil)
            Button("Zoom Out") { editor?.zoomCommand(by: 0.8) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(editor == nil)
            Button("Zoom to Fit") { editor?.zoomCommand(by: nil) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(editor == nil)
            Divider()
        }
        // the menus follow the work: draw the circuit, simulate it, program its chips, make its board
        CommandMenu("Circuit") {
            Button("Add Part…") { editor?.showQuickAdd = true }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(editor == nil)
            Button("New Part…") { editor?.showNewPart = true }
                .disabled(editor == nil)
            Button("Save as Block…") { editor?.promptSaveAsBlock() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(editor?.circuit.elements.isEmpty ?? true)
            Divider()
            Button("Check Schematic") { editor?.checkSchematic() }
                .disabled(editor == nil)
            Button("Title Block…") { editor?.schematicSheet = .titleBlock }
                .disabled(editor == nil)
        }
        CommandMenu("Simulation") {
            Button("Run or Pause") { editor?.simulation.toggleRunning() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(editor == nil)
            Button("Reset") { editor?.simulation.reset() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(editor == nil)
            Divider()
            Button(editor?.circuit.dcSweep == nil ? "Add DC Sweep" : "Remove DC Sweep") {
                guard let editor else { return }
                editor.setDCSweep(editor.circuit.dcSweep == nil ? DCSweepPanel.suggestedSweep(editor.circuit) : nil)
            }
            .disabled(editor == nil)
        }
        CommandMenu("Microcontroller") {
            Button("Edit Sketch…") {
                if let chip = editor?.selectedMicrocontroller { editor?.editingSketch = chip.id }
            }
            .disabled(editor?.selectedMicrocontroller == nil)
            Button("Upload Sketch") {
                if let chip = editor?.selectedMicrocontroller {
                    editor?.uploadSketch(chip.id, code: chip.code ?? blinkTemplate)
                }
            }
            .keyboardShortcut("u", modifiers: .command)
            .disabled(editor?.selectedMicrocontroller == nil)
            Divider()
            Button("Chip Support…") { editor?.showChipSupport = true }
                .disabled(editor == nil)
        }
        // (showing the board is View ▸ PCB, ⌘5; editing it is in Edit)
        CommandMenu("PCB") {
            Section("Lay Out") {
                Button("Update Board from Schematic") { editor?.pcbCommand { board in Task { await board.update() } } }
                    .keyboardShortcut("u", modifiers: [.command, .option])
                    .disabled(editor == nil)
                Button("Edit Board in KiCad") { editor?.pcbCommand { $0.openInKiCad() } }
                    .keyboardShortcut("k", modifiers: [.command, .option])
                    .disabled(editor == nil)
            }
            Section("Check") {
                Button("Check Design Rules") { editor?.pcbCommand { $0.checkDesignRules() } }
                    .disabled(editor == nil)
                Menu("Board House Limits") {
                    ForEach(KiCadFabrication.Maker.allCases.filter { !$0.services.isEmpty }) { maker in
                        Button(maker.title + "…") { editor?.pcbCommand { $0.limitsSheet = maker } }
                    }
                }
                .disabled(editor?.board != .pcb)
            }
            Section("Have It Made") {
                // (as the board's own Fabrication Files button has them: a choice made each time, not a setting kept
                // out of sight that changes what every later export writes)
                Menu("Fabrication Files") {
                    ForEach(KiCadFabrication.Maker.allCases.filter { $0 != .generic }) { maker in
                        Button(maker.title + "…") { fabricate(maker, withKiCad: true) }
                    }
                    Divider()
                    Button(KiCadFabrication.Maker.generic.title + "…") { fabricate(.generic, withKiCad: true) }
                    Divider()
                    // (JSpice's own writers, KiCad's brought over: the same Gerbers, drill and position files, without
                    // KiCad; a STEP model and a picture of the board need KiCad)
                    Menu("Without KiCad") {
                        ForEach(KiCadFabrication.Maker.allCases.filter { $0 != .generic }) { maker in
                            Button(maker.title + "…") { fabricate(maker, withKiCad: false) }
                        }
                        Divider()
                        Button(KiCadFabrication.Maker.generic.title + "…") { fabricate(.generic, withKiCad: false) }
                    }
                }
                .disabled(editor == nil)
                Button("Panelize…") { editor?.pcbCommand { $0.panelSheet = true } }
                    .disabled(editor?.board != .pcb)
            }
            Section("Build It") {
                Button("Parts, Stock and Prices…") { editor?.pcbCommand { $0.sourcingSheet = true } }
                    .disabled(editor?.board != .pcb)
                Button("Hand Assembly") { editor?.pcbCommand { $0.assembly.active.toggle() } }
                    .disabled(editor?.board != .pcb)
            }
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { editor?.showShortcuts = true }
                .keyboardShortcut("/", modifiers: .command)
                .disabled(editor == nil)
        }
    }
}

/// JSpice ▸ Settings: what holds for the app whatever circuit is open: AI control, and the keys kept in the keychain
struct SettingsView: View {
    @State private var aiControl = AutomationBridge.shared.isEnabled
    @State private var copied = false
    @State private var anthropicKey = APIKeyStore.isStored
    @State private var supplierKeys = Dictionary(uniqueKeysWithValues: PartSupplier.allCases.map { ($0, SourcingKeychain.hasAll($0)) })

    var body: some View {
        Form {
            Section {
                Toggle("Allow AI control (MCP)", isOn: $aiControl)
                    .onChange(of: aiControl) { _, on in AutomationBridge.shared.isEnabled = on }
                LabeledContent("MCP server configuration") {
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AutomationBridge.clientConfiguration, forType: .string)
                        copied = true
                    }
                }
            } header: {
                Text("AI control")
            } footer: {
                Text("An AI agent such as Claude can build, simulate and measure the circuit in the front window. Paste the configuration into the agent's MCP settings.")
            }
            Section {
                LabeledContent("Anthropic API key") { keyStatus(anthropicKey) { APIKeyStore.remove(); anthropicKey = false } }
                ForEach(PartSupplier.allCases) { supplier in
                    LabeledContent(supplier.title) {
                        keyStatus(supplierKeys[supplier] ?? false) {
                            SourcingKeychain.remove(supplier)
                            supplierKeys[supplier] = false
                        }
                    }
                }
            } header: {
                Text("Keys")
            } footer: {
                Text("Kept in your login keychain. The Anthropic key reads a schematic from an image or PDF; a supplier's looks up parts' stock and prices. Each is asked for when first needed.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func keyStatus(_ stored: Bool, forget: @escaping () -> Void) -> some View {
        if stored {
            Button("Forget", action: forget)
        } else {
            Text("Not set").foregroundStyle(.secondary)
        }
    }
}
