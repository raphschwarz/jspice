# AI control (MCP)

JSpice comes with an MCP server, so an AI agent such as Claude can design, simulate and measure circuits: a physics
harness for analog design. This guide covers what the server does, how to connect an agent to it, the tools it offers,
and the command-line modes of the `jspice-mcp` program.

## What the server does

The agent describes a circuit as a netlist: parts, models and the nets their terminals join. JSpice draws it as a tidy
schematic, simulates it and reports waveforms, measurements and frequency responses.

### How circuits are drawn

Circuits are drawn the way a person would draw them:

- the signal flows from left to right, with the main path on straight lines;
- sources are on the left;
- parts to ground hang below the line, with ground symbols;
- pull-ups stand above it;
- feedback arches over its op-amp;
- an oscillator's loop returns along the bottom;
- supply rails are flags (`+12V`, `VCC`);
- real wires are routed around the parts, with junction dots and few bends or crossings.

**Circuit ▸ Tidy Up** (⌥⌘T, or the `tidy_up` tool) redraws any circuit, hand-drawn ones included, the same way,
keeping every connection.

## Connecting Claude

1. In JSpice, choose **JSpice ▸ Settings…** and, under AI control, **Copy** the MCP server configuration. It copies
   something like this:

   ```json
   {
     "mcpServers": {
       "jspice": { "command": "/Applications/JSpice.app/Contents/MacOS/jspice-mcp" }
     }
   }
   ```

2. Connect your agent:
   - **Claude Desktop:** paste it into its configuration file (Settings ▸ Developer ▸ Edit Config) and restart it.
   - **Claude Code:** `claude mcp add jspice /Applications/JSpice.app/Contents/MacOS/jspice-mcp`.

## Allow AI control

While JSpice is running with **Allow AI control (MCP)** (in **JSpice ▸ Settings…**) on, which is the default, the agent
works on the circuit in the front window: you see each change and can undo it.

When JSpice is not running, `jspice-mcp` simulates on its own. Two options fix the choice:

| Option | What it does |
| --- | --- |
| `jspice-mcp --headless` | always simulates on its own |
| `jspice-mcp --app` | insists on the app |

## Tools

Probes name what a tool reads: `V(out)` is a net's voltage, `I(R1)` a part's current, `V(U1.out)` a terminal's
voltage.

### Looking around, opening and saving

| Tool | What it does |
| --- | --- |
| `list_parts` | Lists every kind of part with its terminals, parameters and the real parts it can behave like (its models). |
| `list_examples` | Lists the built-in example circuits. |
| `load_example` | Replaces the circuit with a built-in example. |
| `describe_circuit` | Describes the circuit: every part with its kind, model, parameters and the nets of its terminals, and any problems that keep it from being simulated. |
| `new_circuit` | Starts an empty circuit. |
| `open_circuit` | Opens a `.jspice` file. |
| `save_circuit` | Saves the circuit as a `.jspice` file the app can open. |

### Building and editing

| Tool | What it does |
| --- | --- |
| `build_circuit` | Builds a circuit from a netlist and draws it as a tidy schematic. |
| `add_part` | Adds one part, by its connections or at grid positions. |
| `add_wire` | Draws a wire between two grid points. |
| `remove_part` | Removes a part by name. |
| `tidy_up` | Redraws the circuit as a tidy schematic (as **Circuit ▸ Tidy Up** does), keeping every connection. |
| `set_parameter` | Sets one parameter of a part. |
| `set_model` | Makes a part behave like a real part, setting all of that model's parameters. |
| `set_switch` | Opens or closes a switch or push button. |
| `set_temperature` | Sets the temperature the circuit works at. |
| `map_midi` | Maps a MIDI controller to a knob or switch. |
| `set_sequence` | Sets a step pattern for the keyboard sources. |

### Blocks

| Tool | What it does |
| --- | --- |
| `define_block` | Makes a netlist into a block, with `port` parts as its pins. Use the block as `{"kind": "block", "block": "name", ...}`, as often as needed. |
| `list_blocks` | Lists the blocks that can be used. |

### Microcontrollers

| Tool | What it does |
| --- | --- |
| `upload_sketch` | Compiles an Arduino sketch into a microcontroller, returning the compiler's errors by line. |
| `load_firmware` | Loads a firmware file a toolchain built into a microcontroller part, as a programmer flashes it: an Intel HEX file (`.hex`) or a raw flash image (`.bin`). |
| `read_serial` | Returns what a microcontroller printed, and takes text to send it. |
| `read_bus_trace` | Returns what went over an STM32's SPI, I²S, I²C and USART buses, decoded as a logic analyzer would. |
| `read_chip_state` | Returns what each of an STM32's pins carries as its firmware set it up, how often it reset itself, and what it reached that the model does not run. |
| `gdb_server` | Starts a GDB server for an STM32's firmware. |
| `install_chip_support` | Downloads and installs what compiling sketches takes, if it is not installed yet. |

The chips themselves are described in [microcontrollers.md](microcontrollers.md).

### Simulating and measuring

| Tool | What it does |
| --- | --- |
| `simulate` | Runs the circuit and returns waveforms with min, max, mean, RMS, peak-to-peak and frequency for probes like `V(out)`, `I(R1)`, `V(U1.out)`. It can also play timed notes on the circuit's keyboard sources, such as `[{"at": 0, "note": "C4"}, {"at": 0.5, "off": true}]`, and move knobs back and forth by themselves. |
| `measure` | Returns the present value of every net voltage and every part's voltage, current and power, at the end of the last simulation. |
| `spectrum` | Returns the fundamental, THD, each harmonic's level and the strongest other peaks of a probe's signal. |
| `frequency_response` | Returns gain and phase from a source to a probe, with the peak and the −3 dB points. By default it is a small-signal analysis around the operating point the circuit settles to, exact and instant. With `"method": "transient"` it measures each frequency with the source's own amplitude, clipping and all. |

### Sound

| Tool | What it does |
| --- | --- |
| `set_audio_input` | Gives an audio input a WAV file to play. |
| `render_audio` | Writes what the speaker hears as a WAV file, with its peak level and how much clipped. |

### Analyses

| Tool | What it does |
| --- | --- |
| `sweep` | Steps a value, measuring a response, an operating point or a waveform at each step. |
| `monte_carlo` | Draws every value within its tolerance, measuring a response, an operating point or a waveform for each draw. |
| `dc_sweep` | DC sweep, as SPICE's `.dc`: steps a source's voltage or current, a resistor's resistance, another part's parameter or the temperature from start to stop, and solves the circuit at DC at each value. |
| `noise` | Returns output and input-referred noise density, the total over a band and the parts it comes from. |
| `loop_gain` | Returns a feedback loop's gain at a loop probe, with its phase and gain margins and crossover. |
| `impedance` | Returns a node's or a source's impedance against frequency. |
| `stress` | Checks rated parts against their ratings over a run, and names the hottest parts. |
| `optimize` | Finds part values that meet targets (a corner frequency, a gain within a range, the most output), then moves them to E12, E24 or E96 values. |

### SPICE, makers' models and schematic capture

| Tool | What it does |
| --- | --- |
| `import_spice` | Replaces the circuit with a SPICE netlist, drawn as a tidy schematic. |
| `export_spice` | Returns the circuit as a SPICE deck for ngspice or LTspice. |
| `import_model` | Brings a maker's model file, or a part downloaded from its maker, into the block library, with its provenance and, for an op-amp, its datasheet figures measured. |
| `list_maker_models` | Lists the parts whose models JSpice knows where to download from their makers. |
| `use_maker_model` | Runs an op-amp part on its maker's model. |
| `capture_schematic` | Reads a drawing's file into the circuit. It needs `ANTHROPIC_API_KEY` in the server's environment. |

See [spice-and-import.md](spice-and-import.md) for what is read, written and measured.

### KiCad netlist and schematic

| Tool | What it does |
| --- | --- |
| `export_kicad` | Returns a KiCad netlist for a printed circuit board. |
| `export_kicad_schematic` | Writes the circuit as a KiCad schematic, its blocks as sheets. |
| `check_schematic` | Runs KiCad's electrical rules check, without KiCad. |
| `export_schematic_pdf` | Plots the circuit's KiCad schematic, every sheet of it, to a PDF with KiCad. |

### Breadboard, stripboard and perfboard

| Tool | What it does |
| --- | --- |
| `breadboard` | Lays the circuit out on a breadboard (full, half or mini). |
| `stripboard` | Lays the circuit out on stripboard. |
| `perfboard` | Lays the circuit out on perfboard. |
| `bom` | Returns the bill of materials for any of them. |
| `board_sheet` | Returns any of them as a printable SVG at true size. |

`breadboard`, `stripboard` and `perfboard` each return each leg's hole, the jumpers, links, cuts or trails, the
supplies and the off-board wiring, checked against the schematic. The boards are described in
[breadboard-stripboard-perfboard.md](breadboard-stripboard-perfboard.md).

### Printed circuit board

Making and updating the board:

| Tool | What it does |
| --- | --- |
| `pcb_create` | Makes the circuit's KiCad board beside its file. |
| `pcb_update` | Brings board and schematic together, both ways. |
| `pcb_status` | Says how the board stands: whether the circuit has one, whether the schematic and board agree, and the connections still to route. |
| `pcb_part` | Sets or returns a part's footprint, whether it is on the board and whether it is fitted. |
| `pcb_footprints` | Searches KiCad's libraries. |
| `pcb_open` | Opens the board in KiCad's PCB editor. |

Routing and laying out:

| Tool | What it does |
| --- | --- |
| `pcb_route` | Routes the connections with the PCB view's router, KiCad's. |
| `pcb_unroute` | Takes tracks off again. |
| `pcb_pour` | Makes a ground pour, filled as KiCad fills it, and stitched. |
| `pcb_net_class` | Sets the widths and gaps each net is routed with. |
| `pcb_outline` | Sets the board's size and rounded corners, or fits its outline round the parts. |
| `pcb_mounting_holes` | Puts mounting holes in the corners of the board's outline. |

Checking and having it made:

| Tool | What it does |
| --- | --- |
| `pcb_drc` | Runs KiCad's design rules check, or with `"engine": "jspice"` JSpice's own, in a moment and without KiCad. |
| `pcb_render` | Makes a picture of the board as made. |
| `pcb_fabricate` | Makes Gerbers, drill and assembly files for JLCPCB, PCBWay, OSH Park or any board house. |
| `pcb_panelize` | Makes a panel of copies of the board on tabs or V-cuts, with rails, fiducials and tooling holes, and its files. |

The board is described in [pcb.md](pcb.md), and its files in
[fabrication-and-assembly.md](fabrication-and-assembly.md).

## Command-line modes of `jspice-mcp`

Besides serving MCP on standard input and output, `jspice-mcp` has modes you run from a terminal:

| Command | What it does | More |
| --- | --- | --- |
| `jspice-mcp --benchmark` | times every example at 48 kHz | [how-it-works.md](how-it-works.md#sound) |
| `jspice-mcp --benchmark-maker PART [seconds] [stages] [SWITCH=on\|off…]` | times a maker's op-amp model, or several in a row | [spice-and-import.md](spice-and-import.md#how-fast-it-runs) |
| `jspice-mcp --capture-eval <folder>` | reads drawings of the examples back and scores the parts found, their values and their connections against each example | [spice-and-import.md](spice-and-import.md#how-well-it-reads) |
