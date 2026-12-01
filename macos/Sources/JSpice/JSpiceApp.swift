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
    }
}

struct CircuitCommands: Commands {
    @FocusedObject private var editor: EditorState?

    var body: some Commands {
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
        CommandMenu("Circuit") {
            Button("Rotate") { editor?.rotateSelection() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(editor?.selection.isEmpty ?? true)
            Button("Flip") { editor?.flipSelection() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!(editor?.canFlipSelection ?? false))
            Button("Delete") { editor?.deleteSelection() }
                .disabled(editor?.selection.isEmpty ?? true)
            Button("Tidy Up") { editor?.tidyUp() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(editor?.circuit.elements.isEmpty ?? true)
            Button("Save as Block…") { editor?.promptSaveAsBlock() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(editor?.circuit.elements.isEmpty ?? true)
            Divider()
            Button("Add Part…") { editor?.showQuickAdd = true }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(editor == nil)
            Button("New Part…") { editor?.showNewPart = true }
                .disabled(editor == nil)
            Divider()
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
            Button("Chip Support…") { editor?.showChipSupport = true }
                .disabled(editor == nil)
            Divider()
            Toggle("Allow AI Control (MCP)", isOn: Binding(
                get: { AutomationBridge.shared.isEnabled },
                set: { AutomationBridge.shared.isEnabled = $0 }
            ))
            Button("Copy MCP Server Configuration") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(AutomationBridge.clientConfiguration, forType: .string)
            }
            Divider()
            Button("Export Image…") { editor?.exportImage() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Export Sound…") { editor?.exportSound() }
                .disabled(editor == nil)
            Button("Export as Audio Unit…") { editor?.exportAudioUnit() }
                .disabled(editor == nil)
            Divider()
            Button("Import SPICE Netlist…") { editor?.importSpice() }
                .disabled(editor == nil)
            Button("Import Maker's Model…") { editor?.importMakerModel() }
                .disabled(editor == nil)
            Menu("Download Maker's Model") {
                ForEach(MakerModelCatalog.models) { model in
                    Button("\(model.part) — \(model.maker)") { editor?.downloadMakerModel(model) }
                }
            }
            .disabled(editor == nil)
            Button("Import Schematic from Image or PDF…") { editor?.importSchematic() }
                .disabled(editor == nil)
            Button("Forget Anthropic API Key") { APIKeyStore.remove() }
            Button("Export SPICE Netlist…") { editor?.exportSpice() }
                .disabled(editor == nil)
            Divider()
            Menu("Examples") {
                ForEach(Examples.all) { example in
                    Button(example.title) { editor?.load(example) }
                }
            }
            .disabled(editor == nil)
        }
        CommandMenu("PCB") {
            Button(editor?.board == .pcb ? "Show Schematic" : "Show PCB") {
                editor?.board = editor?.board == .pcb ? .schematic : .pcb
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
            .disabled(editor == nil)
            Divider()
            Button("Update Board from Schematic") { editor?.pcbCommand { board in Task { await board.update() } } }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(editor == nil)
            Button("Edit Board in KiCad") { editor?.pcbCommand { $0.openInKiCad() } }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(editor == nil)
            Button("Check Design Rules") { editor?.pcbCommand { $0.checkDesignRules() } }
                .disabled(editor == nil)
            Divider()
            // (KiCad's Paste Special, Create Array and Align and Distribute: PCBClipboard.swift, PCBArray.swift)
            Button("Paste Special…") { editor?.pcbCommand { $0.editing.pasteSpecial() } }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(editor?.board != .pcb)
            Button("Create Array…") { editor?.pcbCommand { $0.editing.openArray(footprints: $0.selectedFootprints) } }
                .disabled(editor?.board != .pcb)
            Menu("Align and Distribute") {
                ForEach(BoardEditing.Alignment.allCases, id: \.self) { how in
                    if how == .distributeHorizontallyCenters { Divider() }
                    Button(how.title) { editor?.pcbCommand { $0.editing.align(how, footprints: $0.selectedFootprints) } }
                }
            }
            .disabled(editor?.board != .pcb)
            Menu("Fabrication Files") {
                ForEach(KiCadFabrication.Maker.allCases.filter { $0 != .generic }) { maker in
                    Button(maker.title + "…") { editor?.pcbCommand { $0.fabricate(maker) } }
                }
                Divider()
                Button(KiCadFabrication.Maker.generic.title + "…") { editor?.pcbCommand { $0.fabricate(.generic) } }
                Divider()
                // (JSpice's own writers, KiCad's brought over: the same Gerbers, drill and position files, without
                // KiCad; a STEP model and a picture of the board need KiCad)
                Menu("Without KiCad") {
                    ForEach(KiCadFabrication.Maker.allCases.filter { $0 != .generic }) { maker in
                        Button(maker.title + "…") { editor?.pcbCommand { $0.fabricateWithoutKiCad(maker) } }
                    }
                    Divider()
                    Button(KiCadFabrication.Maker.generic.title + "…") { editor?.pcbCommand { $0.fabricateWithoutKiCad(.generic) } }
                }
            }
            .disabled(editor == nil)
            Button("Panelize…") { editor?.pcbCommand { $0.panelSheet = true } }
                .disabled(editor?.board != .pcb)
            Button("Parts, Stock and Prices…") { editor?.pcbCommand { $0.sourcingSheet = true } }
                .disabled(editor?.board != .pcb)
            Button("Hand Assembly") { editor?.pcbCommand { $0.assembly.active.toggle() } }
                .disabled(editor?.board != .pcb)
            Menu("Board House Limits") {
                ForEach(KiCadFabrication.Maker.allCases.filter { !$0.services.isEmpty }) { maker in
                    Button(maker.title + "…") { editor?.pcbCommand { $0.limitsSheet = maker } }
                }
            }
            .disabled(editor?.board != .pcb)
            Divider()
            Button("Export KiCad Netlist…") { editor?.exportKiCad() }
                .disabled(editor == nil)
            Button("Export KiCad Schematic…") { editor?.exportKiCadSchematic() }
                .disabled(editor == nil)
            Button("Export Schematic PDF…") { editor?.exportSchematicPDF() }
                .disabled(editor == nil)
            Divider()
            Button("Check Schematic") { editor?.checkSchematic() }
                .disabled(editor == nil)
            Button("Title Block…") { editor?.schematicSheet = .titleBlock }
                .disabled(editor == nil)
        }
        CommandGroup(after: .pasteboard) {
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
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { editor?.showShortcuts = true }
                .keyboardShortcut("/", modifiers: .command)
                .disabled(editor == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Zoom In") { editor?.changeZoom(by: 1.25) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { editor?.changeZoom(by: 0.8) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Zoom to Fit") { editor?.requestFit() }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
        }
    }
}
