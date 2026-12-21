import AppKit
import SwiftUI
import CircuitKit
import JSpiceAutomation
import KiCadKit

/// `JSpice --self-test <directory>` drives a real window with synthesized mouse and keyboard events: it draws a circuit by
/// hand, checks that it simulates, moves, deletes and undoes, and operates a switch. It exits with status 1 on any failure.
@MainActor
enum InteractionTest {
    private static var failures: [String] = []

    private static func check(_ condition: Bool, _ description: String) {
        print(condition ? "PASS  \(description)" : "FAIL  \(description)")
        if !condition { failures.append(description) }
    }

    static func run(screenshots directory: URL) async -> Bool {
        failures = []
        NSApp.appearance = NSAppearance(named: .aqua)
        let document = CircuitDocument()
        let editor = EditorState(document: document)

        let controller = NSHostingController(rootView: EditorView(document: document, editor: editor))
        controller.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "Drawn by hand"
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        await pause(0.8)

        guard let canvas = findCanvas(in: window.contentView) else {
            check(false, "the window contains the circuit canvas")
            return false
        }
        check(editor.undoManager != nil, "the window gives the editor an undo manager")
        // From here on, an undo manager of the test's own, with one undo group per action, as AppKit makes one per
        // event in the app. (Set after the window appeared, so SwiftUI does not replace it.)
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo

        func mouse(_ type: NSEvent.EventType, _ point: GridPoint) -> NSEvent {
            let location = canvas.convert(canvas.screen(point), to: nil)
            return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ from: GridPoint, _ to: GridPoint) async {
            undo.beginUndoGrouping()
            canvas.mouseDown(with: mouse(.leftMouseDown, from))
            canvas.mouseDragged(with: mouse(.leftMouseDragged, to))
            canvas.mouseUp(with: mouse(.leftMouseUp, to))
            undo.endUndoGrouping()
            await pause(0.05)
        }
        func click(_ point: GridPoint) async { await drag(point, point) }
        func undoLast() async {
            undo.undo()
            await pause(0.1)
        }
        func elements(_ kind: ElementKind) -> [Element] { document.circuit.elements.filter { $0.kind == kind } }
        func index(of id: UUID) -> Int? { editor.simulation.simulator.circuit.index(of: id) }

        // draw a circuit: battery, resistor, two wires, ground
        editor.tool = .dcVoltage
        await drag(GridPoint(0, 4), GridPoint(0, 0))
        check(elements(.dcVoltage).first.map { $0.a == GridPoint(0, 4) && $0.b == GridPoint(0, 0) } ?? false,
              "dragging places a voltage source between the two points")
        editor.tool = .resistor
        await click(GridPoint(0, 0))
        let resistor = elements(.resistor).first
        check(resistor.map { $0.a == GridPoint(0, 0) && $0.b == GridPoint(4, 0) } ?? false,
              "clicking places a resistor of the default length")
        editor.tool = .wire
        await drag(GridPoint(4, 0), GridPoint(4, 4))
        await drag(GridPoint(4, 4), GridPoint(0, 4))
        check(elements(.wire).count == 2, "dragging draws wires")
        editor.tool = .ground
        await click(GridPoint(0, 4))
        check(elements(.ground).first?.a == GridPoint(0, 4), "clicking places a ground")
        editor.tool = nil
        await pause(0.6)

        guard let resistorID = resistor?.id else { return finish(window) }
        let current = index(of: resistorID).map { editor.simulation.simulator.current($0) } ?? 0
        check(abs(current - 0.005) < 1e-6, "the hand-drawn circuit simulates: 5 V across 1 kΩ gives 5 mA (got \(SI.format(current, unit: "A")))")
        editor.selection = []
        await pause(0.3)
        capture(window, to: directory.appendingPathComponent("8-drawn-by-hand.png"))

        // select and move; the attached wire stretches
        await click(GridPoint(2, 0))
        check(editor.selection == [resistorID], "clicking a part selects it")
        await drag(GridPoint(2, 0), GridPoint(2, -2))
        let moved = document.circuit[resistorID]
        check(moved?.a == GridPoint(0, -2) && moved?.b == GridPoint(4, -2), "dragging moves the selected part")
        check(elements(.wire).contains { $0.a == GridPoint(4, -2) && $0.b == GridPoint(4, 4) }, "a wire attached to a moved part stretches")
        check(undo.undoActionName == "Move", "the move is named in the Edit menu (\"Undo Move\")")
        await undoLast()
        check(document.circuit[resistorID]?.a == GridPoint(0, 0), "undo puts the part back")
        check(document.circuit.elements.contains { $0.kind == .wire && $0.a == GridPoint(4, 0) && $0.b == GridPoint(4, 4) },
              "undo puts the stretched wire back too")
        undo.redo()
        await pause(0.05)
        check(document.circuit[resistorID]?.a == GridPoint(0, -2), "redo moves it again")
        await undoLast()

        // delete with the keyboard, then undo
        editor.selection = [resistorID]
        undo.beginUndoGrouping()
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, characters: "\u{7F}",
                                              charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)!)
        undo.endUndoGrouping()
        await pause(0.05)
        check(document.circuit[resistorID] == nil, "the Delete key removes the selection")
        await undoLast()
        check(document.circuit[resistorID] != nil, "undo restores the deleted part")

        // a part dropped onto the middle of a wire joins it with a T-junction
        editor.tool = .resistor
        await drag(GridPoint(2, 4), GridPoint(2, 8))
        editor.tool = nil
        let wires = elements(.wire)
        check(wires.count == 3 && wires.contains { Set([$0.a, $0.b]) == [GridPoint(4, 4), GridPoint(2, 4)] }
                && wires.contains { Set([$0.a, $0.b]) == [GridPoint(2, 4), GridPoint(0, 4)] },
              "a terminal placed on a wire splits it into a junction")
        await undoLast()
        check(elements(.wire).count == 2 && elements(.resistor).count == 1, "undo removes the part and rejoins the wire")

        // a part laid along a wire is put in series: the wire is cut where the part sits
        editor.tool = .resistor
        await drag(GridPoint(4, 1), GridPoint(4, 3))
        editor.tool = nil
        let cutWires = elements(.wire).map { Set([$0.a, $0.b]) }
        check(cutWires.count == 3 && cutWires.contains([GridPoint(4, 0), GridPoint(4, 1)]) && cutWires.contains([GridPoint(4, 3), GridPoint(4, 4)])
                && !cutWires.contains { $0.contains(GridPoint(4, 1)) && $0.contains(GridPoint(4, 3)) },
              "a part placed along a wire cuts the wire and sits in series")
        await pause(0.6)
        let seriesCurrent = index(of: resistorID).map { editor.simulation.simulator.current($0) } ?? 0
        check(abs(seriesCurrent - 0.0025) < 1e-6, "the part in series carries the current: 5 V across 2 kΩ gives 2.5 mA (got \(SI.format(seriesCurrent, unit: "A")))")
        await undoLast()
        check(elements(.wire).count == 2 && elements(.resistor).count == 1, "undo takes the part out and mends the wire")

        // turning a potentiometer is live, not an undo step
        editor.tool = .potentiometer
        await drag(GridPoint(8, 0), GridPoint(12, 0))
        editor.tool = nil
        if let pot = elements(.potentiometer).first {
            let undoName = undo.undoActionName
            editor.turnPotentiometer(pot.id, by: 0.3)
            check(abs((document.circuit[pot.id]?[param: "position"] ?? 0) - 0.8) < 1e-9 && undo.undoActionName == undoName,
                  "turning a potentiometer moves its wiper without an undo step")
            editor.turnPotentiometer(pot.id, by: 5)
            check(document.circuit[pot.id]?[param: "position"] == 1, "a potentiometer stops at the end of its track")
        } else {
            check(false, "the potentiometer tool places a potentiometer")
        }

        // operate a switch while simulating
        undo.beginUndoGrouping()
        editor.load(Examples.example("led")!)
        undo.endUndoGrouping()
        let led = elements(.led).first!.id
        let switchElement = elements(.toggleSwitch).first!
        // the simulation runs in real time on the window's frames: give a busy machine a few seconds to get going
        var brightnessBefore = 0.0
        for _ in 0..<15 where brightnessBefore <= 0.9 {
            await pause(0.2)
            brightnessBefore = index(of: led).map { editor.simulation.simulator.brightness($0) } ?? 0
        }
        check(brightnessBefore > 0.9, "the LED example lights its LED (brightness \(brightnessBefore))")
        let middle = GridPoint((switchElement.a.x + switchElement.b.x) / 2, (switchElement.a.y + switchElement.b.y) / 2)
        await click(middle)
        await pause(0.4)
        check(document.circuit[switchElement.id]?.closed == false, "clicking a switch opens it")
        let brightnessAfter = index(of: led).map { editor.simulation.simulator.brightness($0) } ?? 1
        check(brightnessAfter < 0.01, "opening the switch turns the LED off")

        // AI control: an MCP tool call over the app's socket, as jspice-mcp sends it, edits the front window
        AutomationBridge.shared.start()
        EditorRegistry.active = editor
        let request = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"build_circuit","arguments":{"parts":["#
            + #"{"kind":"dcVoltage","name":"VS","params":{"voltage":"12"},"connections":{"plus":"top","minus":"GND"}},"#
            + #"{"kind":"resistor","name":"RA","params":{"resistance":"10k"},"connections":{"a":"top","b":"mid"}},"#
            + #"{"kind":"resistor","name":"RB","params":{"resistance":"20k"},"connections":{"a":"mid","b":"GND"}}]}}}"#
        let socketPath = LocalSocket.defaultPath
        // the edit arrives on the main thread while this waits; group it as one undo step, as the app's event loop does
        undo.beginUndoGrouping()
        let reply = await Task.detached { () -> String? in
            guard let fd = LocalSocket.connect(to: socketPath) else { return nil }
            defer { close(fd) }
            guard LocalSocket.write(fd, request) else { return nil }
            return LocalSocket.readLine(fd)
        }.value
        undo.endUndoGrouping()
        check(reply?.contains("\"isError\":false") ?? false, "an MCP tool call over the app's socket succeeds (\(reply.map { String($0.prefix(120)) } ?? "no reply"))")
        check(document.circuit.elements.contains { $0.name == "RA" } && document.circuit.elements.contains { $0.kind == .wire },
              "the agent's circuit appears in the window, drawn with wires")
        await pause(0.6)
        if let lower = document.circuit.elements.first(where: { $0.name == "RB" }),
           let index = editor.simulation.simulator.circuit.index(of: lower.id) {
            // RB runs from the divider's middle to ground
            check(abs(editor.simulation.simulator.voltageAcross(index) - 8) < 0.01, "and simulates: the divider gives 8 V")
        } else {
            check(false, "the agent's divider has its lower resistor")
        }
        capture(window, to: directory.appendingPathComponent("19-built-by-agent.png"))
        await undoLast()
        check(!document.circuit.elements.contains { $0.name == "RA" }, "undo takes back the agent's change")
        AutomationBridge.shared.stop()

        await routing(directory)
        return finish(window)
    }

    /// Tracks routed on a board in the PCB view, undone, redone, selected and deleted (docs/pcb/blinker, shown without
    /// KiCad: the changes stay in memory)
    private static func routing(_ directory: URL) async {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "docs/pcb/blinker.jspice")),
              let circuit = try? JSONDecoder().decode(Circuit.self, from: data),
              let board = try? KiCadBoard.read(URL(fileURLWithPath: "docs/pcb/blinker.kicad_pcb")) else {
            check(false, "the blinker's board is there to route")
            return
        }
        // its tracks and vias taken off, to route them again
        for item in board.copperItems { board.root.remove(item) }
        let document = CircuitDocument(circuit: circuit)
        let editor = EditorState(document: document)
        editor.board = .pcb
        let project = (try? Data(contentsOf: URL(fileURLWithPath: "docs/pcb/blinker.kicad_pro")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        editor.pcb.show(board, name: "blinker.kicad_pcb", project: project)
        let controller = NSHostingController(rootView: EditorView(document: document, editor: editor))
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .resizable]
        window.title = "Routed by hand"
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.makeKeyAndOrderFront(nil)
        await pause(1)
        defer { window.orderOut(nil); window.close() }

        let pcb = editor.pcb, editing = pcb.editing
        let tracks = pcb.picture?.tracks.count ?? 0
        let unrouted = pcb.picture?.airwires.count ?? 0
        check(unrouted > 0, "the board has connections to route (\(unrouted))")
        await ScreenshotRunner.route(pcb, .all)
        let routed = pcb.picture?.tracks.count ?? 0
        let left = pcb.picture?.airwires.count ?? unrouted
        check(routed > tracks, "routing in the PCB view puts tracks on the board (\(routed - tracks))")
        check(left < unrouted, "and makes connections (\(unrouted - left) of \(unrouted))")
        check(editing.undoName == "Route Track", "a routed track can be undone")
        capture(window, to: directory.appendingPathComponent("65-pcb-routed-by-hand.png"))

        editing.undo()
        await editing.settled()
        let undone = pcb.picture?.tracks.count ?? 0
        check(undone < routed, "undo takes the last track away (\(routed) to \(undone))")
        editing.redo()
        await editing.settled()
        check(pcb.picture?.tracks.count == routed, "redo puts it back")

        // a track clicked with the select tool, and deleted
        if let track = pcb.picture?.tracks.last(where: { !$0.uuid.isEmpty }), let picture = pcb.picture,
           let a = track.points.first, let b = track.points.dropFirst().first {
            let middle = KiCadPoint((a.x + b.x) / 2, (a.y + b.y) / 2)
            editing.layer = track.layer
            check(editing.select(at: middle, in: picture, slop: 0.05, extending: false) && editing.selection == [track.uuid],
                  "clicking a track selects it")
            let open = Set(picture.airwires)
            await editing.deleteSelectionNow()
            await editing.settled()
            check(!(pcb.picture?.tracks.contains { $0.uuid == track.uuid } ?? true), "and Delete takes it away")
            // the connection it made, a line of the ratsnest again, routed by clicking it
            if let wire = pcb.picture?.airwires.first(where: { !open.contains($0) }) {
                let left = pcb.picture?.airwires.count ?? 0
                let middle = KiCadPoint((wire.from.x + wire.to.x) / 2, (wire.from.y + wire.to.y) / 2)
                check(pcb.picture?.airwire(at: middle, slop: 0.05) == wire, "the connection is found under the pointer")
                await editing.routeConnectionNow(wire)
                await editing.settled()
                check((pcb.picture?.airwires.count ?? left) < left && editing.undoName == "Route Connection",
                      "and clicking it routes it (\(left) to \(pcb.picture?.airwires.count ?? left) left)")
            } else {
                check(false, "taking the track away leaves a connection to route")
            }
        } else {
            check(false, "a routed track to select")
        }

        // a track dragged with the router (KiCad's drag): kept where it goes, or dropped where it cannot get past what
        // is in its way; undone
        if let track = pcb.picture?.tracks.last(where: { !$0.uuid.isEmpty }), let a = track.points.first,
           let b = track.points.dropFirst().first {
            let middle = KiCadPoint((a.x + b.x) / 2, (a.y + b.y) / 2)
            editing.layer = track.layer
            let before = editing.undoName
            let started = await editing.startDrag(at: middle)
            // (nothing is moved yet: the dragger moves the track with the pointer's first move)
            check(started && editing.isDragging && editing.dragPreview != nil, "pressing on a track drags it with the router")
            // (a step across the track, a quarter of a millimetre)
            let length = max(1e-9, hypot(b.x - a.x, b.y - a.y))
            await editing.fixDrag(at: KiCadPoint(middle.x - (b.y - a.y) / length * 0.25, middle.y + (b.x - a.x) / length * 0.25))
            await editing.settled()
            check(!editing.isDragging && editing.dragPreview == nil, "and letting go ends the drag")
            if editing.undoName == "Drag Track" {
                check(!(pcb.picture?.tracks.contains { $0.uuid == track.uuid } ?? true), "the dragged track is where it went")
                editing.undo()
                await editing.settled()
                check(pcb.picture?.tracks.contains { $0.uuid == track.uuid } ?? false, "undo puts the dragged track back")
            } else {
                check(editing.undoName == before && editing.message != nil, "a drag that cannot get past what is in its way leaves the board as it was")
            }
        }

        // a part dragged, turned and turned over, and the moves undone
        if let footprint = pcb.picture?.footprints.first {
            let at = footprint.position
            await editing.place { $0.moveFootprints([footprint.uuid], by: KiCadPoint(2, 1)) }
            await editing.settled()
            let moved = pcb.picture?.footprints.first { $0.uuid == footprint.uuid }
            check(moved.map { abs($0.position.x - at.x - 2) < 1e-6 && abs($0.position.y - at.y - 1) < 1e-6 } ?? false,
                  "a part dragged moves on the board")
            await editing.place { $0.rotateFootprints([footprint.uuid]) }
            await editing.place { $0.flipFootprints([footprint.uuid]) }
            await editing.settled()
            check(pcb.picture?.footprints.first { $0.uuid == footprint.uuid }?.isOnBack != footprint.isOnBack, "and turns over")
            capture(window, to: directory.appendingPathComponent("66-pcb-placed-by-hand.png"))
            for _ in 0..<3 { editing.undo() }
            await editing.settled()
            let back = pcb.picture?.footprints.first { $0.uuid == footprint.uuid }
            check(back.map { $0.position == at && $0.isOnBack == footprint.isOnBack } ?? false, "undo puts it back")
        }
    }

    private static func finish(_ window: NSWindow) -> Bool {
        window.orderOut(nil)
        window.close()
        print(failures.isEmpty ? "All interaction checks passed." : "\(failures.count) interaction check(s) failed.")
        return failures.isEmpty
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func findCanvas(in view: NSView?) -> CircuitCanvasView? {
        guard let view else { return nil }
        if let canvas = view as? CircuitCanvasView { return canvas }
        for subview in view.subviews {
            if let canvas = findCanvas(in: subview) { return canvas }
        }
        return nil
    }

    static func capture(_ window: NSWindow, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", url.path]
        try? process.run()
        process.waitUntilExit()
    }
}
