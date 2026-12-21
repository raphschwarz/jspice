import Foundation
import CircuitKit

/// An error for the caller (an AI agent): the message says what to fix.
public struct ToolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// One circuit under automated control: building it from netlists or by position, simulating it and measuring it.
/// Every tool takes and returns JSON-compatible values (dictionaries, arrays, strings, numbers, booleans).
///
/// The session can drive a circuit of its own (the `jspice-mcp` server) or a document open in the app, which sets
/// `circuit` before each call and is told about changes through `onChange`.
public final class CircuitSession {
    public var circuit: Circuit {
        didSet { liveSimulator = nil }
    }
    /// Called after a tool changes the circuit, with a short description of the change (for an Undo menu)
    public var onChange: ((Circuit, String) -> Void)?
    /// The simulator kept between `simulate` calls that continue instead of starting over
    private var liveSimulator: Simulator?
    /// GDB servers started on parts (by part index), retargeted as each simulate makes the chips anew
    private var gdbServers: [Int: GDBServer] = [:]
    /// Blocks made with define_block, by name
    private var blocks: [String: BlockDefinition] = [:]
    /// Where the circuit is saved (save_circuit, open_circuit, or the app's window): its board is kept beside it
    public var fileURL: URL?
    /// The app's window, when the session drives one: its board is changed through the window's own link to it
    public weak var boardHost: BoardHost?
    /// The board of the jspice-mcp server's circuit
    var ownBoard: BoardLink?

    public init(circuit: Circuit = Circuit()) {
        self.circuit = circuit
    }

    // MARK: - Tool catalogue

    public struct Tool {
        public let name: String
        public let description: String
        public let inputSchema: [String: Any]
        let run: (CircuitSession, [String: Any]) throws -> Any
    }

    public static let instructions = """
    JSpice is a circuit simulator: a physics harness for designing analog circuits. Typical use: call list_parts to see \
    the parts, their terminals, parameters and real-part models (op-amps such as TL072, OTAs such as LM13700, 555, \
    CD40106, CD4066, JFETs…); build a circuit with build_circuit from a netlist (each part lists which net each of its \
    terminals joins; the net "GND" is ground); then simulate it and read waveforms and measurements, or call \
    frequency_response for filters and amplifiers (small-signal analysis by default). Adjust values with set_parameter or set_model and simulate again. \
    For a feedback loop's stability, break it with a loopProbe part (its "in" on the side that drives, an op-amp's \
    output, its "out" on the side driven) and call loop_gain for its phase and gain margins; impedance gives a node's or \
    a source's impedance against frequency, and stress the parts run past their ratings. To see what a knob does, sweep \
    its "position" (0 to 1) with an ac measure; to hear it turned, give simulate or render_audio "knobs" that move by \
    themselves (a wah's sweep, a filter's). \
    Values accept SI prefixes as strings ("4.7k", "100n", "2.2u", "1meg"). Probes: "V(net)" is a net's voltage, \
    "V(R1)" the voltage across a part, "I(R1)" its current, "P(R1)" its power, "V(U1.out)" a terminal's voltage. \
    Synth circuits can be played: keyboardPitch parts put out 1 V per octave (0 V at C2) and keyboardGate parts a gate, \
    driven by the "keyboard" events of simulate (for example [{"at": 0, "note": "C4"}, {"at": 0.5, "off": true}]) \
    or by a step sequence (set_sequence). Synth chips (vco, vcf, envelope, vca, sampleHold, comparator, divider) model \
    the AS3340, AS3320, AS3310, SSM2164, LF398, LM393 and CD4013 and patch together like modules. \
    A circuit can be made into a block with define_block (its "port" parts are its pins) and used as one part, as often \
    as needed: {"kind": "block", "block": "name", "connections": {...}}. \
    For a printed circuit board, KiCad (10 or later) lays it out: save the circuit, then pcb_create makes its board, a \
    KiCad project beside the circuit's file, with each part on a footprint from KiCad's libraries (pcb_part changes \
    one, pcb_footprints searches them). The board is laid out and routed in KiCad's PCB editor (pcb_open); pcb_update \
    keeps it and the schematic in step both ways, pcb_status says how they stand, pcb_drc checks the design rules and \
    pcb_fabricate makes the Gerbers, drill and assembly files for a board house; pcb_panelize makes a panel of copies \
    of the board, on tabs or V-cuts, with rails, fiducials and tooling holes.
    """

    public static let tools: [Tool] = [
        Tool(name: "list_parts",
             description: "Lists every part kind with its terminals (in order), parameters (with units, defaults and ranges) and the real parts it can behave like (models).",
             inputSchema: schema([:]), run: { session, _ in session.listParts() }),
        Tool(name: "list_examples",
             description: "Lists the built-in example circuits.",
             inputSchema: schema([:]), run: { _, _ in Examples.all.map { ["id": $0.id, "title": $0.title, "summary": $0.summary] } }),
        Tool(name: "load_example",
             description: "Replaces the circuit with a built-in example.",
             inputSchema: schema(["id": string("Example id from list_examples")], required: ["id"]),
             run: { session, arguments in try session.loadExample(arguments) }),
        Tool(name: "new_circuit",
             description: "Starts an empty circuit.",
             inputSchema: schema([:]), run: { session, _ in session.replace(Circuit(), "New Circuit"); return ["ok": true] }),
        Tool(name: "build_circuit",
             description: "Builds a circuit from a netlist and draws it as a tidy schematic (signal flowing left to right, wires, ground symbols, supply flags). Each part has a kind (from list_parts), an optional name, an optional model, parameters, and connections from terminal names to net names. Parts on the same net are connected; \"GND\" is ground. Replaces the circuit unless append is true.",
             inputSchema: schema([
                "parts": ["type": "array", "description": "The parts", "items": partSchema],
                "append": ["type": "boolean", "description": "Add to the present circuit instead of replacing it"],
             ], required: ["parts"]),
             run: { session, arguments in try session.buildCircuit(arguments) }),
        Tool(name: "add_part",
             description: "Adds one part: either by its connections (like a build_circuit part), or at grid positions `a` and `b` ([x, y]) to draw it by hand; terminals that land on the same grid point are connected.",
             inputSchema: schema(partProperties.merging([
                "a": point("First grid point (by position)"),
                "b": point("Second grid point: sets length and direction"),
             ]) { $1 }, required: ["kind"]),
             run: { session, arguments in try session.addPart(arguments) }),
        Tool(name: "add_wire",
             description: "Draws a wire between two grid points.",
             inputSchema: schema(["a": point("Start"), "b": point("End")], required: ["a", "b"]),
             run: { session, arguments in try session.addWire(arguments) }),
        Tool(name: "remove_part",
             description: "Removes a part by name.",
             inputSchema: schema(["part": string("Part name")], required: ["part"]),
             run: { session, arguments in try session.removePart(arguments) }),
        Tool(name: "set_parameter",
             description: "Sets one parameter of a part (see list_parts for the keys).",
             inputSchema: schema([
                "part": string("Part name"), "parameter": string("Parameter key"),
                "value": ["description": "Number, or string with an SI prefix such as \"4.7k\""],
             ], required: ["part", "parameter", "value"]),
             run: { session, arguments in try session.setParameter(arguments) }),
        Tool(name: "set_model",
             description: "Makes a part behave like a real part (for example an op-amp as \"TL072\" or \"LM358\"), setting all of that model's parameters.",
             inputSchema: schema(["part": string("Part name"), "model": string("Model name from list_parts")], required: ["part", "model"]),
             run: { session, arguments in try session.setModel(arguments) }),
        Tool(name: "use_maker_model",
             description: "Runs an op-amp on its maker's own PSpice model in place of JSpice's equations: for one whose model (set_model) is in list_maker_models (TL072, TL074, LM358, OPA2134, OPA1612, OPA1642, OPA1656, OPA1678; LM741 runs TI's UA741, JRC4558 TI's RC4558). The file is downloaded from the maker once and kept. It runs on ideal supplies: ± supply about the op-amp's midpoint, or by default as the breadboard supplies it (± the swing and 1.5 V, or a single supply's 0 V and twice its midpoint). Closer to the part than JSpice's own model and slower to simulate. on false goes back to JSpice's own.",
             inputSchema: schema(["part": string("The op-amp's name"),
                                  "on": ["type": "boolean", "description": "Run the maker's model (default true)"],
                                  "supply": ["type": "number", "description": "± volts about the op-amp's midpoint (optional; 0 for the default)"]],
                                 required: ["part"]),
             run: { session, arguments in try session.useMakerModel(arguments) }),
        Tool(name: "set_switch",
             description: "Opens or closes a switch or push button.",
             inputSchema: schema(["part": string("Part name"), "closed": ["type": "boolean"]], required: ["part", "closed"]),
             run: { session, arguments in try session.setSwitch(arguments) }),
        Tool(name: "set_temperature",
             description: "Sets the temperature the circuit works at, in °C (27 by default, where the parts' parameters are given). Diodes, LEDs and bipolar transistors follow it as in SPICE: their saturation current rises and their junctions drop about 2 mV less per degree, so a bias point drifts as a real one does.",
             inputSchema: schema(["celsius": ["description": "Temperature in °C, -200 to 500"]], required: ["celsius"]),
             run: { session, arguments in try session.setTemperature(arguments) }),
        Tool(name: "map_midi",
             description: "Maps a MIDI controller (control change number 0–119) to a potentiometer, switch or push button, as MIDI Learn does in the app: the pot follows the controller across its travel, a switch or button is on from 64 up. The mapping is saved with the circuit. remove true takes the part's mapping away.",
             inputSchema: schema([
                "part": string("Part name: a potentiometer, switch or push button"),
                "controller": ["type": "integer", "description": "Control change number, 0 to 119"],
                "channel": ["type": "integer", "description": "MIDI channel 1 to 16 (left out: any channel)"],
                "remove": ["type": "boolean", "description": "Forget the part's mapping instead"],
             ], required: ["part"]),
             run: { session, arguments in try session.mapMIDI(arguments) }),
        Tool(name: "set_sequence",
             description: "Sets the step sequencer that plays the circuit's keyboard pitch and gate sources by itself: one step per sixteenth note, each a note or a rest, repeating. It runs on circuit time, in simulate and with sound on in the app. Pass playing false to stop it.",
             inputSchema: schema([
                "steps": ["type": "array", "items": [String: Any](),
                          "description": "Notes, one per step: MIDI numbers (60) or names (\"C4\", \"F#2\"); null or \"-\" is a rest"],
                "tempo": ["type": "number", "description": "Quarter notes per minute (default 120)"],
                "gate": ["type": "number", "description": "Fraction of each step the gate is open (default 0.5)"],
                "playing": ["type": "boolean", "description": "Default true"],
             ], required: ["steps"]),
             run: { session, arguments in try session.setSequence(arguments) }),
        Tool(name: "upload_sketch",
             description: "Compiles an Arduino sketch (C++, as in the Arduino IDE: setup() and loop(), pinMode, digitalWrite, analogRead, analogWrite, delay, millis, Serial, tone…) for a microcontroller part (atmega328p: Arduino Uno, pins d0-d13 and a0-a5; atmega2560: Arduino Mega, d0-d53 and a0-a15; attiny85: pins pb0-pb5, numbered 0-5 in the sketch, no Serial; rp2040: Raspberry Pi Pico at 3.3 V, pins gp0-gp22 and gp26-gp28 (analog A0-A2), numbered as GPIOs in the sketch, LED_BUILTIN on GP25, Serial over USB) and loads the firmware into it; the chip runs it from reset in simulate. Returns the firmware size, or the compiler's errors with sketch line numbers.",
             inputSchema: schema(["part": string("Name of a microcontroller part"), "code": string("The sketch's source")],
                                 required: ["part", "code"]),
             run: { session, arguments in try session.uploadSketch(arguments) }),
        Tool(name: "load_firmware",
             description: "Loads a firmware file a toolchain built into a microcontroller part, as a programmer flashes it: an Intel HEX file (.hex, as avr-objcopy writes and as Mutable Instruments' and 4ms' AVR makefiles leave) or a raw flash image (.bin). The chip runs it from reset in simulate. For an atmega328p part set to another chip (set_parameter chip: 0 ATmega328P, 1 ATmega168, 2 ATmega88) or clock (Hz; Mutable Instruments' modules run at 20 MHz), set those first.",
             inputSchema: schema(["part": string("Name of a microcontroller part"), "path": string("The firmware file's path")],
                                 required: ["part", "path"]),
             run: { session, arguments in try session.loadFirmware(arguments) }),
        Tool(name: "read_serial",
             description: "What a microcontroller has printed on its serial port (Serial.print) in the simulation so far; optionally sends it text, which it receives in the next simulate with continue true.",
             inputSchema: schema(["part": string("Name of a microcontroller part"), "send": string("Text to send to the chip")],
                                 required: ["part"]),
             run: { session, arguments in try session.readSerial(arguments) }),
        Tool(name: "read_bus_trace",
             description: "What went over an STM32 part's buses in the simulation so far, as a logic analyzer on its pins would decode it: each SPI frame (shifted out and in), I2S frame (sent and received, left and right, left-justified in 32 bits), I2C address, byte and stop (with ACK or NACK), USART byte, with its time. STM32 parts in simulate keep their last 8192. Returns the latest `limit` (200 by default), optionally only one bus's (SPI2, I2S2, I2C1, USART3...) and only from a time on.",
             inputSchema: schema(["part": string("Name of an STM32 part"), "bus": string("Only this bus: SPI1, I2S2, I2C2, USART1..."),
                                  "since": ["type": "number", "description": "Only from this simulation time on, in seconds"],
                                  "limit": ["type": "integer", "description": "At most this many, the latest (200 by default)"]],
                                 required: ["part"]),
             run: { session, arguments in try session.readBusTrace(arguments) }),
        Tool(name: "read_chip_state",
             description: "An STM32 part's state as its firmware has set it up: what each pin carries now (a GPIO input or output, an analog input, or a bus signal such as SPI2's SCK, by the pin's alternate function), its clock, how often it reset itself (watchdog, SYSRESETREQ), and what the firmware has reached that the model does not run.",
             inputSchema: schema(["part": string("Name of an STM32 part")], required: ["part"]),
             run: { session, arguments in try session.readChipState(arguments) }),
        Tool(name: "gdb_server",
             description: "Starts (or stops) a GDB server for an STM32 part, as a debug probe's server: arm-none-eabi-gdb firmware.elf -ex \"target extended-remote localhost:3333\" then debugs its firmware (breakpoints, stepping, registers, memory, load, monitor reset). The chip runs only within simulate (with continue true to go on): a continue or step in GDB waits for it. Call simulate first, so the chip exists.",
             inputSchema: schema(["part": string("Name of an STM32 part"), "port": ["type": "integer", "description": "TCP port on localhost (3333 by default)"],
                                  "stop": ["type": "boolean", "description": "Stop the part's server"]],
                                 required: ["part"]),
             run: { session, arguments in try session.gdbServer(arguments) }),
        Tool(name: "install_chip_support",
             description: "Downloads and installs what compiling sketches takes, if it is not installed yet: for avr (the Uno, Mega and ATtiny85) avr-gcc and the Arduino AVR core, about 40 MB from Arduino's package index; for rp2040 (the Pico) arm-none-eabi-gcc and arduino-pico, about 240 MB from arduino-pico's index.",
             inputSchema: schema(["family": string("avr (the default) or rp2040")]),
             run: { session, arguments in try session.installChipSupport(arguments) }),
        Tool(name: "describe_circuit",
             description: "Describes the circuit: every part with its kind, model, parameters and the node (and net names) of each terminal, plus any problems that keep it from being simulated.",
             inputSchema: schema([:]), run: { session, _ in session.describe() }),
        Tool(name: "simulate",
             description: "Runs a transient simulation from rest (or continues the last one) and returns the probed waveforms, each with min, max, mean, RMS, peak-to-peak, final value and estimated frequency.",
             inputSchema: schema([
                "duration": ["description": "Seconds of circuit time to simulate (number or SI string)"],
                "probes": ["type": "array", "items": ["type": "string"],
                           "description": "What to record: \"V(net)\", \"V(part)\", \"I(part)\", \"P(part)\", \"R(part)\" or \"V(part.terminal)\""],
                "time_step": ["description": "Time step in seconds; default: chosen from the circuit's time constants"],
                "points": ["type": "integer", "description": "Samples returned per probe (default 200)"],
                "continue": ["type": "boolean", "description": "Continue from the end of the last simulation instead of starting from rest"],
                "keyboard": ["type": "array", "items": ["type": "object"],
                             "description": "Notes to play on the circuit's keyboard pitch and gate sources, in time order: {\"at\": seconds, \"note\": 60 or \"C4\"} presses a key (the newest key sounds), {\"at\": seconds, \"off\": true} releases all keys. The pitch stays on the last note after release."],
                "knobs": ["type": "array", "items": ["type": "object"],
                          "description": "Knobs that move back and forth by themselves while it runs, as a foot rocks a wah pedal: [{\"part\": \"WAH\", \"period\": 2, \"low\": 0, \"high\": 1}] turns the pot WAH (a pot inside a block: \"BLOCK KNOB\") from low to high and back once every period seconds, slowing at each end, starting at low (defaults 2 s, 0 and 1). The knobs move every millisecond of circuit time."],
             ], required: ["duration", "probes"]),
             run: { session, arguments in try session.simulate(arguments) }),
        Tool(name: "measure",
             description: "The present value of every net voltage and every part's voltage, current and power, at the end of the last simulation.",
             inputSchema: schema([:]), run: { session, _ in session.measure() }),
        Tool(name: "frequency_response",
             description: "Gain and phase from a source to a probe over a range of frequencies. method \"ac\" (the default) is small-signal analysis, as SPICE's .ac: the circuit settles from rest with the source held at its offset, is linearised there, and the response is solved exactly at every frequency in a moment. method \"transient\" drives an AC voltage source with its own amplitude and measures each frequency by simulating until steady, so it includes clipping and other effects of large signals, but takes much longer. The result lists each frequency's gain and phase, the peak, and where the gain crosses 3 dB below the peak.",
             inputSchema: schema([
                "source": string("Name of the source driving the circuit: any voltage or current source for ac, an AC voltage source for transient"),
                "output": string("Probe for the output: \"V(net)\", \"V(part)\" or \"V(part.terminal)\" (transient also takes I, P and R)"),
                "method": string("ac (default) or transient"),
                "start": ["description": "Lowest frequency in Hz (default 10)"],
                "stop": ["description": "Highest frequency in Hz (default 100k)"],
                "points_per_decade": ["type": "integer", "description": "Default 20 for ac, 5 for transient"],
                "frequencies": ["type": "array", "items": ["type": "number"], "description": "Explicit frequencies instead of start/stop"],
                "settle": ["description": "ac: seconds the circuit runs from rest to settle before it is linearised (default: five of its slowest time constants)"],
             ], required: ["source", "output"]),
             run: { session, arguments in try session.frequencyResponse(arguments) }),
        Tool(name: "sweep",
             description: "Steps one parameter of one part through a list of values (or from start to stop) and measures the circuit at each: how a filter's corner follows a capacitor, a bias point follows a resistor, a fuzz's gain follows its pot. Returns a row of measurements per value.",
             inputSchema: schema([
                "part": string("Part name"),
                "parameter": string("Parameter key from list_parts, for example \"resistance\" or \"position\""),
                "values": ["type": "array", "items": [String: Any](), "description": "The values (numbers or strings with SI prefixes)"],
                "start": ["description": "First value, when not giving values"],
                "stop": ["description": "Last value"],
                "points": ["type": "integer", "description": "How many values from start to stop (default 11, at most 100)"],
                "logarithmic": ["type": "boolean", "description": "Even ratios instead of even steps (default: true when stop is ten times start or more)"],
                "measure": ["type": "object", "description": "What to measure on each circuit: {\"type\": \"ac\", \"source\": \"VIN\", \"output\": \"V(out)\", \"frequencies\": [100, 1000]} (small-signal gain and phase, with the peak and the -3 dB corner when there are three or more frequencies), {\"type\": \"op\", \"probes\": [\"V(out)\", \"I(Q1)\"]} (the operating point it settles to), or {\"type\": \"transient\", \"duration\": 0.1, \"skip\": 0.05, \"probes\": [\"V(out)\"]} (min, max, mean, RMS, peak-to-peak and frequency after skip seconds). Each may give settle (seconds)."],
             ], required: ["part", "parameter", "measure"]),
             run: { session, arguments in try session.sweep(arguments) }),
        Tool(name: "optimize",
             description: "Finds part values that meet targets: a downhill simplex (Nelder-Mead) search over the parameters given, each within its range (on a log scale for values that span decades), measuring the circuit at each try. Targets: {\"metric\": \"corner_hz\", \"value\": 1000} to hit a value, {\"metric\": \"gain_db@1000\", \"min\": 19, \"max\": 21} to stay in a range, or {\"metric\": \"V(out) rms\", \"goal\": \"maximize\"}; each may have a weight. Errors are relative, except in dB and degrees, which count as they are. series 12, 24 or 96 then moves resistors, capacitors and inductors to E12, E24 or E96 values, trying the neighbours of each. The result is applied to the circuit unless apply is false.",
             inputSchema: schema([
                "parameters": ["type": "array", "items": ["type": "object"], "description": "What to change: [{\"part\": \"C1\", \"parameter\": \"capacitance\", \"min\": \"1n\", \"max\": \"10u\"}], with log true or false (default: true when max is ten times min or more)"],
                "measure": ["type": "object", "description": "What to measure on each circuit: {\"type\": \"ac\", \"source\": \"VIN\", \"output\": \"V(out)\", \"frequencies\": [100, 1000]} (small-signal gain and phase, with the peak and the -3 dB corner when there are three or more frequencies), {\"type\": \"op\", \"probes\": [\"V(out)\", \"I(Q1)\"]} (the operating point it settles to), or {\"type\": \"transient\", \"duration\": 0.1, \"skip\": 0.05, \"probes\": [\"V(out)\"]} (min, max, mean, RMS, peak-to-peak and frequency after skip seconds). Each may give settle (seconds)."],
                "targets": ["type": "array", "items": ["type": "object"], "description": "What to achieve, by the measurements' names"],
                "evaluations": ["type": "integer", "description": "Most measurements to make (default 150, at most 1000)"],
                "series": ["type": "integer", "description": "12, 24 or 96: end on standard values"],
                "apply": ["type": "boolean", "description": "Set the values found in the circuit (default true)"],
             ], required: ["parameters", "measure", "targets"]),
             run: { session, arguments in try session.optimize(arguments) }),
        Tool(name: "monte_carlo",
             description: "Tolerance analysis: measures many copies of the circuit, each with its parts' values drawn within their tolerances (normally distributed, three standard deviations at the tolerance), as a batch built from real parts would come out. Resistors vary ±5 %, capacitors and inductors ±10 %, transistors' gain ±30 % and JFETs ±20 % unless told otherwise. Returns, for each measurement, its nominal value and the spread: mean, standard deviation, minimum, maximum, and the 5th and 95th percentiles, and which run went furthest each way.",
             inputSchema: schema([
                "runs": ["type": "integer", "description": "How many copies (default 50, at most 500)"],
                "seed": ["type": "integer", "description": "Seed of the random draws, to repeat an analysis exactly (default 1)"],
                "tolerances": ["type": "object", "description": "± fractions by kind: resistors, capacitors, inductors, transistor_gain, fets; and parts: {\"R1\": 0.001} for single parts"],
                "measure": ["type": "object", "description": "What to measure on each circuit: {\"type\": \"ac\", \"source\": \"VIN\", \"output\": \"V(out)\", \"frequencies\": [100, 1000]} (small-signal gain and phase, with the peak and the -3 dB corner when there are three or more frequencies), {\"type\": \"op\", \"probes\": [\"V(out)\", \"I(Q1)\"]} (the operating point it settles to), or {\"type\": \"transient\", \"duration\": 0.1, \"skip\": 0.05, \"probes\": [\"V(out)\"]} (min, max, mean, RMS, peak-to-peak and frequency after skip seconds). Each may give settle (seconds)."],
             ], required: ["measure"]),
             run: { session, arguments in try session.monteCarlo(arguments) }),
        Tool(name: "dc_sweep",
             description: "DC sweep, as SPICE's .dc: steps a source's voltage or current, a resistor's resistance, another part's parameter or the temperature from start to stop, and solves the circuit at DC at each value (capacitors open, inductors shorted, signal sources at rest: a sine at its offset, a square wave at its low level; microcontrollers do not run). Each point starts from the solution of the one before, so a circuit with hysteresis is traced in the sweep's direction. A second axis (\"second\") repeats the sweep at each of its values, one curve each: a transistor's output characteristics, VCE swept at several base currents. Returns each probe's value at every point, curve by curve, with its least and greatest. keep true saves the sweep with the circuit: the app's sweep panel plots it, and export_spice writes it as a .dc line (import_spice reads one).",
             inputSchema: schema([
                "part": string("The part stepped: a DC voltage or current source, a resistor (or any part, with parameter); \"TEMP\" for the temperature in °C"),
                "parameter": string("The part's parameter to step when it is not the part's own value (a source's voltage or current, an AC source's offset, a resistor's resistance, a potentiometer's position): a key from list_parts"),
                "start": ["description": "First value"],
                "stop": ["description": "Last value (the sweep runs towards it, up or down)"],
                "step": ["description": "From each value to the next"],
                "second": ["type": "object", "description": "A second axis around the first: {\"part\": \"IB\", \"start\": \"10u\", \"stop\": \"50u\", \"step\": \"10u\"} (part, parameter, start, stop and step as the first's)"],
                "probes": ["type": "array", "items": ["type": "string"], "description": "What to read at each point: \"V(net)\", \"V(part)\", \"V(part.terminal)\", \"I(part)\", \"P(part)\""],
                "keep": ["type": "boolean", "description": "Save the sweep with the circuit (default false)"],
             ], required: ["part", "start", "stop", "step", "probes"]),
             run: { session, arguments in try session.dcSweep(arguments) }),
        Tool(name: "noise",
             description: "Noise analysis, as SPICE's .noise: the circuit settles from rest (its input source held still), is linearised, and every resistor's thermal noise (4kT/R), junction's shot noise (2qI), field-effect transistor's channel noise, tube's and op-amp's input noise (TL072 18 nV/√Hz, NE5532 5, LM358 40) is carried to the output, with the flicker (1/f) noise of the diodes and transistors whose models give it (kf and af, as SPICE's KF and AF). Returns the output's noise density at each frequency, the same referred to the input source (divided by the gain from it), the total RMS noise over the band, and the parts it comes from, loudest first.",
             inputSchema: schema([
                "output": string("Probe for the output: \"V(net)\", \"V(part)\" or \"V(part.terminal)\""),
                "source": string("The input source, for input-referred noise (default: the circuit's signal source)"),
                "start": ["description": "Lowest frequency in Hz (default 20)"],
                "stop": ["description": "Highest frequency in Hz (default 20k)"],
                "points_per_decade": ["type": "integer", "description": "Default 20"],
                "settle": ["description": "Seconds the circuit runs from rest to settle before it is linearised (default: five of its slowest time constants)"],
             ], required: ["output"]),
             run: { session, arguments in try session.noise(arguments) }),
        Tool(name: "loop_gain",
             description: "Stability of a feedback loop: its loop gain T (the return ratio) at a loopProbe part, by small-signal analysis around the operating point the circuit settles to, with Middlebrook's double injection (a voltage injected in series at the probe and a current injected into it, which together are exact with loading on both sides). The probe's \"in\" must face the side that drives the loop (an op-amp's output), its \"out\" the side driven (the feedback network); in the built circuit it is a link. Returns T's gain and phase at each frequency, the crossover (where |T| falls through 1: the loop's bandwidth), the phase margin there (45° or more settles without much ringing; under 0 oscillates), the gain margin where T's phase reaches -180° (6 dB or more is comfortable), and every crossing.",
             inputSchema: schema([
                "probe": string("Name of the loopProbe part (default: the circuit's only one)"),
                "start": ["description": "Lowest frequency in Hz (default 1)"],
                "stop": ["description": "Highest frequency in Hz (default 10 MHz)"],
                "points_per_decade": ["type": "integer", "description": "Default 20"],
                "settle": ["description": "Seconds the circuit runs from rest to settle before it is linearised (default: five of its slowest time constants)"],
             ], required: []),
             run: { session, arguments in try session.loopGain(arguments) }),
        Tool(name: "impedance",
             description: "Impedance against frequency, by small-signal analysis around the operating point the circuit settles to, every source at rest (voltage sources shorted, current sources open): between a node (or a part's two terminals) and ground, as a 1 A test current into it sees it (an amplifier's output impedance, a filter node's), or what a source sees looking into the circuit (its input impedance). Returns magnitude, phase, resistance and reactance at each frequency, and where the magnitude is least and greatest.",
             inputSchema: schema([
                "at": string("Where: \"V(net)\", \"V(part.terminal)\" (to ground) or \"V(part)\" (across a part)"),
                "source": string("Instead of at: a voltage or current source, for the impedance it drives (the circuit's input impedance)"),
                "start": ["description": "Lowest frequency in Hz (default 10)"],
                "stop": ["description": "Highest frequency in Hz (default 100k)"],
                "points_per_decade": ["type": "integer", "description": "Default 20"],
                "settle": ["description": "Seconds the circuit runs from rest to settle before it is linearised (default: five of its slowest time constants)"],
             ], required: []),
             run: { session, arguments in try session.impedance(arguments) }),
        Tool(name: "stress",
             description: "Part stress, as a smoke test: simulates the circuit from rest and checks every rated part against its ratings over the run: each resistor's average power against its ratedPower (a quarter watt unless set), each lamp's against its ratedPower, each capacitor's largest voltage against its ratedVoltage (only where set), and each diode and LED reversed past its model's breakdown voltage (BV). Returns the parts past their ratings, every check with its load (worst over rating, the most loaded first), and the parts that take the most power. Set ratings with set_parameter (ratedPower, ratedVoltage).",
             inputSchema: schema([
                "duration": ["description": "Seconds to simulate (default: five of the circuit's slowest time constants, at least 50 ms)"],
                "skip": ["description": "Seconds from the start not checked, for a circuit's power-up (default 0)"],
             ], required: []),
             run: { session, arguments in try session.stress(arguments) }),
        Tool(name: "spectrum",
             description: "The spectrum of a probe's signal, as a spectrum analyser shows it: the circuit runs from rest for settle seconds, then its signal is recorded for duration seconds and analysed (Hann window, FFT). Returns the fundamental, total harmonic distortion (THD, the RMS of harmonics 2 to 10 over the fundamental), each harmonic's frequency and level, the strongest other peaks, and the signal's RMS and mean. Keyboard events play as in simulate.",
             inputSchema: schema([
                "probe": string("What to analyse: \"V(net)\", \"V(part)\", \"I(part)\"…"),
                "duration": ["description": "Seconds recorded for the analysis (default 0.5); the resolution is 1 / duration"],
                "settle": ["description": "Seconds run first and not analysed, so the circuit settles (default 0.2)"],
                "max_frequency": ["description": "Highest frequency of interest in Hz (default 20k); sets the time step"],
                "keyboard": ["type": "array", "items": ["type": "object"], "description": "Notes to play, as in simulate"],
             ], required: ["probe"]),
             run: { session, arguments in try session.spectrum(arguments) }),
        Tool(name: "set_audio_input",
             description: "Gives an audio input part (kind \"audioInput\", a voltage source that plays a sound) a WAV file to play: 8 to 32-bit PCM or float, any sample rate, mixed to mono, up to a minute. Its level parameter is the peak voltage of full scale (0.5 V by default, about a guitar's), offset is added, and loop plays it over and over. Without a path it plays the built-in guitar riff.",
             inputSchema: schema([
                "part": string("Name of the audio input part"),
                "path": string("WAV file to play (left out: the built-in guitar riff)"),
                "level": ["description": "Volts at full scale"],
                "loop": ["type": "boolean", "description": "Play it over and over (default true)"],
             ], required: ["part"]),
             run: { session, arguments in try session.setAudioInput(arguments) }),
        Tool(name: "render_audio",
             description: "Simulates the circuit for a while and writes what a part hears, the speaker by default, to a WAV file (24-bit mono), as the app's speaker would play it: the voltage across it, divided by its full scale, without DC and softly limited above full scale. Audio inputs play their sounds, keyboard events play the keyboard sources and knobs given motions move. Returns the peak level (1 is full scale) and the fraction of samples that clipped.",
             inputSchema: schema([
                "path": string("WAV file to write"),
                "duration": ["description": "Seconds of sound (at most 120)"],
                "output": string("Part whose voltage is the sound (default: the speaker)"),
                "sample_rate": ["description": "Samples per second (default 48000)"],
                "full_scale": ["description": "Volts that make full scale (default: the speaker's full scale parameter, or 1 V for other parts)"],
                "keyboard": ["type": "array", "items": ["type": "object"], "description": "Notes to play, as in simulate"],
                "knobs": ["type": "array", "items": ["type": "object"], "description": "Knobs moving back and forth by themselves, as in simulate"],
             ], required: ["path", "duration"]),
             run: { session, arguments in try session.renderAudio(arguments) }),
        Tool(name: "define_block",
             description: "Makes a block: a circuit used as one part (a subcircuit). Its parts are a netlist as in build_circuit, with \"port\" parts as its pins: {\"kind\": \"port\", \"name\": \"in\", \"connections\": {\"net\": \"in\"}} makes a pin named in on the net in. Ports go on the left of the block (inputs) or the right (outputs): by their side parameter (1 left, 2 right), or if it is left out, on the right when a part's output drives the port's net or the port's name contains \"out\". Net labels inside a block are its own; GND is shared. Then use it in build_circuit or add_part as {\"kind\": \"block\", \"block\": \"name\", \"connections\": {\"in\": \"...\", \"out\": \"...\"}}; each use is a copy with its own state. save true also keeps it in the block library, where the app's library shows it.",
             inputSchema: schema([
                "name": string("The block's name"),
                "parts": ["type": "array", "description": "Its parts, ports included", "items": partSchema],
                "save": ["type": "boolean", "description": "Also save it in the block library"],
             ], required: ["name", "parts"]),
             run: { session, arguments in try session.defineBlock(arguments) }),
        Tool(name: "list_blocks",
             description: "Lists the blocks that can be used: those made with define_block in this session and those in the block library, with their pins.",
             inputSchema: schema([:]), run: { session, _ in session.listBlocks() }),
        Tool(name: "import_spice",
             description: "Replaces the circuit with a SPICE netlist, drawn as a tidy schematic: R, C, L, V and I (DC, SIN, PULSE; a 0 V source becomes an ammeter), D, Q, M (level 1), J (N-channel) with their .model parameters, K (two coupled inductors become a transformer) and X with .subckt (subcircuits become blocks). The first line is the title, as in SPICE; M is milli and MEG mega. Returns what was left out.",
             inputSchema: schema([
                "netlist": string("The netlist's text"),
                "path": string("Or a file to read it from"),
             ]),
             run: { session, arguments in try session.importSpice(arguments) }),
        Tool(name: "import_model",
             description: "Imports a maker's SPICE model file (an op-amp's .lib or .mod from its maker's site, as downloaded): one of its subcircuits becomes a block in the block library, its pins named as the file names them, with the file's provenance (its name, SHA-256 and the comment lines it starts with, where makers give the part, revision and terms). A model with five pins is measured as an op-amp (pins in a model's usual order: +in, -in, V+, V-, out) at ±supply: input offset, supply current, open-loop gain, unity-gain frequency and phase margin, slew rate and output swing, to set beside its datasheet. Then use it as {\"kind\": \"block\", \"block\": \"name\", ...}.",
             inputSchema: schema([
                "path": string("The model file"),
                "part": string("Or a part JSpice knows where to download from its maker (list_maker_models), instead of a file"),
                "subcircuit": string("Which subcircuit (optional; the file's first)"),
                "url": string("Where it was downloaded from, kept with it (optional)"),
                "measure": ["type": "boolean", "description": "Measure it as an op-amp (default: when it has five pins)"],
                "supply": ["type": "number", "description": "The supplies for measuring, ± volts (default 15)"],
             ]),
             run: { session, arguments in try session.importModel(arguments) }),
        Tool(name: "list_maker_models",
             description: "The parts whose models JSpice knows where to download from their makers, with each file's revision and SHA-256, the datasheet its figures are checked against, what the model is known to get wrong, and the built-in op-amp models that can run it (use_maker_model). Import one as a block with import_model {\"part\": ...}.",
             inputSchema: schema([:]),
             run: { _, _ in
                 MakerModelCatalog.models.map { m -> [String: Any] in
                     ["part": m.part, "maker": m.maker, "summary": m.summary, "archive": m.archive.absoluteString, "file": m.file,
                      "built_in_models": ElementKind.opAmp.models.map(\.name).filter { MakerModelCatalog.model(forBuiltIn: $0)?.part == m.part },
                      "sha256": m.sha256, "revision": m.revision, "datasheet": m.datasheet, "datasheet_url": m.datasheetURL.absoluteString,
                      "notes": m.notes]
                 }
             }),
        Tool(name: "export_spice",
             description: "The circuit as a SPICE deck for ngspice or LTspice, with JSpice's own device equations: its parts by net, .model lines, op-amps and tubes as behavioural sources, transformers as coupled inductors, blocks as subcircuits, and a .tran analysis. Parts with no SPICE element (chips, microcontrollers) are named in comments. Writes it to path if given.",
             inputSchema: schema(["path": string("File to write (optional)")]),
             run: { session, arguments in try session.exportSpice(arguments) }),
        Tool(name: "export_kicad",
             description: "The circuit as a KiCad netlist (KiCad 6 and later), to lay out a printed circuit board in KiCad's PCB editor (File > Import > Netlist): the parts as the breadboard has them, op-amps and gates packed into their chips with the supplies they need, each on a through-hole footprint from KiCad's libraries with its pads numbered as KiCad numbers them (transistors in their pinout's order, diodes' and LEDs' cathode on pad 1, electrolytics' + on the higher DC voltage); supplies, sources, speakers, switches and modules on pin headers. Returns the parts left for KiCad's footprint assignment. Writes it to path if given.",
             inputSchema: schema(["path": string("File to write, usually ending .net (optional)")]),
             run: { session, arguments in try session.exportKiCad(arguments) }),
        Tool(name: "capture_schematic",
             description: "Reads a schematic drawing (a PNG, JPEG, HEIC or TIFF photo or scan, or the first page of a PDF) into the circuit, replacing it: Claude reads the drawing, with its text labels found on the page as hints, and writes the netlist; JSpice builds it, sends back anything that does not build for another look, and draws it as a tidy schematic. Returns the circuit with the reader's notes and the parts it was unsure of: check those against the drawing. Needs ANTHROPIC_API_KEY in the server's environment. You can also read a drawing yourself and call build_circuit.",
             inputSchema: schema(["path": string("The drawing's file"),
                                  "hint": string("Anything that helps read it (optional): \"the op-amps are TL072\", \"ignore the power section\"")],
                                 required: ["path"]),
             run: { session, arguments in try session.captureSchematic(arguments) }),
        Tool(name: "breadboard",
             description: "The circuit laid out on white solderless breadboards, full size (830 points, 63 columns), half size (400 points, 30 columns) or mini (170 points, 17 columns, no rails: the supplies on strips), as many side by side as it needs (strips a–e and f–j, a + and − rail top and bottom): each part's legs and the hole each goes in (a1…j63, or a rail), chips straddling the channel with pin 1 bottom left and their units packed into as few packages as possible, transistors' legs in datasheet order with the flat face towards you, electrolytics' + leg on the higher DC voltage, the jumper wires, the rails' nets, and what is wired from off the board (supplies, sources, speakers). Checked: problems lists anything the board would connect differently from the schematic (empty when it matches).",
             inputSchema: schema(["size": string("\"full\" (830 points, the default), \"half\" (400 points) or \"mini\" (170 points, no rails)")]),
             run: { session, arguments in try session.breadboard(arguments) }),
        Tool(name: "stripboard",
             description: "The circuit laid out on stripboard (Veroboard: as many copper strips as the circuit needs, lettered from A at the top, holes numbered from 1 at the left): the supplies' strips (the main positive supply on A, ground on the bottom strip, a second supply above it), each part standing across the strips with its legs' holes (\"C12\"), chips straddling a cut with pin 1 top left, transistors' legs down one column in datasheet order with the flat face to the left, the holes where the strips must be cut, the wire links, and what is wired from off the board (pots and switches on the panel, by their lugs; supplies, sockets). Checked: problems lists anything the board would connect differently from the schematic.",
             inputSchema: schema([:]), run: { session, _ in session.stripboard() }),
        Tool(name: "perfboard",
             description: "The circuit laid out on perfboard (a copper pad round each hole, nothing joining them; rows lettered from A at the top, holes numbered from 1 at the left): the parts placed as on stripboard, and trails on the copper side, each a row of pads joined from one hole to another by tinned copper wire (or solder, for neighbours), where stripboard would have a piece of strip; the wire links on the parts' side, and what is wired from off the board. Checked: problems lists anything the board would connect differently from the schematic.",
             inputSchema: schema([:]), run: { session, _ in session.perfboard() }),
        Tool(name: "board_sheet",
             description: "A printable build sheet: the board laid out as an SVG drawing at its true size (holes 0.1 in apart, with a ruler of ten holes to check the print's scale), each part in its holes with its name, the strips and cuts, trails, links or jumpers, what is wired from off the board, and under it the parts with their holes, the bill of materials and the notes. Print it at 100 %; a stripboard's or perfboard's can be laid over the board. Writes it to path if given, else returns it.",
             inputSchema: schema(["board": string("\"breadboard\" (default), \"half_breadboard\", \"mini_breadboard\", \"stripboard\" or \"perfboard\""),
                                  "path": string("File to write, usually ending .svg (optional)")]),
             run: { session, arguments in try session.boardSheet(arguments) }),
        Tool(name: "bom",
             description: "The bill of materials for building the circuit: each part as bought (values, electrolytics' voltage ratings from the operating point, chips by package, transistors with their leg order), how many, and which parts of the schematic they are; plus the wires and what is wired from off the board. For a full-size breadboard by default, a half-size one, a stripboard or a perfboard (with the board, chip sockets and wire).",
             inputSchema: schema(["board": string("\"breadboard\" (default), \"half_breadboard\", \"mini_breadboard\", \"stripboard\" or \"perfboard\"")]),
             run: { session, arguments in try session.billOfMaterials(arguments) }),
        Tool(name: "save_circuit",
             description: "Saves the circuit as a .jspice file the JSpice app can open.",
             inputSchema: schema(["path": string("File path")], required: ["path"]),
             run: { session, arguments in try session.save(arguments) }),
        Tool(name: "tidy_up",
             description: "Redraws the circuit as a tidy schematic, as a person would draw it: signal flowing left to right, parts to ground hanging below, feedback over op-amps, wires instead of labels. Connections, values and scopes are kept.",
             inputSchema: schema([:]), run: { session, _ in try session.tidyUp() }),
        Tool(name: "open_circuit",
             description: "Opens a .jspice file.",
             inputSchema: schema(["path": string("File path")], required: ["path"]),
             run: { session, arguments in try session.open(arguments) }),
    ] + pcbTools + routingTools + schematicTools

    public func call(_ name: String, arguments: [String: Any]) throws -> Any {
        guard let tool = Self.tools.first(where: { $0.name == name }) else { throw ToolError("Unknown tool \(name)") }
        return try tool.run(self, arguments)
    }

    // MARK: - Schemas

    static func schema(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        var result: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { result["required"] = required }
        return result
    }

    static func string(_ description: String) -> [String: Any] { ["type": "string", "description": description] }

    static func point(_ description: String) -> [String: Any] {
        ["type": "array", "items": ["type": "integer"], "minItems": 2, "maxItems": 2, "description": description]
    }

    static let partProperties: [String: Any] = [
        "kind": string("Part kind from list_parts, for example \"resistor\", \"opAmp\", \"ota\", \"timer555\""),
        "name": string("Unique name such as \"R1\"; generated if left out"),
        "model": string("Real part to behave like, from list_parts (for example \"TL072\")"),
        "params": ["type": "object", "description": "Parameter values by key (numbers, or strings with SI prefixes)"],
        "connections": ["type": "object", "description": "Terminal name to net name, for example {\"plus\": \"in\", \"minus\": \"GND\"}"],
        "flipped": ["type": "boolean", "description": "Mirror the part (transistors, op-amps…)"],
        "block": string("For kind \"block\": the name of a block made with define_block or saved in the block library; its terminals are its ports"),
    ]

    static let partSchema: [String: Any] = schema(partProperties, required: ["kind"])

    // MARK: - Argument helpers

    static func number(_ value: Any?, _ what: String) throws -> Double? {
        guard let value else { return nil }
        if let text = value as? String {
            guard let parsed = SI.parse(text) else { throw ToolError("\(what): can't read \"\(text)\" as a number") }
            return parsed
        }
        if let number = value as? NSNumber { return number.doubleValue }
        throw ToolError("\(what) should be a number")
    }

    /// A value a parameter can take: finite, one of its settings where it picks one, positive for a resistance,
    /// capacitance, inductance or frequency, and a fraction for a position. Beyond that a value may go past the
    /// inspector's slider (a current source may run backwards, a supply be negative).
    private static func checked(_ value: Double, _ spec: ParamSpec) throws -> Double {
        guard value.isFinite else { throw ToolError("\(spec.key) should be a finite number") }
        if !spec.choices.isEmpty, !spec.choices.contains(where: { $0.value == value }) {
            throw ToolError("\(spec.key) should be one of " + spec.choices.map { "\(SI.trimmed($0.value, digits: 3)) (\($0.name))" }.joined(separator: ", "))
        }
        if ["resistance", "capacitance", "inductance", "frequency"].contains(spec.key) && value <= 0 {
            throw ToolError("\(spec.key) should be positive")
        }
        if spec.key == "position" && !(0...1).contains(value) { throw ToolError("position should be from 0 to 1") }
        return value
    }

    static func text(_ arguments: [String: Any], _ key: String) throws -> String {
        guard let value = arguments[key] as? String, !value.isEmpty else { throw ToolError("Missing \"\(key)\"") }
        return value
    }

    private static func gridPoint(_ value: Any?, _ what: String) throws -> GridPoint? {
        guard let value else { return nil }
        guard let array = value as? [Any], array.count == 2,
              let x = (array[0] as? NSNumber)?.doubleValue, let y = (array[1] as? NSNumber)?.doubleValue,
              abs(x) <= 100_000, abs(y) <= 100_000 else {
            throw ToolError("\(what) should be [x, y] with whole numbers within ±100000")
        }
        return GridPoint(Int(x.rounded()), Int(y.rounded()))
    }

    func index(ofPart name: String) throws -> Int {
        guard let index = circuit.elements.firstIndex(where: { $0.name == name && $0.kind != .netLabel }) else {
            let names = circuit.elements.filter { ![.wire, .ground, .netLabel, .text].contains($0.kind) }.map(\.name)
            throw ToolError("No part named \(name). Parts: \(names.joined(separator: ", "))")
        }
        return index
    }

    private static func kind(_ value: Any?) throws -> ElementKind {
        guard let name = value as? String else { throw ToolError("Missing \"kind\"") }
        if let kind = ElementKind(rawValue: name) { return kind }
        if let kind = ElementKind.allCases.first(where: {
            $0.rawValue.lowercased() == name.lowercased() || $0.displayName.lowercased() == name.lowercased()
        }) {
            return kind
        }
        throw ToolError("Unknown kind \(name). Kinds: \(ElementKind.allCases.map(\.rawValue).joined(separator: ", "))")
    }

    /// Parameters for a part: its model's values, then the given ones
    private static func parameters(kind: ElementKind, model: Any?, params: Any?) throws -> [String: Double] {
        var result: [String: Double] = [:]
        if let modelName = model as? String {
            guard let model = kind.model(named: modelName) else {
                let names = kind.models.map(\.name)
                throw ToolError(names.isEmpty ? "\(kind.rawValue) has no models"
                                              : "\(kind.rawValue) has no model \(modelName); models: \(names.joined(separator: ", "))")
            }
            result = model.values
        }
        if let params = params as? [String: Any] {
            for (key, value) in params {
                guard let spec = kind.params.first(where: { $0.key == key }) else {
                    throw ToolError("\(kind.rawValue) has no parameter \(key); parameters: \(kind.params.map(\.key).joined(separator: ", "))")
                }
                result[key] = try number(value, key).map { try checked($0, spec) }
            }
        } else if params != nil {
            throw ToolError("\"params\" should be an object")
        }
        return result
    }

    private func netlistPart(_ arguments: [String: Any]) throws -> NetlistPart {
        let kind = try Self.kind(arguments["kind"])
        var connections: [String: String] = [:]
        if let given = arguments["connections"] as? [String: Any] {
            for (terminal, net) in given {
                guard let net = net as? String else { throw ToolError("Net names should be strings (terminal \(terminal))") }
                connections[terminal] = net
            }
        }
        var part = NetlistPart(kind: kind, name: arguments["name"] as? String ?? "",
                               params: try Self.parameters(kind: kind, model: arguments["model"], params: arguments["params"]),
                               flipped: arguments["flipped"] as? Bool ?? false, connections: connections)
        if kind == .block {
            guard let name = arguments["block"] as? String, !name.isEmpty else {
                throw ToolError("A block part needs \"block\": the name of a block (see list_blocks)")
            }
            guard let block = self.block(named: name) else {
                throw ToolError("No block named \(name); blocks: \(availableBlocks().map(\.name).joined(separator: ", "))")
            }
            part.block = block
        }
        return part
    }

    /// Blocks made in this session, then those in the block library, then those already used in the circuit
    private func availableBlocks() -> [BlockDefinition] {
        var found = Array(blocks.values).sorted { $0.name < $1.name }
        var names = Set(found.map { $0.name.lowercased() })
        for block in BlockLibrary.all() + circuit.elements.compactMap(\.block) where !names.contains(block.name.lowercased()) {
            found.append(block)
            names.insert(block.name.lowercased())
        }
        return found
    }

    private func block(named name: String) -> BlockDefinition? {
        availableBlocks().first { $0.name.lowercased() == name.lowercased() }
    }

    func defineBlock(_ arguments: [String: Any]) throws -> Any {
        let name = try Self.text(arguments, "name").trimmingCharacters(in: .whitespaces)
        guard let list = arguments["parts"] as? [[String: Any]] else { throw ToolError("\"parts\" should be an array of parts") }
        let parts = SchematicLayout.choosingPortSides(try list.map(netlistPart))
        guard parts.contains(where: { $0.kind == .port }) else {
            throw ToolError("A block needs at least one port part: {\"kind\": \"port\", \"name\": \"in\", \"connections\": {\"net\": \"in\"}}")
        }
        if let used = parts.first(where: { $0.block?.uses(name) ?? false }) {
            throw ToolError("\(used.name) is block \(name) or uses it: a block cannot contain itself")
        }
        let inner: Circuit
        do {
            inner = try SchematicLayout.layout(parts)
        } catch let error as NetlistError {
            throw ToolError(error.description)
        }
        let block = inner.asBlock(named: name)
        blocks[name] = block
        if arguments["save"] as? Bool == true { try BlockLibrary.save(block) }
        return Self.describe(block)
    }

    func listBlocks() -> Any {
        availableBlocks().map { Self.describe($0) }
    }

    static func describe(_ block: BlockDefinition) -> [String: Any] {
        let ports = block.ports
        return ["name": block.name, "inputs": ports.filter { !$0.right }.map(\.name), "outputs": ports.filter(\.right).map(\.name),
                "parts": block.circuit.elements.filter { ![.wire, .ground, .netLabel, .text, .port].contains($0.kind) }.count]
    }

    func replace(_ next: Circuit, _ action: String) {
        circuit = next
        onChange?(next, action)
    }

    func change(_ action: String, _ body: (inout Circuit) throws -> Void) rethrows {
        var next = circuit
        try body(&next)
        replace(next, action)
    }

    // MARK: - Tools

    func listParts() -> Any {
        ElementKind.allCases.map { kind -> [String: Any] in
            var parameters: [[String: Any]] = []
            for spec in kind.params {
                var entry: [String: Any] = ["key": spec.key, "name": spec.name, "unit": spec.unit, "default": spec.defaultValue,
                                            "min": spec.range.lowerBound, "max": spec.range.upperBound]
                if kind == .led && spec.key == "color" { entry["name"] = "Color: 0 red, 1 green, 2 blue, 3 yellow, 4 white" }
                // one of a SPICE model card's parameters, usually set by choosing a model
                if spec.advanced { entry["spice"] = true }
                if !spec.choices.isEmpty {
                    let names = spec.choices.map { "\(SI.trimmed($0.value, digits: 3)) \($0.name)" }
                    entry["name"] = spec.name + ": " + names.joined(separator: ", ")
                }
                parameters.append(entry)
            }
            var models: [[String: Any]] = []
            for model in kind.models {
                var entry: [String: Any] = ["name": model.name, "summary": model.summary, "values": model.values]
                if !model.aliases.isEmpty { entry["also"] = model.aliases }
                models.append(entry)
            }
            let part: [String: Any] = [
                "kind": kind.rawValue,
                "name": kind.displayName,
                "category": kind.category.rawValue,
                "terminals": kind == .block ? ["(its ports, by name: see list_blocks)"] : kind.terminalNames,
                "parameters": parameters,
                "models": models,
            ]
            return part
        }
    }

    func loadExample(_ arguments: [String: Any]) throws -> Any {
        let id = try Self.text(arguments, "id")
        guard let example = Examples.example(id) else {
            throw ToolError("No example \(id); examples: \(Examples.all.map(\.id).joined(separator: ", "))")
        }
        replace(example.circuit, "Open \(example.title)")
        return describe()
    }

    func buildCircuit(_ arguments: [String: Any]) throws -> Any {
        guard let parts = arguments["parts"] as? [[String: Any]] else { throw ToolError("\"parts\" should be an array of parts") }
        let append = arguments["append"] as? Bool ?? false
        try layOut(adding: try parts.map(netlistPart), keepExisting: append, action: append ? "Add Parts" : "Build Circuit")
        return describe()
    }

    /// Redraws the circuit as a tidy schematic from its netlist, with `parts` added (and the existing parts dropped
    /// unless `keepExisting`)
    private func layOut(adding parts: [NetlistPart], keepExisting: Bool, action: String) throws {
        var netlist = keepExisting ? NetlistExtractor.netlist(from: circuit) : []
        var names = Set(netlist.map(\.name))
        for part in parts where !part.name.isEmpty {
            guard !names.contains(part.name) else { throw ToolError("There is already a part named \(part.name)") }
            names.insert(part.name)
        }
        netlist += parts
        var next: Circuit
        do {
            next = try SchematicLayout.layout(netlist)
        } catch let error as NetlistError {
            throw ToolError(error.description)
        }
        next.settings = circuit.settings
        next.sequence = circuit.sequence
        if keepExisting {
            next.scopes = circuit.scopes.filter { scope in next.elements.contains { $0.id == scope.elementID } }
            next.dcSweep = circuit.dcSweep?.kept(in: next)
        }
        replace(next, action)
    }

    func tidyUp() throws -> Any {
        try layOut(adding: [], keepExisting: true, action: "Tidy Up")
        return describe()
    }

    func addPart(_ arguments: [String: Any]) throws -> Any {
        let part = try netlistPart(arguments)
        let a = try Self.gridPoint(arguments["a"], "a")
        let b = try Self.gridPoint(arguments["b"], "b")
        var name = ""
        if a != nil { try change("Add \(part.kind.displayName)") { circuit in
            if let a {
                guard part.name.isEmpty || !circuit.elements.contains(where: { $0.name == part.name }) else {
                    throw ToolError("There is already a part named \(part.name)")
                }
                var params = part.params
                for spec in part.kind.params where params[spec.key] == nil { params[spec.key] = spec.defaultValue }
                let fixedLength = part.kind == .block ? part.block?.chipPackage.length : part.kind.fixedLength
                var end = b ?? a + (part.kind == .block ? GridPoint(0, fixedLength ?? 2) : part.kind.defaultOffset)
                if let fixed = fixedLength {
                    let d = end - a
                    let direction = abs(d.x) >= abs(d.y) ? GridPoint(d.x >= 0 ? 1 : -1, 0) : GridPoint(0, d.y >= 0 ? 1 : -1)
                    end = a + direction * fixed
                }
                var element = Element(kind: part.kind, name: part.name, a: a, b: end, params: params, flipped: part.flipped)
                element.block = part.block
                let id = circuit.add(element)
                circuit.connectTerminals(of: [id])
                name = circuit[id]?.name ?? ""
            }
        } }
        if a == nil {
            // by its connections: redraw the whole circuit with the part in its place
            var named = part
            if named.name.isEmpty { named.name = circuit.uniqueName(for: part.kind) }
            name = named.name
            try layOut(adding: [named], keepExisting: true, action: "Add \(part.kind.displayName)")
        }
        guard let index = circuit.elements.firstIndex(where: { $0.name == name }) else { return ["ok": true] }
        let element = circuit.elements[index]
        return ["name": name, "terminals": Dictionary(zip(element.terminalNames, element.posts.map { [$0.x, $0.y] })) { first, _ in first }]
    }

    func addWire(_ arguments: [String: Any]) throws -> Any {
        guard let a = try Self.gridPoint(arguments["a"], "a"), let b = try Self.gridPoint(arguments["b"], "b") else {
            throw ToolError("A wire needs \"a\" and \"b\"")
        }
        guard a != b else { throw ToolError("The wire's ends are the same point") }
        change("Add Wire") { circuit in
            let id = circuit.add(Element(kind: .wire, a: a, b: b))
            circuit.connectTerminals(of: [id])
        }
        return ["ok": true]
    }

    func removePart(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        let id = circuit.elements[index].id
        change("Delete") { $0.remove([id]) }
        return ["ok": true]
    }

    func setParameter(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        let key = try Self.text(arguments, "parameter")
        let element = circuit.elements[index]
        guard let spec = element.kind.params.first(where: { $0.key == key }) else {
            throw ToolError("\(element.name) has no parameter \(key); parameters: \(element.kind.params.map(\.key).joined(separator: ", "))")
        }
        guard let given = try Self.number(arguments["value"], key) else { throw ToolError("Missing \"value\"") }
        let value = try Self.checked(given, spec)
        change("Change \(spec.name)") { $0.elements[index][param: key] = value }
        return ["part": element.name, key: value, "model": circuit.elements[index].model?.name ?? "custom"]
    }

    func setModel(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        let kind = circuit.elements[index].kind
        let values = try Self.parameters(kind: kind, model: try Self.text(arguments, "model"), params: nil)
        change("Use \(arguments["model"] as? String ?? "")") { circuit in
            for (key, value) in values { circuit.elements[index][param: key] = value }
        }
        return ["part": circuit.elements[index].name, "model": circuit.elements[index].model?.name ?? "custom", "values": values]
    }

    func useMakerModel(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        let element = circuit.elements[index]
        guard element.kind == .opAmp else { throw ToolError("\(element.name) is not an op-amp") }
        let on = (arguments["on"] as? Bool) ?? true
        let supply = (arguments["supply"] as? Double) ?? (arguments["supply"] as? Int).map(Double.init)
        guard on else {
            change("Use JSpice's Op-Amp Model") { circuit in
                circuit.elements[index].params["makerModel"] = nil
                circuit.elements[index].block = nil
            }
            return ["part": element.name, "maker_model": false]
        }
        guard let name = element.model?.name, let model = MakerModelCatalog.model(forBuiltIn: name) else {
            throw ToolError("\(element.name) is \(element.model?.name ?? "a custom op-amp"): no maker's model for it. Call set_model with one of "
                            + MakerModelCatalog.models.map(\.part).joined(separator: ", ") + " first")
        }
        let block = try MakerModelCatalog.download(model).block
        change("Use \(model.maker)'s \(model.part) Model") { circuit in
            circuit.elements[index].block = block
            circuit.elements[index][param: "makerModel"] = 1
            if let supply { circuit.elements[index][param: "supply"] = max(supply, 0) }
        }
        let updated = circuit.elements[index]
        let rails = MakerModels.rails(midpoint: updated[param: "midpoint"], supply: updated[param: "supply"], limit: updated[param: "limit"])
        return ["part": updated.name, "maker_model": true, "model": model.part, "maker": model.maker, "revision": model.revision,
                "sha256": model.sha256, "supplies_v": [rails.positive, rails.negative], "notes": model.notes]
    }

    // MARK: - Microcontrollers

    private func microcontroller(_ arguments: [String: Any]) throws -> Int {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        guard circuit.elements[index].kind.isMicrocontroller else {
            throw ToolError("\(circuit.elements[index].name) is not a microcontroller")
        }
        return index
    }

    func loadFirmware(_ arguments: [String: Any]) throws -> Any {
        let index = try microcontroller(arguments)
        let path = (try Self.text(arguments, "path") as NSString).expandingTildeInPath
        guard let data = FileManager.default.contents(atPath: path) else { throw ToolError("cannot read \(path)") }
        let firmware = try FirmwareFile.decode(data)
        let element = circuit.elements[index]
        let room = element.kind.board?.flashSize(for: element) ?? firmware.count
        guard firmware.count <= room else {
            throw ToolError("the firmware takes \(firmware.count) bytes; \(element.name) has room for \(room)")
        }
        change("Load Firmware") { circuit in circuit.elements[index].firmware = firmware }
        return ["loaded": true, "part": circuit.elements[index].name, "bytes": firmware.count, "flash": room]
    }

    func uploadSketch(_ arguments: [String: Any]) throws -> Any {
        let index = try microcontroller(arguments)
        let code = try Self.text(arguments, "code")
        let board = circuit.elements[index].kind.board ?? .uno
        guard board.compilesSketches else {
            throw ToolError("the \(board.chip) runs firmware built with its maker's tools: give it with load_firmware")
        }
        guard ChipSupport.isAvailable(board.family) else {
            throw ToolError("No compiler for the \(board.chip) is installed: call install_chip_support with family "
                            + "\(board.family.rawValue) first (or install it from JSpice's Chip Support window)")
        }
        let result = SketchBuilder.build(code, board: board, chip: board.avrVariant(for: circuit.elements[index]))
        guard let firmware = result.firmware else {
            let errors = result.errors.map { ["line": $0.line, "column": $0.column, "message": $0.message] as [String: Any] }
            return ["uploaded": false, "errors": errors, "log": String(result.log.suffix(4000))]
        }
        change("Upload Sketch") { circuit in
            circuit.elements[index].code = code
            circuit.elements[index].firmware = firmware
        }
        return ["uploaded": true, "part": circuit.elements[index].name, "bytes": firmware.count, "flash": board.flashSize(for: circuit.elements[index])]
    }

    func readSerial(_ arguments: [String: Any]) throws -> Any {
        let index = try microcontroller(arguments)
        guard let chip = liveSimulator?.chip(index) else {
            return ["output": "", "note": "Nothing simulated yet (or the part has no sketch): call simulate first"]
        }
        if let text = arguments["send"] as? String { chip.serialInput += Array(text.utf8) }
        return ["output": String(decoding: chip.serialOutput.suffix(16_384), as: UTF8.self), "time": liveSimulator?.time ?? 0]
    }

    private func stm32(_ arguments: [String: Any]) throws -> STM32Microcontroller {
        let index = try microcontroller(arguments)
        guard let chip = liveSimulator?.chip(index) else {
            throw ToolError("Nothing simulated yet (or the part has no firmware): call simulate first")
        }
        guard let stm32 = chip as? STM32Microcontroller else { throw ToolError("\(circuit.elements[index].name) is not an STM32") }
        return stm32
    }

    func readBusTrace(_ arguments: [String: Any]) throws -> Any {
        let chip = try stm32(arguments)
        let since = try Self.number(arguments["since"], "since") ?? -.infinity
        let limit = max(1, (arguments["limit"] as? NSNumber)?.intValue ?? 200)
        let bus = (arguments["bus"] as? String)?.uppercased()
        var events = chip.busEvents(since: since)
        if let bus { events = events.filter { $0.bus == bus } }
        let total = events.count
        let kinds: [BusEvent.Kind: String] = [.spi: "frame", .i2s: "frame", .i2cStart: "start", .i2cWrite: "write",
                                              .i2cRead: "read", .i2cStop: "stop", .usartSend: "send", .usartReceive: "receive"]
        let shown = events.suffix(limit).map { event -> [String: Any] in
            var entry: [String: Any] = ["time": event.time, "bus": event.bus, "kind": kinds[event.kind] ?? "", "decoded": event.summary]
            switch event.kind {
            case .spi: entry["out"] = event.a; entry["in"] = event.b; entry["bits"] = event.bits
            case .i2s:
                entry["out"] = [Int32(bitPattern: event.a), Int32(bitPattern: event.b)]
                entry["in"] = [Int32(bitPattern: event.c), Int32(bitPattern: event.d)]
            case .i2cStart: entry["address"] = event.a; entry["read"] = event.b != 0; entry["ack"] = event.c != 0
            case .i2cWrite, .i2cRead: entry["byte"] = event.a; entry["ack"] = event.b != 0
            case .i2cStop: break
            case .usartSend, .usartReceive: entry["byte"] = event.a
            }
            return entry
        }
        return ["events": shown, "matching": total, "shown": shown.count, "time": liveSimulator?.time ?? 0]
    }

    func gdbServer(_ arguments: [String: Any]) throws -> Any {
        let index = try microcontroller(arguments)
        if arguments["stop"] as? Bool == true {
            gdbServers[index]?.stop()
            gdbServers[index] = nil
            return ["stopped": true]
        }
        let chip = try stm32(arguments)
        let port = UInt16(clamping: (arguments["port"] as? NSNumber)?.intValue ?? 3333)
        gdbServers[index]?.stop()
        let server = try GDBServer(target: chip, port: port)
        gdbServers[index] = server
        return ["listening": "localhost:\(port)", "halted": chip.isHalted,
                "connect": "arm-none-eabi-gdb firmware.elf -ex \"target extended-remote localhost:\(port)\""]
    }

    func readChipState(_ arguments: [String: Any]) throws -> Any {
        let chip = try stm32(arguments)
        let pins = chip.pinFunctions.map { ["pin": $0.pin, "carries": $0.function] }
        return ["pins": pins, "clock": chip.clock, "notices": chip.notices, "time": liveSimulator?.time ?? 0]
    }

    func installChipSupport(_ arguments: [String: Any]) throws -> Any {
        let name = arguments["family"] as? String ?? ChipFamily.avr.rawValue
        guard let family = ChipFamily(rawValue: name) else {
            throw ToolError("unknown family \(name): \(ChipFamily.allCases.map(\.rawValue).joined(separator: " or "))")
        }
        if ChipSupport.isAvailable(family) { return ["installed": true, "note": "already available"] }
        final class Outcome: @unchecked Sendable { var error: Error? }
        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                try await ChipSupport.install(family) { _ in }
            } catch {
                outcome.error = error
            }
            done.signal()
        }
        done.wait()
        if let error = outcome.error { throw ToolError("\(error)") }
        return ["installed": true, "versions": ChipSupport.installedVersions(family).map { ["compiler": $0.compiler, "core": $0.core] } ?? [:]]
    }

    func setSwitch(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        guard circuit.elements[index].kind.isSwitch else { throw ToolError("\(circuit.elements[index].name) is not a switch") }
        let closed = arguments["closed"] as? Bool ?? true
        change(closed ? "Close Switch" : "Open Switch") { $0.elements[index].closed = closed }
        return ["part": circuit.elements[index].name, "closed": closed]
    }

    func setTemperature(_ arguments: [String: Any]) throws -> Any {
        guard let celsius = try Self.number(arguments["celsius"], "celsius"), (-200...500).contains(celsius) else {
            throw ToolError("\"celsius\" should be a temperature from -200 to 500 °C")
        }
        change("Change Temperature") { $0.settings.temperature = celsius }
        return ["temperature": celsius]
    }

    func mapMIDI(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        let element = circuit.elements[index]
        guard MIDIMapping.mappable.contains(element.kind) else {
            throw ToolError("\(element.name) is a \(element.kind.displayName); MIDI controllers map to potentiometers, switches and push buttons")
        }
        if arguments["remove"] as? Bool == true {
            change("Forget MIDI Controller") { $0.forgetMIDI(part: element.id) }
            return ["part": element.name, "midi": NSNull()]
        }
        guard let controller = (arguments["controller"] as? NSNumber)?.intValue, (0...119).contains(controller) else {
            throw ToolError("\"controller\" should be a control change number from 0 to 119")
        }
        var channel: Int?
        if let given = arguments["channel"] {
            guard let number = (given as? NSNumber)?.intValue, (1...16).contains(number) else { throw ToolError("\"channel\" should be 1 to 16") }
            channel = number - 1
        }
        change("Learn MIDI Controller") { $0.learnMIDI(controller: controller, channel: channel, part: element.id) }
        return ["part": element.name, "midi": circuit.midiMapping(part: element.id)?.label ?? ""]
    }

    func setSequence(_ arguments: [String: Any]) throws -> Any {
        guard let list = arguments["steps"] as? [Any] else { throw ToolError("\"steps\" should be a list of notes and rests") }
        var steps: [Double?] = []
        for step in list {
            if step is NSNull { steps.append(nil); continue }
            if let number = step as? NSNumber, number.doubleValue.isFinite, abs(number.doubleValue) < 1000 {
                steps.append(number.doubleValue)
                continue
            }
            if let text = step as? String {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed == "-" || trimmed.lowercased() == "rest" { steps.append(nil); continue }
                if let note = Self.noteNumber(trimmed) { steps.append(note); continue }
            }
            throw ToolError("Can't read the step \(step) as a note: use a MIDI number such as 60, a name such as \"C4\", or null for a rest")
        }
        guard steps.count <= 64 else { throw ToolError("At most 64 steps") }
        var sequence = circuit.sequence ?? StepSequence(steps: [])
        sequence.steps = steps
        if let tempo = try Self.number(arguments["tempo"], "tempo") {
            guard tempo >= 20, tempo <= 400 else { throw ToolError("\"tempo\" should be between 20 and 400") }
            sequence.tempo = tempo
        }
        if let gate = try Self.number(arguments["gate"], "gate") {
            guard gate > 0, gate <= 1 else { throw ToolError("\"gate\" should be above 0 and at most 1") }
            sequence.gateLength = gate
        }
        sequence.playing = arguments["playing"] as? Bool ?? true
        if !circuit.elements.contains(where: { $0.kind.isKeyboard }) {
            throw ToolError("The circuit has no keyboardPitch or keyboardGate source for the sequence to play")
        }
        change(sequence.playing ? "Set Sequence" : "Stop Sequence") { $0.sequence = sequence }
        return Self.describe(sequence)
    }

    static func describe(_ sequence: StepSequence) -> [String: Any] {
        let steps = sequence.steps.map { step -> Any in
            if let step { return step }
            return NSNull()
        }
        return ["steps": steps, "tempo": sequence.tempo,
         "gate": sequence.gateLength, "playing": sequence.playing, "step_seconds": sequence.stepDuration]
    }

    func describe() -> [String: Any] {
        let simulator = Simulator(circuit: circuit, timeStep: 1e-6)
        let netlist = NetlistExtractor.netlist(from: circuit)
        var parts: [[String: Any]] = []
        var nets = Set<String>()
        for entry in netlist {
            guard let element = circuit.elements.first(where: { $0.id == entry.id }) else { continue }
            nets.formUnion(entry.connections.values)
            var part: [String: Any] = [
                "name": element.name, "kind": element.kind.rawValue, "connections": entry.connections,
            ]
            if !element.kind.params.isEmpty {
                part["params"] = Dictionary(uniqueKeysWithValues: element.kind.params.map { ($0.key, element[param: $0.key]) })
            }
            if !element.kind.models.isEmpty { part["model"] = element.model?.name ?? "custom" }
            if element.kind.isSwitch { part["closed"] = element.closed }
            if let block = element.block { part["block"] = block.name }
            if let mapping = circuit.midiMapping(part: element.id) { part["midi"] = mapping.label }
            parts.append(part)
        }
        var result: [String: Any] = [
            "parts": parts,
            "nets": nets.sorted(),
            "problems": simulator.problems,
            "suggested_time_step": Pacing.suggest(for: circuit).timeStep,
            "temperature": circuit.settings.temperature,
        ]
        if let sequence = circuit.sequence { result["sequence"] = Self.describe(sequence) }
        return result
    }

    // MARK: - Simulation

    /// Reads one probe value from the simulator
    private struct Probe {
        let label: String
        let read: (Simulator) -> Double
    }

    private func probe(_ spec: String) throws -> Probe {
        let trimmed = spec.trimmingCharacters(in: .whitespaces)
        guard let open = trimmed.firstIndex(of: "("), trimmed.hasSuffix(")") else {
            throw ToolError("Probe \(spec) should look like V(net), V(R1), I(R1), P(R1), R(R1) or V(U1.out)")
        }
        let quantity = trimmed[..<open].uppercased()
        let target = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
        // a terminal: part.terminal
        if quantity == "V", let dot = target.lastIndex(of: "."), circuit.elements.contains(where: { $0.name == String(target[..<dot]) }) {
            let index = try index(ofPart: String(target[..<dot]))
            let terminal = String(target[target.index(after: dot)...])
            guard let t = NetlistLayout.terminalIndex(terminal, of: circuit.elements[index]) else {
                throw ToolError("\(target[..<dot]) has no terminal \(terminal); terminals: \(circuit.elements[index].terminalNames.joined(separator: ", "))")
            }
            return Probe(label: trimmed) { $0.terminalVoltage(index, t) }
        }
        // a net
        if quantity == "V" {
            if target.uppercased() == "GND" || target == "0" { return Probe(label: trimmed) { _ in 0 } }
            if !circuit.elements.contains(where: { $0.kind != .netLabel && $0.name == target }), let (index, t) = terminal(onNet: target) {
                return Probe(label: trimmed) { $0.terminalVoltage(index, t) }
            }
        }
        let index = try index(ofPart: target)
        switch quantity {
        case "V": return Probe(label: trimmed) { $0.voltageAcross(index) }
        case "I": return Probe(label: trimmed) { $0.current(index) }
        case "P": return Probe(label: trimmed) { $0.value(.power, of: index) }
        case "R": return Probe(label: trimmed) { $0.value(.resistance, of: index) }
        default: throw ToolError("Unknown quantity \(quantity) in \(spec): use V, I, P or R")
        }
    }

    private static let maxSteps = 4_000_000
    /// A run stops after this long, so a heavy circuit cannot hold the app (or the agent) indefinitely
    private static let maxWallSeconds = 300.0

    func simulate(_ arguments: [String: Any]) throws -> Any {
        guard let duration = try Self.number(arguments["duration"], "duration"), duration > 0 else {
            throw ToolError("\"duration\" should be a positive number of seconds")
        }
        guard let specs = arguments["probes"] as? [String], !specs.isEmpty else { throw ToolError("\"probes\" should list what to record") }
        let probes = try specs.map(probe)
        let points = max(2, min(5000, (arguments["points"] as? NSNumber)?.intValue ?? 200))
        let timeStep = try Self.number(arguments["time_step"], "time_step") ?? min(Pacing.suggest(for: circuit).timeStep, duration / 400)
        guard timeStep > 0 else { throw ToolError("\"time_step\" should be positive") }
        let stepCount = (duration / timeStep).rounded(.up)
        guard stepCount.isFinite, stepCount <= Double(Self.maxSteps) else {
            throw ToolError("That is \(stepCount) steps; at most \(Self.maxSteps). Use a shorter duration or a longer time step.")
        }
        let steps = max(1, Int(stepCount))

        let simulator: Simulator
        if arguments["continue"] as? Bool == true, let live = liveSimulator {
            simulator = live
            simulator.setTimeStep(timeStep)
        } else {
            simulator = Simulator(circuit: circuit, timeStep: timeStep)
        }
        liveSimulator = simulator
        if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
        // (STM32s keep their buses' transactions, for read_bus_trace; their debuggers follow them)
        for i in circuit.elements.indices { (simulator.chip(i) as? STM32Microcontroller)?.tracesBuses = true }
        for (i, server) in gdbServers {
            if let chip = simulator.chip(i) as? STM32Microcontroller { server.retarget(chip) }
        }

        let events = try Self.keyboardEvents(arguments["keyboard"])
        let knobs = try knobMotions(arguments["knobs"])
        let motions = knobs.map { $0.motion }
        var nextMove = 0.0
        var nextEvent = 0
        let start = simulator.time
        var traces = probes.map { _ in Trace() }
        let wallStart = Date()
        let stride = max(1, (steps + points - 1) / points)
        let keepEvery = max(1, steps / 200_000)
        var truncated = false
        for step in 1...steps {
            // events take effect from the first step that ends at or after their time (relative to this run's start)
            while nextEvent < events.count && events[nextEvent].at <= simulator.time - start + timeStep / 2 {
                let event = events[nextEvent]
                simulator.keyboard = Simulator.KeyboardState(note: event.note ?? simulator.keyboard.note, gate: event.note != nil)
                nextEvent += 1
            }
            // knobs move every millisecond (or every step, when steps are longer)
            let elapsed = simulator.time - start
            if !motions.isEmpty && elapsed + timeStep / 2 >= nextMove {
                simulator.move(motions, at: elapsed)
                nextMove = max(nextMove + KnobMotion.interval, elapsed)
            }
            simulator.step()
            if simulator.isFailed { break }
            if step % 4096 == 0 && Date().timeIntervalSince(wallStart) > Self.maxWallSeconds {
                truncated = true
                break
            }
            let record = step % stride == 0 || step == steps
            let keep = step % keepEvery == 0
            for k in probes.indices {
                let value = probes[k].read(simulator)
                traces[k].add(value, at: simulator.time, sample: record, keep: keep)
            }
        }
        var result: [String: Any] = [
            "start_time": start, "end_time": simulator.time, "time_step": timeStep, "steps": steps,
            "wall_seconds": Date().timeIntervalSince(wallStart),
            "convergence_failures": simulator.convergenceFailures,
            "truncated": truncated,
        ]
        if simulator.isFailed || !simulator.problems.isEmpty { result["problems"] = simulator.problems }
        if !knobs.isEmpty {
            result["knobs"] = knobs.map { knob -> [String: Any] in
                ["part": knob.name, "end_position": simulator.circuit.position(of: knob.motion.knob) ?? 0]
            }
        }
        var outputs: [String: Any] = [:]
        for (probe, trace) in zip(probes, traces) { outputs[probe.label] = trace.summary() }
        result["probes"] = outputs
        return result
    }

    /// Knobs moving by themselves, for simulate and render_audio: [{"part": "WAH", "period": 2, "low": 0, "high": 1}], a
    /// pot inside a block named after the block ("X1 GAIN"), each starting at its low end
    func knobMotions(_ value: Any?) throws -> [(name: String, motion: KnobMotion)] {
        guard let value else { return [] }
        guard let list = value as? [[String: Any]] else {
            throw ToolError("\"knobs\" should be a list of {\"part\": \"WAH\", \"period\": 2, \"low\": 0, \"high\": 1}")
        }
        let knobs = circuit.knobs
        return try list.map { entry in
            let name = entry["part"] as? String ?? ""
            guard let knob = knobs.first(where: { $0.name == name }) else {
                throw ToolError(knobs.isEmpty ? "The circuit has no potentiometer to move"
                                : "There is no knob \(name); knobs: \(knobs.map { $0.name }.joined(separator: ", "))")
            }
            let period = try Self.number(entry["period"], "period") ?? 2
            let low = try Self.number(entry["low"], "low") ?? 0
            let high = try Self.number(entry["high"], "high") ?? 1
            guard period > 0, period <= 3600 else { throw ToolError("A knob's \"period\" should be more than 0 and at most 3600 seconds") }
            guard (0...1).contains(low), (0...1).contains(high) else { throw ToolError("A knob's \"low\" and \"high\" should be from 0 to 1") }
            return (name: name, motion: KnobMotion(knob: knob.id, period: period, low: low, high: high))
        }
    }

    /// Keyboard events for simulate: a time, and a note to press or nil to release
    func noise(_ arguments: [String: Any]) throws -> Any {
        let spec = try Self.text(arguments, "output")
        let source: Int?
        if let name = arguments["source"] as? String, !name.isEmpty {
            source = try index(ofPart: name)
        } else {
            let preference: [ElementKind] = [.acVoltage, .audioInput, .squareVoltage, .noiseVoltage, .keyboardPitch, .currentSource]
            source = preference.lazy.compactMap { kind in self.circuit.elements.firstIndex { $0.kind == kind } }.first
        }
        let start = try Self.number(arguments["start"], "start") ?? 20
        let stop = try Self.number(arguments["stop"], "stop") ?? 20_000
        let perDecade = max(1, min(200, (arguments["points_per_decade"] as? NSNumber)?.intValue ?? 20))
        guard start > 0, stop > start, stop < 1e10, log10(stop / start) * Double(perDecade) <= 2000 else {
            throw ToolError("Need 0 < start < stop < 10 GHz, and at most 2000 frequencies")
        }
        let frequencies = FrequencySweep.logarithmic(from: start, to: stop, pointsPerDecade: perDecade)
        let settle = try Self.number(arguments["settle"], "settle")
        if let settle, !(settle >= 0 && settle < 1000) { throw ToolError("\"settle\" should be from 0 to 1000 seconds") }
        let simulator = Simulator.settled(circuit, holding: source, duration: settle)
        if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
        let (plus, minus) = try smallSignalNodes(spec, simulator)
        guard let model = simulator.smallSignalModel(),
              let result = model.noise(plus: plus, minus: minus, input: source.flatMap { model.canDrive(from: $0) ? $0 : nil },
                                       sources: simulator.noiseSources(), frequencies: frequencies) else {
            throw ToolError("The linearised circuit can't be solved. Look for parts left floating without a DC path.")
        }
        var points: [[String: Any]] = []
        for (k, frequency) in frequencies.enumerated() {
            var point: [String: Any] = ["frequency": frequency, "output_nv_per_root_hz": result.output[k] * 1e9]
            if let input = result.input, input[k].isFinite { point["input_nv_per_root_hz"] = input[k] * 1e9 }
            points.append(point)
        }
        let power = result.total * result.total
        var reply: [String: Any] = [
            "output": spec, "points": points, "total_rms_uv": result.total * 1e6, "band": [start, stop],
            "contributions": result.contributions.prefix(12).map {
                ["source": $0.label, "rms_uv": $0.rms * 1e6, "share_percent": power > 0 ? 100 * $0.rms * $0.rms / power : 0]
            },
            "temperature": circuit.settings.temperature,
        ]
        if let source { reply["input"] = circuit.elements[source].name }
        return reply
    }

    /// One axis of a DC sweep from a tool's arguments: a part (and the parameter of it to step) or TEMP, start, stop and
    /// step
    private func dcAxis(_ arguments: [String: Any], _ what: String) throws -> DCSweep.Axis {
        let name = try Self.text(arguments, "part")
        guard let start = try Self.number(arguments["start"], "start"), let stop = try Self.number(arguments["stop"], "stop"),
              let step = try Self.number(arguments["step"], "step") else {
            throw ToolError("\(what) needs \"start\", \"stop\" and \"step\"")
        }
        if name.uppercased() == "TEMP", !circuit.elements.contains(where: { $0.name == name }) {
            return DCSweep.Axis(elementID: nil, start: start, stop: stop, step: step)
        }
        let element = circuit.elements[try index(ofPart: name)]
        var parameter = arguments["parameter"] as? String
        if parameter?.isEmpty == true { parameter = nil }
        if let parameter {
            guard element.kind.params.contains(where: { $0.key == parameter }) else {
                throw ToolError("\(element.name) has no parameter \(parameter); parameters: \(element.kind.params.map(\.key).joined(separator: ", "))")
            }
        } else if DCSweep.Axis.defaultParameter(element.kind) == nil {
            throw ToolError("\(element.name) is a \(element.kind.displayName): name the \"parameter\" to step (\(element.kind.params.map(\.key).joined(separator: ", ")))")
        }
        return DCSweep.Axis(elementID: element.id, parameter: parameter, start: start, stop: stop, step: step)
    }

    /// The most points a dc_sweep tool call solves
    private static let maxDCPoints = 20_000

    func dcSweep(_ arguments: [String: Any]) throws -> Any {
        var sweep = DCSweep(primary: try dcAxis(arguments, "The sweep"))
        if let second = arguments["second"] as? [String: Any] { sweep.secondary = try dcAxis(second, "The second axis") }
        if let problem = sweep.problem(in: circuit) { throw ToolError(problem) }
        let specs = arguments["probes"] as? [String] ?? []
        guard !specs.isEmpty else { throw ToolError("\"probes\" should list what to read at each point, for example [\"V(out)\", \"I(V1)\"]") }
        let probes = try specs.map { try probe($0) }
        let values = sweep.primary.values
        let curveValues = sweep.secondary?.values
        guard values.count * (curveValues?.count ?? 1) <= Self.maxDCPoints else {
            throw ToolError("The sweep has \(values.count * (curveValues?.count ?? 1)) points: at most \(Self.maxDCPoints)")
        }
        let wallStart = Date()
        // by curve, then probe, then point
        var readings: [[[Double]]] = []
        var unconverged = 0
        let problems = Simulator.sweepDC(circuit, sweep, shouldStop: { Date().timeIntervalSince(wallStart) > Self.maxWallSeconds }) {
            curve, _, simulator, converged in
            if curve >= readings.count { readings.append([[Double]](repeating: [], count: probes.count)) }
            for (k, probe) in probes.enumerated() { readings[curve][k].append(probe.read(simulator)) }
            if !converged { unconverged += 1 }
        }
        let truncated = problems == ["Stopped."]
        if !truncated, !problems.isEmpty { throw ToolError(problems.joined(separator: " ")) }
        // (JSON has no infinity: a resistance read where no current flows)
        func json(_ value: Double) -> Any { value.isFinite ? value : NSNull() }
        var curves: [[String: Any]] = []
        for (c, curve) in readings.enumerated() {
            var outputs: [String: Any] = [:]
            for (k, probe) in probes.enumerated() {
                let finite = curve[k].filter(\.isFinite)
                outputs[probe.label] = ["values": curve[k].map(json), "min": json(finite.min() ?? .nan), "max": json(finite.max() ?? .nan)]
            }
            var entry: [String: Any] = ["probes": outputs]
            if let curveValues, c < curveValues.count { entry["second"] = curveValues[c] }
            curves.append(entry)
        }
        let label = sweep.primary.label(in: circuit)
        var result: [String: Any] = [
            "swept": label.name, "unit": label.unit, "values": values, "curves": curves,
            "points": readings.reduce(0) { $0 + ($1.first?.count ?? 0) }, "unconverged": unconverged,
            "wall_seconds": Date().timeIntervalSince(wallStart), "truncated": truncated,
        ]
        if let secondary = sweep.secondary {
            let second = secondary.label(in: circuit)
            result["second_swept"] = second.name
            result["second_unit"] = second.unit
        }
        if unconverged > 0 {
            result["note"] = "\(unconverged) point\(unconverged == 1 ? " was" : "s were") not solved (no DC solution found there: an oscillator, or a circuit switching between two states)"
        }
        if arguments["keep"] as? Bool == true {
            change("Set DC Sweep") { $0.dcSweep = sweep }
            result["kept"] = true
        }
        return result
    }

    /// The frequencies of a small-signal analysis: start to stop, evenly on a log scale
    private static func sweep(_ arguments: [String: Any], start: Double, stop: Double) throws -> [Double] {
        let start = try Self.number(arguments["start"], "start") ?? start
        let stop = try Self.number(arguments["stop"], "stop") ?? stop
        let perDecade = max(1, min(200, (arguments["points_per_decade"] as? NSNumber)?.intValue ?? 20))
        guard start > 0, stop > start, stop < 1e10, log10(stop / start) * Double(perDecade) <= 2000 else {
            throw ToolError("Need 0 < start < stop < 10 GHz, and at most 2000 frequencies")
        }
        return FrequencySweep.logarithmic(from: start, to: stop, pointsPerDecade: perDecade)
    }

    /// The circuit settled and linearised for small-signal analysis, with nothing held
    private func linearised(_ arguments: [String: Any]) throws -> (simulator: Simulator, model: SmallSignalModel) {
        let settle = try Self.number(arguments["settle"], "settle")
        if let settle, !(settle >= 0 && settle < 1000) { throw ToolError("\"settle\" should be from 0 to 1000 seconds") }
        let simulator = Simulator.settled(circuit, holding: nil, duration: settle)
        if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
        guard let model = simulator.smallSignalModel() else {
            throw ToolError("The linearised circuit can't be solved. Look for parts left floating without a DC path.")
        }
        return (simulator, model)
    }

    func loopGain(_ arguments: [String: Any]) throws -> Any {
        let probe: Int
        if let name = arguments["probe"] as? String, !name.isEmpty {
            probe = try index(ofPart: name)
            guard circuit.elements[probe].kind == .loopProbe else { throw ToolError("\(name) is not a loopProbe part") }
        } else {
            let probes = circuit.elements.indices.filter { circuit.elements[$0].kind == .loopProbe }
            guard probes.count == 1 else {
                throw ToolError(probes.isEmpty
                    ? "Break the loop with a loopProbe part: its \"in\" on the side that drives (an op-amp's output), its \"out\" on the side driven"
                    : "Name the probe: \(probes.map { circuit.elements[$0].name }.joined(separator: ", "))")
            }
            probe = probes[0]
        }
        let frequencies = try Self.sweep(arguments, start: 1, stop: 10e6)
        let wallStart = Date()
        let (simulator, model) = try linearised(arguments)
        guard let t = model.loopGain(probe: probe, frequencies: frequencies) else {
            throw ToolError("The loop gain can't be worked out at \(circuit.elements[probe].name): is it in a loop, both its terminals on nets of their own?")
        }
        let phases = FrequencySweep.unwrappedPhases(t)
        var points: [[String: Any]] = []
        for (k, frequency) in frequencies.enumerated() {
            points.append(["frequency": frequency, "gain_db": 20 * log10(max(t[k].magnitude, 1e-300)), "phase_deg": phases[k]])
        }
        let margins = StabilityMargins(frequencies: frequencies, loopGain: t)
        var result: [String: Any] = [
            "probe": circuit.elements[probe].name, "points": points,
            "unity_crossings": margins.unityCrossings.map { ["frequency": $0.frequency, "phase_margin_deg": $0.margin] },
            "phase_crossings": margins.phaseCrossings.map { ["frequency": $0.frequency, "gain_margin_db": $0.margin] },
            "wall_seconds": Date().timeIntervalSince(wallStart),
        ]
        if let crossover = margins.crossover { result["crossover_hz"] = crossover }
        if let pm = margins.phaseMargin { result["phase_margin_deg"] = pm }
        if let gm = margins.gainMargin { result["gain_margin_db"] = gm }
        let low = 20 * log10(max(t.first?.magnitude ?? 0, 1e-300))
        switch (margins.phaseMargin, margins.gainMargin) {
        case (nil, _) where low < 0:
            result["verdict"] = "|T| stays below 1 over the sweep: too little loop gain to matter here (or the probe faces the wrong way)"
        case (nil, _):
            result["verdict"] = "|T| stays above 1 over the sweep: sweep higher to find the crossover"
        case (let pm?, let gm):
            let ringing = pm < 0 ? "unstable: it oscillates"
                : pm < 30 ? "barely stable: it rings hard"
                : pm < 45 ? "stable, with some ringing"
                : pm < 60 ? "stable, a little overshoot" : "stable, well damped"
            result["verdict"] = String(format: "Phase margin %.0f°: %@", pm, ringing)
                + (gm.map { String(format: "; gain margin %.1f dB", $0) } ?? "")
            if phases.first.map({ abs($0) > 90 }) == true && low > 0 {
                result["note"] = "T starts out near -1 rather than +1: positive feedback, or the probe faces the wrong way"
            }
        }
        if !simulator.problems.isEmpty { result["problems"] = simulator.problems }
        return result
    }

    func impedance(_ arguments: [String: Any]) throws -> Any {
        let frequencies = try Self.sweep(arguments, start: 10, stop: 100_000)
        let (simulator, model) = try linearised(arguments)
        let z: [Complex]?
        let label: String
        if let name = arguments["source"] as? String, !name.isEmpty {
            let source = try index(ofPart: name)
            guard model.canDrive(from: source) else { throw ToolError("\(name) should be a voltage or current source") }
            z = model.loadImpedance(input: source, frequencies: frequencies)
            label = "seen by " + name
        } else {
            let spec = try Self.text(arguments, "at")
            let (plus, minus) = try smallSignalNodes(spec.hasPrefix("V(") || spec.hasPrefix("v(") ? spec : "V(\(spec))", simulator)
            guard plus != minus else { throw ToolError("\(spec) is ground, or both its ends are one node") }
            z = model.impedance(plus: plus, minus: minus, frequencies: frequencies)
            label = spec
        }
        guard let z else { throw ToolError("The linearised circuit can't be solved there: is the node floating without a DC path?") }
        var points: [[String: Any]] = []
        for (k, frequency) in frequencies.enumerated() {
            points.append(["frequency": frequency, "ohms": z[k].magnitude, "phase_deg": z[k].phase * 180 / .pi,
                           "resistance": z[k].re, "reactance": z[k].im])
        }
        var result: [String: Any] = ["impedance": label, "points": points]
        if let least = z.indices.min(by: { z[$0].magnitude < z[$1].magnitude }),
           let most = z.indices.max(by: { z[$0].magnitude < z[$1].magnitude }) {
            result["least"] = ["frequency": frequencies[least], "ohms": z[least].magnitude]
            result["greatest"] = ["frequency": frequencies[most], "ohms": z[most].magnitude]
        }
        if !simulator.problems.isEmpty { result["problems"] = simulator.problems }
        return result
    }

    func stress(_ arguments: [String: Any]) throws -> Any {
        let slowest = Pacing.slowestTimeScale(of: circuitWithoutSources()) ?? 0
        let duration = try Self.number(arguments["duration"], "duration") ?? min(max(5 * slowest, 0.05), 10)
        let skip = try Self.number(arguments["skip"], "skip") ?? 0
        guard duration > 0, duration <= 100, skip >= 0, skip < duration else {
            throw ToolError("Need 0 < duration <= 100 seconds and 0 <= skip < duration")
        }
        let wallStart = Date()
        let (stress, simulator) = PartStress.run(circuit, duration: duration, skip: skip, maxSteps: Self.maxSteps)
        if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
        func describe(_ finding: PartStress.Finding) -> [String: Any] {
            ["part": finding.part, "quantity": finding.quantity, "worst": finding.value, "rating": finding.rating,
             "unit": finding.unit, "load_percent": 100 * finding.load]
        }
        let findings = stress.findings
        var result: [String: Any] = [
            "simulated": ["from": skip, "to": simulator.time],
            "overstressed": stress.overstressed.map(describe),
            "checks": findings.prefix(30).map(describe),
            "hottest": stress.hottest(10).map { entry -> [String: Any] in
                let element = circuit.elements[entry.index]
                return ["part": element.name.isEmpty ? element.kind.displayName : element.name, "average_w": entry.power,
                        "peak_w": stress.peaks[entry.index]?.power ?? 0]
            },
            "wall_seconds": Date().timeIntervalSince(wallStart),
        ]
        let over = stress.overstressed
        result["verdict"] = over.isEmpty
            ? "Every rated part within its ratings (\(findings.count) checked)"
            : "\(over.count) past their ratings: " + over.prefix(5).map {
                String(format: "%@ %@ %.0f %% of its rating", $0.part, $0.quantity, 100 * $0.load)
            }.joined(separator: "; ")
        if !simulator.problems.isEmpty { result["problems"] = simulator.problems }
        return result
    }

    // MARK: - Sweeps and tolerances

    /// Measurements of a circuit (this one, or a copy with other values), by name
    private func measure(_ circuit: Circuit, _ spec: [String: Any]) throws -> [String: Double] {
        let type = (spec["type"] as? String ?? "ac").lowercased()
        let settle = try Self.number(spec["settle"], "settle")
        if let settle, !(settle >= 0 && settle < 1000) { throw ToolError("\"settle\" should be from 0 to 1000 seconds") }
        var metrics: [String: Double] = [:]
        switch type {
        case "ac":
            let source = try index(ofPart: try Self.text(spec, "source"))
            let output = try Self.text(spec, "output")
            let frequencies = try (spec["frequencies"] as? [Any])?.map { try Self.number($0, "frequencies") ?? 0 } ?? [1000]
            guard !frequencies.isEmpty, frequencies.count <= 400, frequencies.allSatisfy({ $0 > 0 && $0 < 1e10 }) else {
                throw ToolError("\"frequencies\" should be 1 to 400 positive frequencies")
            }
            let simulator = Simulator.settled(circuit, holding: source, duration: settle)
            if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
            let (plus, minus) = try smallSignalNodes(output, simulator)
            guard let model = simulator.smallSignalModel(),
                  let response = model.response(input: source, plus: plus, minus: minus, frequencies: frequencies) else {
                throw ToolError("The linearised circuit can't be solved")
            }
            let gains = response.map { 20 * log10(max($0.magnitude, 1e-15)) }
            for (k, f) in frequencies.enumerated() {
                metrics["gain_db@" + String(format: "%g", f)] = gains[k]
                metrics["phase_deg@" + String(format: "%g", f)] = response[k].phase * 180 / .pi
            }
            if frequencies.count >= 3, let peak = gains.indices.max(by: { gains[$0] < gains[$1] }) {
                metrics["peak_db"] = gains[peak]
                metrics["peak_hz"] = frequencies[peak]
                let level = gains[peak] - 3
                for k in 1..<gains.count where (gains[k - 1] - level) * (gains[k] - level) < 0 {
                    let f = (gains[k - 1] - level) / (gains[k - 1] - gains[k])
                    metrics["corner_hz"] = frequencies[k - 1] * pow(frequencies[k] / frequencies[k - 1], f)
                    break
                }
            }
        case "op":
            guard let specs = spec["probes"] as? [String], !specs.isEmpty else { throw ToolError("\"probes\" should list what to read") }
            let probes = try specs.map(probe)
            // every signal source held still: the operating point is where the circuit rests
            var still = circuit
            for i in still.elements.indices where [.acVoltage, .squareVoltage, .noiseVoltage, .balancedCable].contains(still.elements[i].kind)
                || still.elements[i].kind.playsClip {
                still = Simulator.quiet(still, holding: i)
            }
            let simulator = Simulator.settled(still, holding: nil, duration: settle)
            if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
            for probe in probes { metrics[probe.label] = probe.read(simulator) }
        case "transient":
            guard let specs = spec["probes"] as? [String], !specs.isEmpty else { throw ToolError("\"probes\" should list what to record") }
            let probes = try specs.map(probe)
            guard let duration = try Self.number(spec["duration"], "duration"), duration > 0 else { throw ToolError("\"duration\" should be positive") }
            let skip = try Self.number(spec["skip"], "skip") ?? 0
            guard skip >= 0 else { throw ToolError("\"skip\" should not be negative") }
            let timeStep = min(Pacing.suggest(for: circuit).timeStep, duration / 400)
            let count = ((duration + skip) / timeStep).rounded(.up)
            guard count.isFinite, count <= Double(Self.maxSteps) else {
                throw ToolError("That is \(count) steps; at most \(Self.maxSteps)")
            }
            let steps = max(1, Int(count))
            let simulator = Simulator(circuit: circuit, timeStep: timeStep)
            var traces = probes.map { _ in Trace() }
            for _ in 0..<steps {
                simulator.step()
                if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
                guard simulator.time >= skip else { continue }
                for k in probes.indices { traces[k].add(probes[k].read(simulator), at: simulator.time, sample: false, keep: true) }
            }
            for (probe, trace) in zip(probes, traces) where trace.count > 0 {
                let mean = trace.sum / Double(trace.count)
                metrics[probe.label + " mean"] = mean
                metrics[probe.label + " rms"] = (trace.sumOfSquares / Double(trace.count)).squareRoot()
                metrics[probe.label + " min"] = trace.minimum
                metrics[probe.label + " max"] = trace.maximum
                metrics[probe.label + " peak_to_peak"] = trace.maximum - trace.minimum
                if let frequency = trace.frequency() { metrics[probe.label + " frequency"] = frequency }
            }
        default:
            throw ToolError("\"type\" should be ac, op or transient")
        }
        return metrics
    }

    func sweep(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        let key = try Self.text(arguments, "parameter")
        let element = circuit.elements[index]
        guard element.kind.params.contains(where: { $0.key == key }) else {
            throw ToolError("\(element.name) has no parameter \(key); parameters: \(element.kind.params.map(\.key).joined(separator: ", "))")
        }
        guard let spec = arguments["measure"] as? [String: Any] else { throw ToolError("\"measure\" should say what to measure") }
        var values = try (arguments["values"] as? [Any])?.map { try Self.number($0, "values") ?? 0 } ?? []
        if values.isEmpty {
            guard let start = try Self.number(arguments["start"], "start"), let stop = try Self.number(arguments["stop"], "stop") else {
                throw ToolError("Give \"values\", or \"start\" and \"stop\"")
            }
            let points = max(2, min(100, (arguments["points"] as? NSNumber)?.intValue ?? 11))
            let logarithmic = arguments["logarithmic"] as? Bool ?? (start > 0 && stop / start >= 10)
            values = Sweep.values(from: start, to: stop, count: points, logarithmic: logarithmic)
        }
        guard values.count <= 100 else { throw ToolError("At most 100 values") }
        let wallStart = Date()
        var rows: [[String: Any]] = []
        var truncated = false
        for value in values {
            if Date().timeIntervalSince(wallStart) > Self.maxWallSeconds {
                truncated = true
                break
            }
            var variant = circuit
            variant.elements[index][param: key] = value
            var row: [String: Any] = ["value": value]
            do {
                for (name, metric) in try measure(variant, spec) { row[name] = metric }
            } catch {
                row["error"] = "\(error)"
            }
            rows.append(row)
        }
        return ["part": element.name, "parameter": key, "rows": rows, "truncated": truncated,
                "wall_seconds": Date().timeIntervalSince(wallStart)]
    }

    func optimize(_ arguments: [String: Any]) throws -> Any {
        guard let spec = arguments["measure"] as? [String: Any] else { throw ToolError("\"measure\" should say what to measure") }
        guard let given = arguments["parameters"] as? [[String: Any]], !given.isEmpty, given.count <= 12 else {
            throw ToolError("\"parameters\" should list 1 to 12 values to change")
        }
        struct Knob {
            var index: Int, key: String, low: Double, high: Double, log: Bool
            var passive: Bool
            func value(_ u: Double) -> Double { log ? low * pow(high / low, u) : low + (high - low) * u }
            func unit(_ v: Double) -> Double {
                let u = log ? Foundation.log(v / low) / Foundation.log(high / low) : (v - low) / (high - low)
                return u.isFinite ? min(max(u, 0), 1) : 0.5
            }
        }
        var knobs: [Knob] = []
        for entry in given {
            let index = try index(ofPart: try Self.text(entry, "part"))
            let key = try Self.text(entry, "parameter")
            let element = circuit.elements[index]
            guard let spec = element.kind.params.first(where: { $0.key == key }) else {
                throw ToolError("\(element.name) has no parameter \(key); parameters: \(element.kind.params.map(\.key).joined(separator: ", "))")
            }
            let low = try Self.number(entry["min"], "min") ?? spec.range.lowerBound
            let high = try Self.number(entry["max"], "max") ?? spec.range.upperBound
            guard high > low else { throw ToolError("\(element.name) \(key): min should be below max") }
            let log = entry["log"] as? Bool ?? (low > 0 && high / low >= 10)
            guard !log || low > 0 else { throw ToolError("\(element.name) \(key): a log scale needs a positive min") }
            let passive = ["resistance", "capacitance", "inductance"].contains(key)
            knobs.append(Knob(index: index, key: key, low: low, high: high, log: log, passive: passive))
        }
        struct Target {
            var metric: String, value: Double?, low: Double?, high: Double?, goal: Double, weight: Double
            /// What a goal to minimize or maximize counts in: the metric's size at the start (the ratio to a quantity's
            /// own size would always be ±1, with nothing for the search to follow)
            var reference = 1.0
            /// dB and degrees count as they are; anything else relative to the target
            func scale(_ reference: Double) -> Double {
                metric.contains("db") || metric.contains("deg") ? 1 : max(abs(reference), 1e-12)
            }
        }
        guard let targetList = arguments["targets"] as? [[String: Any]], !targetList.isEmpty else { throw ToolError("\"targets\" should say what to achieve") }
        var targets = try targetList.map { entry -> Target in
            let goal = (entry["goal"] as? String)?.lowercased()
            guard goal == nil || goal == "minimize" || goal == "maximize" else { throw ToolError("\"goal\" should be minimize or maximize") }
            return Target(metric: try Self.text(entry, "metric"), value: try Self.number(entry["value"], "value"),
                          low: try Self.number(entry["min"], "min"), high: try Self.number(entry["max"], "max"),
                          goal: goal == "minimize" ? 1 : goal == "maximize" ? -1 : 0, weight: try Self.number(entry["weight"], "weight") ?? 1)
        }
        func variant(at values: [Double]) -> Circuit {
            var copy = self.circuit
            for (knob, value) in zip(knobs, values) { copy.elements[knob.index][param: knob.key] = value }
            return copy
        }
        // the starting point measured first: a measurement that fails, or lacks a metric, is a mistake in the request
        let initial = try measure(circuit, spec)
        let absent = targets.map(\.metric).filter { initial[$0] == nil }
        guard absent.isEmpty else {
            throw ToolError("No measurement named \(absent.joined(separator: ", ")); the measurement gives \(initial.keys.sorted().joined(separator: ", "))")
        }
        for k in targets.indices { targets[k].reference = targets[k].scale(initial[targets[k].metric] ?? 1) }
        func cost(_ values: [Double]) -> (cost: Double, metrics: [String: Double]) {
            guard let metrics = try? measure(variant(at: values), spec) else { return (1e12, [:]) }
            var total = 0.0
            for target in targets {
                guard let m = metrics[target.metric] else {
                    // missing at this trial point (no -3 dB corner in range, no oscillation): a poor point
                    total += 1e6
                    continue
                }
                if let value = target.value {
                    let e = (m - value) / target.scale(value)
                    total += target.weight * e * e
                }
                if let low = target.low, m < low {
                    let e = (low - m) / target.scale(low)
                    total += target.weight * e * e
                }
                if let high = target.high, m > high {
                    let e = (m - high) / target.scale(high)
                    total += target.weight * e * e
                }
                if target.goal != 0 { total += target.weight * target.goal * m / target.reference }
            }
            return (total, metrics)
        }
        let limit = max(10, min(1000, (arguments["evaluations"] as? NSNumber)?.intValue ?? 150))
        let wallStart = Date()
        let start = knobs.map { $0.unit(circuit.elements[$0.index][param: $0.key]) }
        let found = Optimizer.minimize({ point in
            Date().timeIntervalSince(wallStart) > Self.maxWallSeconds ? .greatestFiniteMagnitude : cost(zip(knobs, point).map { $0.value($1) }).cost
        }, start: start, evaluations: limit)
        var values = zip(knobs, found.point).map { $0.value($1) }
        var best = cost(values)
        var evaluations = found.evaluations
        // standard values: the nearest of each, then whichever neighbour helps, until none does
        if let size = (arguments["series"] as? NSNumber)?.intValue {
            guard ESeries.mantissas(size) != nil else { throw ToolError("\"series\" should be 12, 24 or 96") }
            for (k, knob) in knobs.enumerated() where knob.passive {
                if let around = ESeries.around(values[k], series: size) { values[k] = around.nearest }
            }
            best = cost(values)
            var improved = true
            while improved && evaluations < limit + 100 {
                improved = false
                for (k, knob) in knobs.enumerated() where knob.passive {
                    guard let around = ESeries.around(values[k], series: size) else { continue }
                    for candidate in [around.below, around.above] where candidate >= knob.low * 0.999 && candidate <= knob.high * 1.001 {
                        var trial = values
                        trial[k] = candidate
                        let result = cost(trial)
                        evaluations += 1
                        if result.cost < best.cost {
                            values = trial
                            best = result
                            improved = true
                        }
                    }
                }
            }
        }
        if arguments["apply"] as? Bool ?? true {
            change("Optimize") { circuit in
                for (knob, value) in zip(knobs, values) { circuit.elements[knob.index][param: knob.key] = value }
            }
        }
        return [
            "values": zip(knobs, values).map { ["part": circuit.elements[$0.index].name, "parameter": $0.key, "value": $1] },
            "cost": best.cost, "metrics": best.metrics, "evaluations": evaluations,
            "wall_seconds": Date().timeIntervalSince(wallStart),
            "targets": targets.map { target -> [String: Any] in
                var entry: [String: Any] = ["metric": target.metric]
                if let m = best.metrics[target.metric] { entry["achieved"] = m }
                if let v = target.value { entry["wanted"] = v }
                return entry
            },
        ]
    }

    func monteCarlo(_ arguments: [String: Any]) throws -> Any {
        guard let spec = arguments["measure"] as? [String: Any] else { throw ToolError("\"measure\" should say what to measure") }
        let runs = max(1, min(500, (arguments["runs"] as? NSNumber)?.intValue ?? 50))
        let seed = UInt64(truncatingIfNeeded: (arguments["seed"] as? NSNumber)?.int64Value ?? 1)
        var tolerances = Tolerances()
        if let given = arguments["tolerances"] as? [String: Any] {
            for (key, value) in given where key != "parts" {
                guard let fraction = try Self.number(value, key), fraction >= 0, fraction < 1 else { throw ToolError("\(key) should be a fraction from 0 to 1") }
                switch key {
                case "resistors": tolerances.resistors = fraction
                case "capacitors": tolerances.capacitors = fraction
                case "inductors": tolerances.inductors = fraction
                case "transistor_gain": tolerances.transistorGain = fraction
                case "fets": tolerances.fets = fraction
                default: throw ToolError("Unknown tolerance \(key): resistors, capacitors, inductors, transistor_gain, fets, parts")
                }
            }
            for (name, value) in given["parts"] as? [String: Any] ?? [:] {
                guard let fraction = try Self.number(value, name), fraction >= 0, fraction < 1 else { throw ToolError("\(name) should be a fraction from 0 to 1") }
                tolerances.parts[circuit.elements[try index(ofPart: name)].id] = fraction
            }
        }
        let wallStart = Date()
        let nominal = try measure(circuit, spec)
        var samples: [String: [(run: Int, value: Double)]] = [:]
        var failed = 0, done = 0
        for run in 1...runs {
            if Date().timeIntervalSince(wallStart) > Self.maxWallSeconds { break }
            done += 1
            guard let metrics = try? measure(tolerances.variant(of: circuit, seed: seed, run: run), spec) else {
                failed += 1
                continue
            }
            for (name, value) in metrics { samples[name, default: []].append((run, value)) }
        }
        var results: [String: Any] = [:]
        for (name, values) in samples {
            guard let summary = Tolerances.summary(values.map(\.value)) else { continue }
            var entry: [String: Any] = [
                "mean": summary.mean, "std": summary.standardDeviation, "min": summary.minimum, "max": summary.maximum,
                "p5": summary.low, "p95": summary.high,
            ]
            if let value = nominal[name] { entry["nominal"] = value }
            if let low = values.min(by: { $0.value < $1.value }) { entry["min_run"] = low.run }
            if let high = values.max(by: { $0.value < $1.value }) { entry["max_run"] = high.run }
            results[name] = entry
        }
        return ["runs": done, "failed": failed, "seed": seed, "metrics": results, "wall_seconds": Date().timeIntervalSince(wallStart)]
    }

    // MARK: - Sound

    func spectrum(_ arguments: [String: Any]) throws -> Any {
        let probe = try probe(try Self.text(arguments, "probe"))
        let duration = try Self.number(arguments["duration"], "duration") ?? 0.5
        let settle = try Self.number(arguments["settle"], "settle") ?? 0.2
        let maxFrequency = try Self.number(arguments["max_frequency"], "max_frequency") ?? 20_000
        guard duration > 0, settle >= 0, maxFrequency > 0 else { throw ToolError("duration and max_frequency should be positive, settle not negative") }
        let timeStep = min(Pacing.suggest(for: circuit).timeStep, 1 / (4 * maxFrequency))
        let total = ((duration + settle) / timeStep).rounded(.up)
        guard total <= Double(Self.maxSteps) else {
            throw ToolError("That is \(Int(total)) steps; at most \(Self.maxSteps). Use a shorter duration or a lower max_frequency.")
        }
        let events = try Self.keyboardEvents(arguments["keyboard"])
        let simulator = Simulator(circuit: circuit, timeStep: timeStep)
        if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
        let settleSteps = Int((settle / timeStep).rounded())
        let wallStart = Date()
        var values: [Double] = []
        values.reserveCapacity(Int(total) - settleSteps)
        var nextEvent = 0
        for step in 0..<Int(total) {
            while nextEvent < events.count && events[nextEvent].at <= simulator.time + timeStep / 2 {
                simulator.keyboard = Simulator.KeyboardState(note: events[nextEvent].note ?? simulator.keyboard.note, gate: events[nextEvent].note != nil)
                nextEvent += 1
            }
            simulator.step()
            if simulator.isFailed { break }
            if step >= settleSteps { values.append(probe.read(simulator)) }
            if step % 4096 == 0 && Date().timeIntervalSince(wallStart) > Self.maxWallSeconds { break }
        }
        if simulator.isFailed { throw ToolError("The simulation failed: \(simulator.problems.joined(separator: " "))") }
        guard let spectrum = Spectrum.analyze(values, interval: timeStep, maxFrequency: maxFrequency) else {
            throw ToolError("Too short to analyse: record at least 64 steps (a longer duration)")
        }
        func decibels(_ a: Double) -> Double { 20 * log10(max(a, 1e-15)) }
        var result: [String: Any] = [
            "probe": probe.label, "resolution_hz": spectrum.resolution, "max_frequency": spectrum.maxFrequency,
            "rms": spectrum.rms, "mean": spectrum.mean, "time_step": timeStep,
        ]
        if let f0 = spectrum.fundamental { result["fundamental_hz"] = f0 }
        if let thd = spectrum.thd { result["thd_percent"] = thd * 100 }
        let reference = spectrum.harmonics.first?.amplitude ?? 0
        result["harmonics"] = spectrum.harmonics.map { harmonic -> [String: Any] in
            var entry: [String: Any] = ["n": harmonic.number, "frequency": harmonic.frequency, "amplitude": harmonic.amplitude,
                                        "level_db": decibels(harmonic.amplitude)]
            if reference > 0 { entry["relative_db"] = decibels(harmonic.amplitude / reference) }
            return entry
        }
        // the strongest peaks that are not harmonics: hum, intermodulation, aliasing…
        let a = spectrum.amplitudes
        let loudest = a.dropFirst(3).max() ?? 0
        let harmonicBins = Set(spectrum.harmonics.flatMap { h -> [Int] in
            let c = Int((h.frequency / spectrum.binWidth).rounded())
            return Array((c - 3)...(c + 3))
        })
        let peaks = (3..<max(3, a.count - 1)).filter {
            a[$0] > a[$0 - 1] && a[$0] >= a[$0 + 1] && a[$0] > loudest * 1e-3 && !harmonicBins.contains($0)
        }
        .sorted { a[$0] > a[$1] }
        .prefix(8)
        result["other_peaks"] = peaks.map { ["frequency": spectrum.frequency(ofBin: $0), "level_db": decibels(a[$0])] }
        return result
    }

    func setAudioInput(_ arguments: [String: Any]) throws -> Any {
        let index = try index(ofPart: try Self.text(arguments, "part"))
        guard circuit.elements[index].kind == .audioInput else { throw ToolError("\(circuit.elements[index].name) is not an audio input") }
        var clip: AudioClip?
        if let path = arguments["path"] as? String, !path.isEmpty {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let data: Data
            do { data = try Data(contentsOf: url) } catch { throw ToolError("Can't read \(path)") }
            do { clip = try AudioClip(name: url.deletingPathExtension().lastPathComponent, wav: data) } catch {
                throw ToolError("\(path): \(error)")
            }
        }
        let level = try Self.number(arguments["level"], "level")
        let loop = arguments["loop"] as? Bool
        change("Choose Sound") {
            $0.elements[index].audio = clip
            $0.elements[index][param: "input"] = 0
            if let level { $0.elements[index][param: "level"] = level }
            if let loop { $0.elements[index][param: "loop"] = loop ? 1 : 0 }
        }
        let playing = clip ?? AudioClip.guitarRiff
        return ["part": circuit.elements[index].name, "sound": playing.name, "seconds": playing.duration,
                "sample_rate": playing.sampleRate, "level": circuit.elements[index][param: "level"]]
    }

    func renderAudio(_ arguments: [String: Any]) throws -> Any {
        let path = (try Self.text(arguments, "path") as NSString).expandingTildeInPath
        guard let duration = try Self.number(arguments["duration"], "duration"), duration > 0, duration <= 120 else {
            throw ToolError("\"duration\" should be between 0 and 120 seconds")
        }
        let output: Int
        if let name = arguments["output"] as? String, !name.isEmpty {
            output = try index(ofPart: name)
        } else if let speaker = circuit.elements.firstIndex(where: { $0.kind == .speaker }) {
            output = speaker
        } else {
            throw ToolError("There is no speaker; name the part to record as \"output\"")
        }
        let sampleRate = try Self.number(arguments["sample_rate"], "sample_rate") ?? 48_000
        guard (8000...192_000).contains(sampleRate) else { throw ToolError("\"sample_rate\" should be between 8000 and 192000") }
        let fullScale = try Self.number(arguments["full_scale"], "full_scale")
        if let fullScale, !(fullScale > 0) { throw ToolError("\"full_scale\" should be positive") }
        let events = try Self.keyboardEvents(arguments["keyboard"])
        let knobs = try knobMotions(arguments["knobs"]).map { $0.motion }
        let wallStart = Date()
        let result = AudioRender.render(circuit, output: output, duration: duration, sampleRate: sampleRate, fullScale: fullScale,
                                        keyboard: events, knobs: knobs, deadline: wallStart.addingTimeInterval(Self.maxWallSeconds))
        do {
            try WAV.encode(result.samples, sampleRate: result.sampleRate).write(to: URL(fileURLWithPath: path))
        } catch {
            throw ToolError("Can't write \(path)")
        }
        let seconds = Double(result.samples.count) / result.sampleRate
        var reply: [String: Any] = [
            "saved": path, "seconds": seconds, "sample_rate": result.sampleRate,
            "peak": result.peak, "clipped": result.clipped, "wall_seconds": Date().timeIntervalSince(wallStart),
            "truncated": seconds < duration - 0.5 / sampleRate,
        ]
        if !result.problems.isEmpty { reply["problems"] = result.problems }
        return reply
    }

    static func keyboardEvents(_ value: Any?) throws -> [(at: Double, note: Double?)] {
        guard let value else { return [] }
        guard let list = value as? [[String: Any]] else { throw ToolError("\"keyboard\" should be a list of {\"at\": seconds, \"note\": 60} or {\"at\": seconds, \"off\": true}") }
        var events: [(at: Double, note: Double?)] = []
        for entry in list {
            let at = try number(entry["at"], "at") ?? 0
            if entry["off"] as? Bool == true {
                events.append((at, nil))
            } else if let number = entry["note"] as? NSNumber, number.doubleValue.isFinite, abs(number.doubleValue) < 1000 {
                events.append((at, number.doubleValue))
            } else if let name = entry["note"] as? String, let note = noteNumber(name) {
                events.append((at, note))
            } else {
                throw ToolError("Each keyboard event needs \"note\" (a MIDI number such as 60, or a name such as \"C4\" or \"F#3\") or \"off\": true")
            }
        }
        return events.sorted { $0.at < $1.at }
    }

    /// MIDI note number of a note name such as "C4" (60), "A4" (69), "F#3" or "Bb2"
    static func noteNumber(_ name: String) -> Double? {
        NoteName.number(name)
    }

    /// A part terminal on the named net: (element index, terminal index)
    private func terminal(onNet net: String) -> (Int, Int)? {
        for entry in NetlistExtractor.netlist(from: circuit) {
            guard let (terminal, _) = entry.connections.first(where: { $0.value == net }),
                  let index = circuit.elements.firstIndex(where: { $0.id == entry.id }),
                  let t = circuit.elements[index].terminalNames.firstIndex(of: terminal) else { continue }
            return (index, t)
        }
        if let label = circuit.elements.firstIndex(where: { $0.kind == .netLabel && $0.name == net }) { return (label, 0) }
        return nil
    }

    func measure() -> Any {
        guard let simulator = liveSimulator else { return ["note": "Nothing simulated yet: call simulate first"] }
        var nets: [String: Double] = [:]
        for entry in NetlistExtractor.netlist(from: circuit) {
            guard let index = circuit.elements.firstIndex(where: { $0.id == entry.id }) else { continue }
            let voltages = simulator.terminalVoltages(index)
            for (terminal, net) in entry.connections where nets[net] == nil {
                if let t = circuit.elements[index].terminalNames.firstIndex(of: terminal), t < voltages.count { nets[net] = voltages[t] }
            }
        }
        var parts: [String: Any] = [:]
        for (i, element) in circuit.elements.enumerated() where ![.wire, .ground, .netLabel, .text].contains(element.kind) {
            parts[element.name] = [
                "voltage": simulator.voltageAcross(i), "current": simulator.current(i),
                "power": simulator.value(.power, of: i),
                "terminals": Dictionary(zip(element.terminalNames, simulator.terminalVoltages(i))) { first, _ in first },
            ] as [String: Any]
        }
        return ["time": simulator.time, "nets": nets, "parts": parts]
    }

    func frequencyResponse(_ arguments: [String: Any]) throws -> Any {
        let sourceName = try Self.text(arguments, "source")
        let sourceIndex = try index(ofPart: sourceName)
        let method = (arguments["method"] as? String ?? "ac").lowercased()
        guard method == "ac" || method == "transient" else { throw ToolError("\"method\" should be ac or transient") }
        let small = method == "ac"
        let limit = small ? 2000 : 200
        var frequencies = try (arguments["frequencies"] as? [Any])?.map { try Self.number($0, "frequencies") ?? 0 } ?? []
        if frequencies.isEmpty {
            let start = try Self.number(arguments["start"], "start") ?? 10
            let stop = try Self.number(arguments["stop"], "stop") ?? 100_000
            let perDecade = max(1, min(200, (arguments["points_per_decade"] as? NSNumber)?.intValue ?? (small ? 20 : 5)))
            guard start > 0, stop > start else { throw ToolError("Need 0 < start < stop") }
            let count = (log10(stop / start) * Double(perDecade)).rounded() + 1
            guard count.isFinite, count <= Double(limit) else { throw ToolError("At most \(limit) frequencies") }
            frequencies = FrequencySweep.logarithmic(from: start, to: stop, pointsPerDecade: perDecade)
        }
        guard frequencies.count <= limit else { throw ToolError("At most \(limit) frequencies") }
        guard frequencies.allSatisfy({ $0.isFinite && $0 > 0 && $0 < 1e10 }) else {
            throw ToolError("Frequencies should be positive and below 10 GHz")
        }
        if small { return try smallSignalResponse(arguments, source: sourceIndex, frequencies: frequencies) }
        guard circuit.elements[sourceIndex].kind == .acVoltage else { throw ToolError("\(sourceName) should be an AC voltage source") }
        let output = try probe(try Self.text(arguments, "output"))
        let wallStart = Date()
        var previousPhase: Double?
        // long enough for the slowest part of the circuit to settle, and at least 10 cycles
        let settle = 5 * (Pacing.slowestTimeScale(of: circuitWithoutSources()) ?? 0)
        let input = Probe(label: sourceName) { $0.voltageAcross(sourceIndex) }
        var rows: [[String: Any]] = []
        for frequency in frequencies where frequency > 0 {
            var test = circuit
            test.elements[sourceIndex][param: "frequency"] = frequency
            let samplesPerCycle = 64
            let timeStep = 1 / (frequency * Double(samplesPerCycle))
            let measureCycles = 4
            // settle for the slowest part of the circuit, within the step limit (high frequencies take the most steps)
            let wanted = max(10, (settle * frequency).rounded(.up))
            let affordable = Double(Self.maxSteps / samplesPerCycle - measureCycles)
            let settled = wanted.isFinite && wanted <= affordable
            let settleCycles = Int(settled ? wanted : max(10, affordable))
            let total = (settleCycles + measureCycles) * samplesPerCycle
            guard Date().timeIntervalSince(wallStart) < 300 else {
                rows.append(["frequency": frequency, "error": "skipped: the sweep ran out of time (5 minutes)"])
                continue
            }
            let simulator = Simulator(circuit: test, timeStep: timeStep)
            var inPhase = (0.0, 0.0)
            var outPhase = (0.0, 0.0)
            for step in 1...total {
                simulator.step()
                guard step > settleCycles * samplesPerCycle else { continue }
                let angle = 2 * Double.pi * frequency * simulator.time
                let x = input.read(simulator)
                let y = output.read(simulator)
                if simulator.isFailed { break }
                inPhase.0 += x * cos(angle)
                inPhase.1 -= x * sin(angle)
                outPhase.0 += y * cos(angle)
                outPhase.1 -= y * sin(angle)
            }
            let inputAmplitude = hypot(inPhase.0, inPhase.1)
            let outputAmplitude = hypot(outPhase.0, outPhase.1)
            let gain = inputAmplitude > 0 ? outputAmplitude / inputAmplitude : 0
            if simulator.isFailed {
                rows.append(["frequency": frequency, "error": simulator.problems.joined(separator: " ")])
                continue
            }
            var phase = (atan2(outPhase.1, outPhase.0) - atan2(inPhase.1, inPhase.0)) * 180 / .pi
            while phase > 180 { phase -= 360 }
            while phase <= -180 { phase += 360 }
            // continuous from one frequency to the next, so a third-order roll-off reads −270°, not +90°
            if let previous = previousPhase {
                while phase - previous > 180 { phase -= 360 }
                while phase - previous < -180 { phase += 360 }
            }
            previousPhase = phase
            var row: [String: Any] = ["frequency": frequency, "gain": gain, "gain_db": 20 * log10(max(gain, 1e-12)), "phase_deg": phase]
            if !settled { row["settled"] = false }
            rows.append(row)
        }
        return ["source": sourceName, "output": output.label, "method": "transient", "points": rows]
    }

    /// frequency_response by small-signal analysis around the operating point the circuit settles to
    private func smallSignalResponse(_ arguments: [String: Any], source: Int, frequencies: [Double]) throws -> Any {
        let sourceName = circuit.elements[source].name
        let kind = circuit.elements[source].kind
        guard kind.isVoltageSource || kind == .currentSource else { throw ToolError("\(sourceName) should be a voltage or current source") }
        let spec = try Self.text(arguments, "output")
        let settle = try Self.number(arguments["settle"], "settle")
        if let settle, !(settle >= 0 && settle < 1000) { throw ToolError("\"settle\" should be from 0 to 1000 seconds") }
        let wallStart = Date()
        let simulator = Simulator.settled(circuit, holding: source, duration: settle)
        if simulator.isFailed { throw ToolError(simulator.problems.joined(separator: " ")) }
        let (plus, minus) = try smallSignalNodes(spec, simulator)
        guard let model = simulator.smallSignalModel(),
              let response = model.response(input: source, plus: plus, minus: minus, frequencies: frequencies) else {
            throw ToolError("The linearised circuit can't be solved. Look for parts left floating without a DC path.")
        }
        let phases = FrequencySweep.unwrappedPhases(response)
        let gains = response.map(\.magnitude)
        var rows: [[String: Any]] = []
        for (k, frequency) in frequencies.enumerated() {
            rows.append(["frequency": frequency, "gain": gains[k], "gain_db": 20 * log10(max(gains[k], 1e-15)), "phase_deg": phases[k]])
        }
        var result: [String: Any] = [
            "source": sourceName, "output": spec, "method": "ac", "points": rows,
            "operating_point": ["time": simulator.time, "output_dc": simulator.nodeVoltage(plus) - simulator.nodeVoltage(minus)],
            "wall_seconds": Date().timeIntervalSince(wallStart),
        ]
        if let peak = gains.indices.max(by: { gains[$0] < gains[$1] }) {
            let peakDB = 20 * log10(max(gains[peak], 1e-15))
            result["peak"] = ["frequency": frequencies[peak], "gain_db": peakDB]
            // where the gain crosses 3 dB below the peak, interpolated on the log-frequency scale
            var corners: [Double] = []
            let level = peakDB - 3
            for k in 1..<max(1, gains.count) {
                let a = 20 * log10(max(gains[k - 1], 1e-15)) - level
                let b = 20 * log10(max(gains[k], 1e-15)) - level
                guard (a < 0) != (b < 0), a != b else { continue }
                let f = a / (a - b)
                corners.append(frequencies[k - 1] * pow(frequencies[k] / frequencies[k - 1], f))
            }
            result["minus_3db"] = corners
        }
        if !simulator.problems.isEmpty { result["problems"] = simulator.problems }
        return result
    }

    /// The nodes a voltage probe reads, plus and minus, for small-signal analysis
    private func smallSignalNodes(_ spec: String, _ simulator: Simulator) throws -> (Int, Int) {
        let trimmed = spec.trimmingCharacters(in: .whitespaces)
        guard let open = trimmed.firstIndex(of: "("), trimmed.hasSuffix(")"), trimmed[..<open].uppercased() == "V" else {
            throw ToolError("For ac, the output should be a voltage: V(net), V(part) or V(part.terminal); use method transient for I, P or R")
        }
        let target = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
        if let dot = target.lastIndex(of: "."), circuit.elements.contains(where: { $0.name == String(target[..<dot]) }) {
            let index = try index(ofPart: String(target[..<dot]))
            let terminal = String(target[target.index(after: dot)...])
            guard let t = NetlistLayout.terminalIndex(terminal, of: circuit.elements[index]) else {
                throw ToolError("\(target[..<dot]) has no terminal \(terminal); terminals: \(circuit.elements[index].terminalNames.joined(separator: ", "))")
            }
            return (simulator.nodes(of: index)[t], 0)
        }
        if target.uppercased() == "GND" || target == "0" { return (0, 0) }
        if !circuit.elements.contains(where: { $0.kind != .netLabel && $0.name == target }), let (index, t) = terminal(onNet: target) {
            return (simulator.nodes(of: index)[t], 0)
        }
        let index = try index(ofPart: target)
        guard let nodes = simulator.acrossNodes(index) else { throw ToolError("\(target) has no voltage to probe") }
        return (nodes.plus, nodes.minus)
    }

    /// The circuit without its sources' own periods, for estimating how long it takes to settle
    private func circuitWithoutSources() -> Circuit {
        var copy = circuit
        copy.elements.removeAll { [.acVoltage, .squareVoltage, .noiseVoltage, .audioInput].contains($0.kind) }
        return copy
    }

    // MARK: - Files

    func importSpice(_ arguments: [String: Any]) throws -> Any {
        var text = arguments["netlist"] as? String ?? ""
        // the files the deck includes, beside it (or, for a deck given as text, from the home folder)
        var deck = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("deck.cir")
        if text.isEmpty, let path = arguments["path"] as? String, !path.isEmpty {
            deck = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            // LTspice writes its netlists in UTF-16 or Windows-1252, not always UTF-8
            guard let data = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) else {
                throw ToolError("Can't read \(path)")
            }
            guard let decoded = [String.Encoding.utf8, .utf16, .windowsCP1252].lazy
                .compactMap({ String(data: data, encoding: $0) }).first else { throw ToolError("Can't read \(path) as text") }
            text = decoded
        }
        guard !text.isEmpty else { throw ToolError("Give the netlist as \"netlist\" or a file as \"path\"") }
        let (imported, warnings) = try SpiceNetlist.circuit(from: text, include: SpiceNetlist.fileIncluder(deck: deck))
        replace(imported, "Import SPICE Netlist")
        var result = describe()
        result["left_out"] = warnings
        return result
    }

    func importModel(_ arguments: [String: Any]) throws -> Any {
        let imported: (block: BlockDefinition, warnings: [String])
        var known: MakerModelCatalog.Model?
        if let part = arguments["part"] as? String, !part.isEmpty {
            // from its maker
            guard let model = MakerModelCatalog.model(part) else {
                throw ToolError("JSpice doesn't know where to download \(part); it knows \(MakerModelCatalog.models.map(\.part).joined(separator: ", "))")
            }
            known = model
            do { imported = try MakerModelCatalog.download(model) } catch { throw ToolError("\(error)") }
        } else {
            guard let path = arguments["path"] as? String, !path.isEmpty else { throw ToolError("Give the model file as \"path\", or a \"part\"") }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard let data = FileManager.default.contents(atPath: url.path) else { throw ToolError("Can't read \(path)") }
            do {
                imported = try MakerModels.block(from: data, file: url.lastPathComponent, subcircuit: arguments["subcircuit"] as? String,
                                                 url: arguments["url"] as? String, include: SpiceNetlist.fileIncluder(deck: url))
            } catch {
                throw ToolError("\(error)")
            }
        }
        let block = imported.block
        try BlockLibrary.save(block)
        blocks[block.name] = block
        let pins = block.source?.pins ?? block.terminalNames
        var result: [String: Any] = [
            "block": block.name, "pins": pins, "left_out": imported.warnings,
            "source": ["file": block.source?.file ?? "", "sha256": block.source?.sha256 ?? "", "header": block.source?.header ?? []],
        ]
        if (arguments["measure"] as? Bool) ?? (pins.count == 5) {
            let supply = (arguments["supply"] as? Double) ?? (arguments["supply"] as? Int).map(Double.init) ?? known?.supply ?? 15
            do {
                let f = try MakerModels.measureOpAmp(block, pins: pins, supply: supply, load: known?.load ?? 10_000,
                                                     slewGain: known?.slewGain ?? 1)
                var figures: [String: Any] = [
                    "supply": supply, "offset_v": f.offset, "supply_current_a": f.supplyCurrent, "open_loop_gain_db": f.openLoopGain,
                    "swing_high_v": f.swingHigh, "swing_low_v": f.swingLow, "summary": f.lines,
                ]
                if let v = f.gainBandwidth { figures["gain_bandwidth_hz"] = v }
                if let v = f.unityGain { figures["unity_gain_hz"] = v }
                if let v = f.phaseMargin { figures["phase_margin_deg"] = v }
                if let v = f.slewRise { figures["slew_rise_v_per_us"] = v / 1e6 }
                if let v = f.slewFall { figures["slew_fall_v_per_us"] = v / 1e6 }
                if let known {
                    figures["datasheet"] = known.datasheet
                    figures["compared"] = MakerModelCatalog.comparison(known, f)
                    result["notes"] = known.notes
                }
                result["figures"] = figures
            } catch {
                result["figures_error"] = "\(error)"
            }
        }
        return result
    }

    func exportSpice(_ arguments: [String: Any]) throws -> Any {
        let deck = SpiceNetlist.export(circuit)
        if let path = arguments["path"] as? String, !path.isEmpty {
            let file = (path as NSString).expandingTildeInPath
            do { try deck.write(toFile: file, atomically: true, encoding: .utf8) } catch { throw ToolError("Can't write \(path)") }
            return ["saved": file, "netlist": deck]
        }
        return ["netlist": deck]
    }

    func exportKiCad(_ arguments: [String: Any]) throws -> Any {
        let export = KiCadNetlist.export(circuit)
        var result: [String: Any] = ["components": export.components, "nets": export.nets, "unassigned_footprints": export.unassigned,
                                     "notes": export.notes]
        if let path = arguments["path"] as? String, !path.isEmpty {
            let file = (path as NSString).expandingTildeInPath
            do { try export.text.write(toFile: file, atomically: true, encoding: .utf8) } catch { throw ToolError("Can't write \(path)") }
            result["saved"] = file
        } else {
            result["netlist"] = export.text
        }
        return result
    }

    func captureSchematic(_ arguments: [String: Any]) throws -> Any {
        let path = (try Self.text(arguments, "path") as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { throw ToolError("No file at \(path)") }
        let key = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? ""
        guard !key.isEmpty else {
            throw ToolError("capture_schematic needs ANTHROPIC_API_KEY in the MCP server's environment; without it, look at the drawing yourself and call build_circuit")
        }
        let hint = arguments["hint"] as? String
        // the tools are synchronous: wait for the reading, which runs on its own
        let box = CaptureBox()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await SchematicCapture.capture(URL(fileURLWithPath: path), key: key, hint: hint)) }
            catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        switch box.result {
        case .success(let capture)?:
            replace(capture.circuit, "Capture Schematic")
            var result = describe()
            result["notes"] = capture.notes
            result["uncertain"] = capture.uncertain
            result["attempts"] = capture.attempts
            if !capture.title.isEmpty { result["title"] = capture.title }
            return result
        case .failure(let error)?:
            throw ToolError("\(error)")
        case nil:
            throw ToolError("The reading did not finish")
        }
    }

    func breadboard(_ arguments: [String: Any] = [:]) throws -> Any {
        let name = (arguments["size"] as? String ?? "full").lowercased()
        guard let size = Breadboard.Size(rawValue: name) else { throw ToolError("\"size\" should be \"full\", \"half\" or \"mini\", not \"\(name)\"") }
        let layout = Breadboard.layout(circuit, size: size)
        func legs(_ legs: [Breadboard.Leg]) -> [[String: Any]] {
            legs.map { ["leg": $0.name, "hole": $0.hole.description, "net": $0.net.isEmpty ? "(free)" : $0.net] }
        }
        var rails: [String: String] = [:]
        for (rail, net) in layout.rails { rails[rail.name] = net }
        return [
            "columns": layout.width,
            "boards": "\(layout.boards) × " + size.title.lowercased(),
            "rails": rails,
            "parts": layout.placements.map { placement -> [String: Any] in
                var item: [String: Any] = ["name": placement.name, "part": placement.title, "legs": legs(placement.legs)]
                if let note = placement.note { item["note"] = note }
                return item
            },
            "jumpers": layout.jumpers.map { ["from": $0.from.description, "to": $0.to.description, "net": $0.net] },
            "off_board": layout.offBoard.map { ["name": $0.name, "what": $0.title, "wires": legs($0.wires)] },
            "notes": layout.notes,
            "problems": Breadboard.verify(layout),
        ] as [String: Any]
    }

    func stripboard() -> Any {
        let layout = Stripboard.layout(circuit)
        func legs(_ legs: [Stripboard.Leg]) -> [[String: Any]] {
            legs.map { ["leg": $0.name, "hole": $0.hole.description, "net": $0.net.isEmpty ? "(free)" : $0.net] }
        }
        var supplies: [String: String] = [:]
        for (row, net) in layout.buses { supplies["strip " + Stripboard.letters(row)] = net }
        return [
            "strips": layout.rows,
            "holes": layout.columns,
            "supply_strips": supplies,
            "parts": layout.placements.map { placement -> [String: Any] in
                var item: [String: Any] = ["name": placement.name, "part": placement.title, "legs": legs(placement.legs)]
                if let note = placement.note { item["note"] = note }
                return item
            },
            "cuts": layout.cuts.sorted { ($0.row, $0.column) < ($1.row, $1.column) }.map(\.description),
            "links": layout.links.map { ["from": $0.from.description, "to": $0.to.description, "net": $0.net] },
            "off_board": layout.offBoard.map { ["name": $0.name, "what": $0.title, "wires": legs($0.wires)] },
            "notes": layout.notes,
            "problems": Stripboard.verify(layout),
        ] as [String: Any]
    }

    func perfboard() -> Any {
        let layout = Perfboard.layout(circuit)
        func legs(_ legs: [Perfboard.Leg]) -> [[String: Any]] {
            legs.map { ["leg": $0.name, "hole": $0.hole.description, "net": $0.net.isEmpty ? "(free)" : $0.net] }
        }
        var supplies: [String: String] = [:]
        for (row, net) in layout.buses { supplies["row " + Stripboard.letters(row)] = net }
        return [
            "rows": layout.rows,
            "holes": layout.columns,
            "supply_rows": supplies,
            "parts": layout.placements.map { placement -> [String: Any] in
                var item: [String: Any] = ["name": placement.name, "part": placement.title, "legs": legs(placement.legs)]
                if let note = placement.note { item["note"] = note }
                return item
            },
            "trails": layout.trails.map {
                ["from": Perfboard.Hole(row: $0.row, column: $0.from).description, "to": Perfboard.Hole(row: $0.row, column: $0.to).description,
                 "net": $0.net]
            },
            "links": layout.links.map { ["from": $0.from.description, "to": $0.to.description, "net": $0.net] },
            "off_board": layout.offBoard.map { ["name": $0.name, "what": $0.title, "wires": legs($0.wires)] },
            "notes": layout.notes,
            "problems": Perfboard.verify(layout),
        ] as [String: Any]
    }

    func boardSheet(_ arguments: [String: Any]) throws -> Any {
        let title = circuit.elements.isEmpty ? "Empty circuit" : "JSpice circuit"
        let svg: String
        switch arguments["board"] as? String ?? "breadboard" {
        case "breadboard": svg = BoardSVG.breadboard(Breadboard.layout(circuit), title: title)
        case "half_breadboard": svg = BoardSVG.breadboard(Breadboard.layout(circuit, size: .half), title: title)
        case "mini_breadboard": svg = BoardSVG.breadboard(Breadboard.layout(circuit, size: .mini), title: title)
        case "stripboard": svg = BoardSVG.stripboard(Stripboard.layout(circuit), title: title)
        case "perfboard": svg = BoardSVG.perfboard(Perfboard.layout(circuit), title: title)
        case let other: throw ToolError("\"board\" should be \"breadboard\", \"half_breadboard\", \"mini_breadboard\", \"stripboard\" or \"perfboard\", not \"\(other)\"")
        }
        if let path = arguments["path"] as? String, !path.isEmpty {
            let file = (path as NSString).expandingTildeInPath
            do { try svg.write(toFile: file, atomically: true, encoding: .utf8) } catch { throw ToolError("Can't write \(path)") }
            return ["saved": file, "bytes": svg.utf8.count]
        }
        return ["svg": svg]
    }

    func billOfMaterials(_ arguments: [String: Any]) throws -> Any {
        let bom: [Breadboard.Item]
        switch arguments["board"] as? String ?? "breadboard" {
        case "breadboard": bom = Breadboard.layout(circuit).bom
        case "half_breadboard": bom = Breadboard.layout(circuit, size: .half).bom
        case "mini_breadboard": bom = Breadboard.layout(circuit, size: .mini).bom
        case "stripboard": bom = Stripboard.layout(circuit).bom
        case "perfboard": bom = Perfboard.layout(circuit).bom
        case let other: throw ToolError("\"board\" should be \"breadboard\", \"half_breadboard\", \"mini_breadboard\", \"stripboard\" or \"perfboard\", not \"\(other)\"")
        }
        return ["items": bom.map { ["quantity": $0.quantity, "part": $0.description, "designators": $0.parts] as [String: Any] }]
    }

    func save(_ arguments: [String: Any]) throws -> Any {
        let path = (try Self.text(arguments, "path") as NSString).expandingTildeInPath
        // saved as another file: it keeps its board, rather than looking for one under its new name
        if boardHost == nil, let old = fileURL {
            let new = URL(fileURLWithPath: path)
            let (before, after) = (BoardLink.boardFile(for: old, design: circuit.pcb), BoardLink.boardFile(for: new, design: circuit.pcb))
            if before != after && FileManager.default.fileExists(atPath: before.path) && !FileManager.default.fileExists(atPath: after.path) {
                let sameFolder = before.deletingLastPathComponent().standardizedFileURL == new.deletingLastPathComponent().standardizedFileURL
                var design = circuit.pcb ?? PCBDesign()
                design.board = sameFolder ? before.lastPathComponent : before.path
                change("Keep the Board") { $0.pcb = design }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(circuit).write(to: URL(fileURLWithPath: path))
        if boardHost == nil { fileURL = URL(fileURLWithPath: path) }
        return ["saved": path]
    }

    func open(_ arguments: [String: Any]) throws -> Any {
        let path = (try Self.text(arguments, "path") as NSString).expandingTildeInPath
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        replace(try JSONDecoder().decode(Circuit.self, from: data), "Open")
        if boardHost == nil { fileURL = URL(fileURLWithPath: path) }
        return describe()
    }
}

/// Recorded values of one probe: downsampled samples, and statistics over every step
struct Trace {
    var times: [Double] = []
    var values: [Double] = []
    var kept: [(Double, Double)] = []
    var count = 0
    var sum = 0.0
    var sumOfSquares = 0.0
    var minimum = Double.infinity
    var maximum = -Double.infinity
    var last = 0.0

    mutating func add(_ value: Double, at time: Double, sample: Bool, keep: Bool) {
        guard value.isFinite else { return }
        count += 1
        sum += value
        sumOfSquares += value * value
        minimum = min(minimum, value)
        maximum = max(maximum, value)
        last = value
        if sample {
            times.append(time)
            values.append(value)
        }
        if keep { kept.append((time, value)) }
    }

    /// Frequency from upward crossings of the mean, with hysteresis of a tenth of the peak-to-peak value
    func frequency() -> Double? {
        let mean = sum / Double(max(count, 1))
        let band = (maximum - minimum) * 0.1
        guard band > 0 else { return nil }
        var below = false
        var crossings: [Double] = []
        for (time, value) in kept {
            if value < mean - band { below = true }
            if below && value > mean + band {
                crossings.append(time)
                below = false
            }
        }
        guard crossings.count >= 2 else { return nil }
        return Double(crossings.count - 1) / (crossings.last! - crossings.first!)
    }

    func summary() -> [String: Any] {
        guard count > 0 else { return ["note": "no values"] }
        let mean = sum / Double(count)
        var result: [String: Any] = [
            "min": minimum, "max": maximum, "mean": mean, "rms": (sumOfSquares / Double(count)).squareRoot(),
            "peak_to_peak": maximum - minimum, "final": last, "time": times, "value": values,
        ]
        if let frequency = frequency() { result["frequency"] = frequency }
        return result
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The result of a schematic reading, handed from its task to the waiting tool
private final class CaptureBox: @unchecked Sendable {
    var result: Result<SchematicCapture.Capture, Error>?
}
