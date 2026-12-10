# How JSpice works

This guide is for readers of the source: where each part of the app lives, how the simulation engine forms and solves
a circuit's equations, how it is checked against ngspice, what the board code does, and what the app does not do
(its limitations).

## Source layout

The app is a Swift package ([`Package.swift`](../Package.swift)) with these targets:

| Target | What it is |
| --- | --- |
| [`Sources/CircuitKit`](../Sources/CircuitKit) | The simulation engine and circuit model, written for live stepping and tested on its own (`swift test`). No UI code. |
| [`Sources/CortexM4`](../Sources/CortexM4) | An ARM Cortex-M4 core, with its FPU and system control space, in C, for the STM32 parts. |
| [`Sources/KiCadKit`](../Sources/KiCadKit) | KiCad's boards, footprint and symbol libraries, schematics and tools. Foundation only, so it builds and is tested on Linux too. |
| [`Sources/KiCadLink`](../Sources/KiCadLink) | Speaks to KiCad's PCB editor while it runs, through KiCad's API. |
| [`Sources/KiCadRouter`](../Sources/KiCadRouter) | The board editor's router, ported from KiCad's. Foundation only, as KiCadKit. |
| [`Sources/JSpiceAutomation`](../Sources/JSpiceAutomation) | The automation tools and the MCP server (see [ai-control.md](ai-control.md)). |
| [`Sources/jspice-mcp`](../Sources/jspice-mcp) | The stdio server: the MCP server on standard input and output. |
| [`Sources/JSpiceAudioUnit`](../Sources/JSpiceAudioUnit) | The Audio Unit, an app extension inside the app: a circuit as an effect or instrument in any music app. |
| [`Sources/JSpice`](../Sources/JSpice) | The SwiftUI and AppKit app. |

The tests are in [`Tests`](../Tests): `CircuitKitTests`, `JSpiceAutomationTests`, `KiCadKitTests`, `KiCadLinkTests`
and `KiCadRouterTests`.

## The simulation engine

[`Sources/CircuitKit`](../Sources/CircuitKit) is the simulation engine. It uses modified nodal analysis, like the
original JSpice (the Java library in this repository) and SPICE.

### Forming and solving the equations

**Nodes.** Wires and closed switches merge their ends into one node (a 3PDT footswitch each pole with its throw, a
switched jack its tip with its normal lug or the plug). Their currents (for the dots) are recovered afterwards from
Kirchhoff's current law.

**Sparse elimination.** The equations are solved by a sparse elimination planned once per circuit: a Markowitz
ordering with threshold pivoting, the unknowns no nonlinear part touches first.

- Their block is factored once for each base matrix (a new time step or switch state), and what it adds to the rest is
  kept. The factors for each state of the chips' pins and the bus parts are kept, as an I²C bus goes back and forth
  between the same few at nearly every step.
- Newton-Raphson then restamps and refactors only the nonlinear block, kept whole, with a few pivot orders that it
  tries in turn, so a part swinging between two states (an op-amp into and out of saturation) switches between two
  orders made once.

**Where each step starts.** Each step's Newton-Raphson starts from the solution extrapolated, unknown by unknown,
along whichever came nearer to where that unknown ended last time: the straight line through the last two substeps, or
the parabola through the last three. A signal moving smoothly is followed along the parabola; one nearly still or
turning sharply keeps to the line. That saves an iteration while a signal moves.

**Where it stops.** Newton-Raphson stops as soon as an iteration moves the solution by less than a millionth. It
converges quadratically, so the solution is then within about 10⁻¹¹ of the answer, and the iteration that would only
confirm it is skipped.

**VCAs** are solved with the circuit (in one iteration where they are its only nonlinear parts).

**Makers' op-amp models.** A maker's op-amp model has a nonlinear block of a few hundred unknowns, and most of the
work on it can be skipped without changing the answer. (In a circuit of transistors, diodes and built-in op-amps,
whose slopes move at every iteration, keeping and comparing for that costs more than it saves, so only circuits with
behavioural sources do it.)

- **Kept factors.** While the block's entries stay within 10⁻⁷ of those it was last factored with (against the largest
  in their row), Newton-Raphson keeps the factors and solves with them from the present residual (the chord method),
  which converges to the same solution. The last few factorings are kept too, so a comparator in the model that flips
  and flips back takes up the factoring it had.
- **Repeated stamps.** An iteration whose block stamps exactly as the one before solved it (within 10⁻¹²) has that
  solution and ends without a solve, and the next step's first iteration starts from those stamps. Its second
  evaluates every part at its solution and confirms it, or Newton-Raphson starts again from the prediction.
- **Bypass.** A behavioural source whose inputs have not moved is stamped as it last was, as SPICE bypasses a device.
  So is one made of straight lines between its decisions (LIMIT, IF, TABLE, as makers' models are, and a switch held
  off or on) whose inputs have moved less than half the distance to its nearest decision: within that distance its
  stamp is exactly the same.

### Integration and time steps

Capacitors and inductors use second-order Gear (BDF2) companion models: an LC circuit keeps oscillating at the right
frequency, and unlike the trapezoidal rule a sudden step does not make currents ring from one time step to the next.

Each time step is taken in substeps where it needs them:

- The local error of every capacitor voltage and inductor current is estimated from the third divided difference of
  its last four values.
- Where it would be more than 0.1 % (plus 0.1 mV or 0.1 µA), as at an edge or where a diode turns on, and where
  Newton-Raphson does not converge, the step is solved again in halves, quarters, down to a 64th.
- The substeps grow back by doubling where the error allows, and BDF2 takes variable-step coefficients.
- Where nothing changes quickly a step is a single solve, as before.
- With sound on, substeps follow only Newton-Raphson's failures, as the sound sets its own step by how fast the
  computer keeps up.

### Nonlinear devices

Diodes, Zener diodes, LEDs, bipolar transistors, MOSFETs (level 1), op-amps (an internal stage with a single pole at
the gain-bandwidth, slew-rate limited, ahead of a smooth output limit), OTAs, JFETs and analog switches are solved
with Newton-Raphson and junction voltage limiting at every time step.

- **Junction limiting.** A junction's step up is taken through the logarithm, as SPICE takes it, to the voltage at
  which it carries the current its linearisation gives. So is a conducting junction's step down: Newton-Raphson's own
  step down would turn it off a factor of e an iteration, a dozen iterations for an LED going dark.
- **gmin stepping.** When a circuit snaps from one state to another, like the two transistors of a flip-flop changing
  over, Newton is guided to the new solution by gmin stepping: the junctions are briefly shunted and the shunts
  stepped down to nothing.
- **Damping.** In a circuit with behavioural sources, where Newton's steps stop shrinking without a junction limiting
  them (the sharp corner of a TABLE, LIMIT or clamp, which a full step can jump across and back), it is damped: each
  such iteration halves the step it takes.

### Device models

The semiconductors are ngspice's models with ngspice's equations, and each is swept against ngspice (see
[How it is checked](#how-it-is-checked)). What each model leaves out is under [Limitations](#device-models-1).

#### Bipolar transistors

A bipolar transistor is SPICE's Gummel-Poon model with ngspice's equations, so a manufacturer's `.model` card imported
from a netlist (or typed into the inspector's SPICE Model Parameters) behaves as it does in ngspice:

- forward and reverse gain and emission;
- both Early voltages;
- high-level injection (IKF, IKR, NKF);
- the base-emitter and base-collector leakage currents;
- a base resistance that falls with the base current (RB, RBM, IRB);
- collector and emitter resistances on internal nodes;
- depletion capacitances split between the internal and external base (XCJC);
- a transit time that rises with the current and the collector voltage (TF, XTF, VTF, ITF) and the reverse transit
  time;
- the band gap and the saturation current's and the gain's temperature exponents.

Its parameters' defaults are SPICE's, so a transistor given only a gain and a saturation current is the Ebers-Moll
transistor.

Checks: `crosscheck.py --devices` sweeps transistors with test cards using every one of these parameters through
ngspice's `.dc` (base-emitter voltage, and collector-emitter voltage from reverse through saturation, at 27 °C and
70 °C), and `DeviceModelTests` requires JSpice's currents to match within 10 parts per million. The transient and
small-signal cross-checks include an amplifier, a saturating switch and a PNP stage with such cards, and the noise
check their resistances' thermal noise.

#### MOSFETs

A MOSFET is SPICE's level 1 with ngspice's equations:

- the channel in both directions with channel-length modulation and the body effect;
- drain and source resistances on internal nodes;
- the bulk junctions (the body diode from source to drain) with their depletion charges;
- Meyer's gate capacitances (averaged over each step as ngspice does) with the overlap capacitances;
- the temperature of its transconductance, threshold and junctions.

A card's process parameters (TOX, U0, NSUB, LD, CJ, JS, RSH) are worked out with the transistor's W, L, areas and
squares when a netlist is read.

Checks: `crosscheck.py --devices` sweeps NMOS and PMOS test cards through ngspice's `.dc` (gate voltage through the
threshold at 27 °C and 70 °C, drain voltage from the body diode through inverse mode into saturation), within 10 parts
per million in `DeviceModelTests`. The transient and small-signal checks add an NMOS switch through its Miller plateau
and a common-source stage out to 100 MHz.

#### JFETs

A JFET is SPICE's (ngspice's level 1, the Shichman-Hodges model with the University of Sydney's doping-tail
parameter B):

- the channel current in both directions with channel-length modulation;
- the two gate junctions (which conduct when the gate is driven past its source or drain);
- drain and source resistances on internal nodes;
- the gate-source and gate-drain depletion capacitances;
- the temperature of its threshold (TCV), transconductance (BEX or BETATCE) and gate current.

A drawn JFET is set by its pinch-off voltage and IDSS; a card's BETA is worked out from them. A P-channel JFET (a PJF
card, as in the input stage of a TL07x macromodel) is the same equations with every voltage and current reversed, its
VTO negative as SPICE writes it, and the device check sweeps the test card as a P-JFET too.

Checks: `crosscheck.py --devices` sweeps a test card through ngspice's `.dc` (gate voltage from cut-off into gate
conduction, at 27 °C and 70 °C, and drain voltage from inverse mode through saturation), within 10 parts per million
in `DeviceModelTests`. The transient and small-signal checks add a stage with such a card driven from cut-off into
gate conduction and out to its Miller pole.

#### Diodes, Zener diodes and LEDs

Diodes, Zener diodes and LEDs are all SPICE's diode with ngspice's equations:

- the junction with its emission coefficient;
- a series resistance on an internal node;
- reverse breakdown matched (as ngspice matches it) to the current IBV at BV, with its own emission coefficient NBV;
- forward and reverse high-injection knees;
- depletion and diffusion charge;
- the temperature.

A Zener is a diode whose card has a breakdown voltage. An LED's saturation current comes from its colour unless its
card gives one.

Checks: `crosscheck.py --devices` sweeps test cards through ngspice's `.dc` (forward with the series resistance and
knee, reverse into breakdown, a Zener past its knee, an LED both ways, and at 70 °C), within 10 parts per million in
`DeviceModelTests`. The transient check adds a fast rectifier and a Zener regulator with such cards.

#### Tubes, transformers and saturating cores

Tubes are solved like the transistors, with Newton-Raphson and voltage limiting (the grid in steps of 2 V, the plate
and screen in steps of 50 V, as they swing over hundreds). Tubes' electrode capacitances are put in when the circuit
is flattened, like a block's parts.

A transformer is simulated as exactly what two coupled windings are: its primary resistance, a leakage inductance
(1 − k²)·Lp, a magnetising inductance k²·Lp across an ideal transformer of ratio n/k, and its secondary resistance,
put in when the circuit is flattened like a block's parts. The ideal transformer is one more row in the equations: the
secondary is a voltage source of n/k times the primary's voltage, and the primary carries n/k times its current.

A core can saturate (a transformer's volt-seconds, an inductor's saturation current). Its current is then a function
of its flux λ:

    i(λ) = λ/Lsat − (1/Lsat − 1/L0)·λsat·tanh(λ/λsat)

So the inductance is L0 while the flux is small and falls to Lsat past λsat, which bends a bass note's peaks and draws
a mains transformer's inrush. It is solved as the inductor at Lsat with the core's current on top, a nonlinear part of
the flux the inductor's current carries.

Checks: the cross-check includes an overdriven 12AX7 stage, a 6L6GC into its output transformer, a mains transformer
and rectifier, against ngspice running Koren's equations and coupled inductors (`K`), and an inductor and a mains
transformer driven into saturation (their flux integrated by a capacitor and their current a B source in ngspice).

#### Controlled sources

Controlled sources are behavioural sources: a voltage or a current set by an expression of the voltages at up to eight
sense pins and the currents through named voltage sources (inside a block, the block's own first), with SPICE's
operators, functions (abs, sqrt, exp, ln, log10, the trigonometric and hyperbolic ones, min, max, pow, pwr, pwrs,
limit, u, uramp, sgn, if, table), time and temperature.

- **Exact slopes.** Each expression is differentiated symbolically once, so Newton-Raphson gets exact slopes, and
  evaluating it allocates nothing.
- **Linear sources.** One whose slopes are constants (a gain, POLY of the first degree; a maker's model has dozens) is
  a linear part, stamped once: TI's GWL models' nonlinear blocks shrink from about 510 unknowns to 225.
- **Decisions.** An expression's decisions (comparisons, IF, logical operators, u, sgn, floor, ceil) are held through
  each solve where it started, so its equations are smooth through Newton-Raphson, and the solve is done again with
  them made where it ended if one has changed (a comparator switching).
- **Chattering comparators.** A comparator with nothing between its two states that chatters about its threshold (as
  TI's models sense an output's overload) is left after a few rounds, its substep not refined for an error that means
  nothing there. ngspice stops on such a comparator ("timestep too small").

Checks: `crosscheck.py --netlists` runs decks as written in ngspice:

- E, F, G and H with gains and POLY, B sources, TABLE and VALUE, and a Boyle-style op-amp macromodel whose F and H
  read a source inside its subcircuit;
- a library file of JFET-input op-amps read with `.lib` and `.include`, one instance given its own `PARAMS:`, its
  output limited by a `.func`, with P-JFETs, a diode and a transistor scaled by their areas, and switches and model
  resistors.

Two things are spelled differently for ngspice in those decks. ngspice has no VSWITCH or ISWITCH, so its deck spells
their resistance as B sources. And ngspice rounds a TABLE's corners, a quadratic over a tenth of the shorter segment
on either side, where PSpice's TABLE, which makers' models are written for, and JSpice's are sharp, so its deck spells
the table with sharp corners.

The comparison starts 1 % into each run: from rest, the first steps of a stiff power-up depend on each simulator's
step. `SpiceNetlistCrossCheckTests` imports the same text and requires each net to follow ngspice within 1 % of its
range.

### Switching parts

555 timers, Schmitt inverters and the CMOS logic parts switch between discrete states. A substep in which one switches
is solved again with the new state, so timing does not lag by a step. The counters and flip-flops act on their clock's
edges as the substeps find them, and a substep that is thrown away takes their state back with it.

### Memristors

Memristors follow a threshold switching model (on resistance, off resistance, on and off thresholds, switching time)
like the MSS models in the original JSpice.

### Blocks

A block part carries its circuit. Before simulating:

- each copy's parts are put into the circuit after its own parts, moved off to one side of the drawing;
- their ids are made from the block's and their own, so state survives edits;
- their names are prefixed with the block's ("X1.R2"), and inside net labels get the copy's own names;
- each port becomes a wire to its pin.

The engine then sees one flat circuit: blocks cost nothing beyond their parts, and a knob inside a block is a
parameter change like any other.

### Small-signal analysis

Small-signal (AC) analysis reuses Newton-Raphson's matrix at the present solution: it holds every diode's,
transistor's and chip's slope at the operating point.

- Capacitors and inductors are taken out and put back as jωC and 1/jωL at each frequency.
- Parts with dynamics of their own are put back as transfer functions: an op-amp's internal pole, an AS3320's four
  stages with their feedback (each stage's pole set by how far its soft saturation is driven), a delay line's
  e^(−jωT) and a PT2399's two clock-tracking poles.
- The complex equations are solved by sparse-aware elimination at every frequency, around 200 frequencies in a few
  milliseconds for a typical circuit.

Checks: `crosscheck.py --ac` records ngspice's operating point and `.ac` sweep of fifteen circuits: RC and RLC, a
Zener's ripple, a common-emitter and a JFET stage, a TL072 inverting amplifier out to its bandwidth, a Sallen-Key
low-pass, a 12AX7 stage out to its Miller roll-off, a 6L6GC through its output transformer, the Fuzz Face and
overdrive examples, an NPN and a PNP stage with whole Gummel-Poon cards out to 100 MHz, and a JFET and a MOSFET stage
with whole cards. `SmallSignalTests` requires JSpice to match within 0.001 dB and 0.01°; it does to better than
0.0001 dB and 0.001°, since the equations are the same and nothing is integrated.

The chips ngspice has no model of (the filter, VCA, delay lines and the LM13700 filter) are checked against JSpice's
own transient simulation driven with a small sine.

### Sound

With sound on, a copy of the simulator runs on its own thread, four steps per sample at the output's rate (fewer if
the circuit is too heavy), filling about 50 ms of sound ahead. The window's simulator takes on its state at each
display frame to draw it.

Each step is cheap: parameters are read once when the circuit loads, only the parts that need it are visited, and
Newton-Raphson reuses its buffers. `jspice-mcp --benchmark` times every example at 48 kHz.

### Pacing

`Pacing` estimates the circuit's time constants and periods to pick the speed and time step. `Simulator.advance` stops
at a per-frame compute budget, so the app stays responsive however heavy the circuit is.

## How it is checked

The engine is checked against ngspice. [`tools/spice-reference/crosscheck.py`](../tools/spice-reference/crosscheck.py)
(in [`tools/spice-reference`](../tools/spice-reference)) writes SPICE decks with JSpice's own device equations for
twenty-nine circuits: RC and RLC, a rectifier, a 1N4001's reverse recovery, a Zener regulator, an LED, a common-emitter
amplifier (at 27 °C and at 70 °C), the astable blinker, a CMOS inverter, a JFET, op-amps, the triangle LFO, an
overdriven 12AX7 stage, a 6L6GC into its output transformer, a mains transformer and rectifier, the Fuzz Face and
overdrive examples, the amplifier (cold and hot), a saturating switch and a PNP stage with whole Gummel-Poon cards, a
rectifier and a Zener regulator with whole diode cards, a JFET stage and a MOSFET switch with whole cards.

It runs them with tight tolerances and records the waveforms
([`Tests/CircuitKitTests/Fixtures/spice-reference.json`](../Tests/CircuitKitTests/Fixtures/spice-reference.json)).
[`SpiceCrossCheckTests`](../Tests/CircuitKitTests/SpiceCrossCheckTests.swift) simulates the same circuits at the step
JSpice picks and at a tenth of it, and fails beyond 5 % of a waveform's range, or of an oscillator's period and swing.
CI prints the table.

The other modes of `crosscheck.py` are described with what they check:

| Mode | Test | Described under |
| --- | --- | --- |
| `--devices` | [`DeviceModelTests`](../Tests/CircuitKitTests/DeviceModelTests.swift) | [Device models](#device-models) |
| `--netlists` | [`SpiceNetlistCrossCheckTests`](../Tests/CircuitKitTests/SpiceNetlistCrossCheckTests.swift) | [Controlled sources](#controlled-sources) |
| `--ac` | [`SmallSignalTests`](../Tests/CircuitKitTests/SmallSignalTests.swift) | [Small-signal analysis](#small-signal-analysis) |

CI builds the app on macOS, runs the engine tests, runs `JSpice --self-test` (which draws a circuit with mouse events,
moves, deletes, undoes, joins a part to a wire, turns a potentiometer and flips a switch, and checks the results), and
renders screenshots with `JSpice --screenshots`.

## The board code

The printed circuit board is in targets of its own. What the board does for you is described in [pcb.md](pcb.md);
which of this code is KiCad's, and under what license, is in [`KICAD-NOTICE.md`](../KICAD-NOTICE.md).

### KiCadKit: boards

[`Sources/KiCadKit`](../Sources/KiCadKit) (Foundation only, so it builds and is tested on Linux too) reads and writes
KiCad's boards:

- S-expressions written back as KiCad's own formatter writes them (its *Prettify* ported character for character, so
  a board read and written comes back byte for byte);
- footprints placed, turned and flipped onto a board as KiCad places them from its libraries (checked against
  footprints KiCad itself placed, turned and flipped);
- KiCad's netlist updater (`BOARD_NETLIST_UPDATER`: footprints matched, added, exchanged, removed, their fields and
  pads' nets updated, and the nets carried along each track's copper as KiCad's connectivity does);
- the ratsnest;
- a new board from KiCad's own template;
- KiCad's footprint library tables;
- `kicad-cli` for the design rules check and the fabrication files.

### KiCadKit: symbol libraries

It reads KiCad's symbol libraries too:

| File | What it does |
| --- | --- |
| [`Symbol.swift`](../Sources/KiCadKit/Symbol.swift) | Reads them as KiCad's parser reads them: units and body styles, derived symbols, shapes, pins, fields. |
| [`SymbolFormat.swift`](../Sources/KiCadKit/SymbolFormat.swift) | Writes them as KiCad writes them: every one of the 223 stock libraries of KiCad 10.0.8, 22911 symbols, read and written back is byte for byte the file KiCad itself saves. |
| [`SymbolGraphics.swift`](../Sources/KiCadKit/SymbolGraphics.swift) | Draws a symbol's unit as KiCad draws it: checked against `kicad-cli`'s own drawing of each of the stock libraries' 28355 units and body styles. |
| [`SymbolLibrary.swift`](../Sources/KiCadKit/SymbolLibrary.swift) | Finds a symbol among the twenty thousand without reading the libraries whole: one pass over each file for the symbols' names, keywords and descriptions, kept between runs. |

### KiCadKit: schematics

KiCadKit also holds KiCad's schematics:

| File | What it does |
| --- | --- |
| [`Schematic.swift`](../Sources/KiCadKit/Schematic.swift) | Writes a schematic's sheets as KiCad's writer does: random schematics with sheets under their roots, 306 files of 200 of them, come back byte for byte from `kicad-cli sch upgrade`. |
| [`SchematicConnectivity.swift`](../Sources/KiCadKit/SchematicConnectivity.swift) | KiCad's connection graph and the netlist it exports: on 300 random schematics, 2995 of KiCad's 3017 nets name for name and node for node; the rest are nets KiCad names by the order of its memory. |
| [`SchematicERC.swift`](../Sources/KiCadKit/SchematicERC.swift) | KiCad's electrical rules check on it. |

In CircuitKit, [`KiCadSchematicExport.swift`](../Sources/CircuitKit/KiCadSchematicExport.swift) makes the circuit such
a schematic and [`SchematicCheck.swift`](../Sources/CircuitKit/SchematicCheck.swift) checks it.

### KiCadLink: KiCad while it runs

[`Sources/KiCadLink`](../Sources/KiCadLink) speaks to KiCad's PCB editor while it runs, through KiCad's API: its
protocol buffer messages, generated from KiCad's own `.proto` files ([`tools/kicad-api`](../tools/kicad-api)), over
the NNG request socket KiCad listens on, spoken directly.

The changes an update makes to the board go to the editor as one commit, footprints made whole from their library
definitions as the API takes them. Anything the API cannot carry goes by the board's file, which KiCad then reads
again.

### KiCadRouter: the router

[`Sources/KiCadRouter`](../Sources/KiCadRouter) is the board editor's router, ported from KiCad's (`pcbnew/router` and
the geometry under it, `libs/kimath`). It keeps KiCad's whole nanometres and its rounding, so that what is routed here
is what KiCad would route, and it is checked against KiCad's own code built by
[`tools/kicad-reference`](../tools/kicad-reference).

### The circuit's side of the board

In `CircuitKit`:

| File | What it is |
| --- | --- |
| [`GenericPart.swift`](../Sources/CircuitKit/GenericPart.swift) | A part without a simulation model (a KiCad symbol in the schematic): where its pins' ends go on JSpice's grid (2.54 mm to the grid unit wherever that holds them all, and 1.27 mm where a symbol needs it), its units as one package, and its pads as KiCad's netlist has them. |
| [`PCB.swift`](../Sources/CircuitKit/PCB.swift) | The circuit as its board has it: the breadboard's parts on KiCad footprints, with KiCad's pad numbering and net names. |
| [`PCBSync.swift`](../Sources/CircuitKit/PCBSync.swift) | The forward and back annotation, with a record of what the board had when the two were last together, from which a difference is known to be the board's or the schematic's. |

## Limitations

### Device models

The semiconductors are ngspice's models with ngspice's equations.

- **Bipolar transistors** are its Gummel-Poon model, with excess phase (PTF), the substrate junction (ISS, CJS…, to
  the collector or, for a lateral transistor, the base; at ground or a fourth terminal) and the resistances'
  temperature coefficients. They are without the other temperature coefficients (TIKF1, TVAF1, TBF1… and TLEV, TLEVC
  other than 0), separate base-emitter and base-collector saturation currents (IBE, IBC) or quasi-saturation (RCO…).
- **Diodes, Zener diodes and LEDs** are its level-1 diode with the sidewall, recombination and tunnelling currents,
  the sidewall capacitance and the temperature coefficients of BV, RS, TT and M. There is no self-heating, no TLEV or
  TLEVC other than 0 (CTA, CTP, TPB, TPHP) and not level 3.
- **JFETs** are its level 1, all of it (with NLEV 3's channel noise), but not its level 2 (Parker-Skellern) or PSpice's
  extensions (the gate junction's emission and grading coefficients, recombination and impact ionisation).
- **MOSFETs** are its levels 1, 2 and 3, with the bulk tied to the source or a fourth terminal and the bulk junctions'
  sidewalls. There is no BSIM.
- **Fourth terminals.** A transistor's fourth terminal is not drawn on its symbol, and the boards have no pin for it.
- **Flicker (1/f) noise** is ngspice's for diodes, bipolar transistors, JFETs and MOSFETs (KF, AF; ngspice has no EF).
- **Cores.** Transformer and inductor cores saturate without hysteresis (ngspice has no model of it to check one
  against).

The cross-check compares JSpice with ngspice running these same equations, which shows the numerical error, not how
far a part's model is from the real part: the models in the Model menu are approximations, until each is replaced by
its maker's card.

### Transient, small-signal and DC sweep analysis

- **DC sweep.** A DC sweep steps one source, resistor, part parameter or the temperature in equal steps, with an
  optional second around it, as SPICE's `.dc`. A deck's `.dc` line is read for its sources, resistors and TEMP, not for
  a `.param` or a model's parameter.
- **Small-signal analysis** linearises around the circuit's present state. For chips, only the audio paths (a filter's
  input, a VCA's input and control, delay lines, a sample and hold while it tracks) pass small signals, and their
  control inputs (a filter's cutoff CV, a delay's clock) are held where they are.

### Parts without models

- A symbol of KiCad's libraries in a schematic is drawn, wired and taken to the board, not simulated.
- KiCad's power symbols are not offered (JSpice's ground and net labels do their work).
- A symbol's reference and value are JSpice's own labels beside the part, not texts where the symbol puts its fields.
- A stacked pin's numbers are written as the symbol has them ([1-4]), not set one to a line between braces as KiCad
  sets them.
- A pin's alternate functions are kept with the symbol but cannot be chosen.
- A symbol whose pins need KiCad's 1.27 mm grid (one unit in fourteen of the stock libraries') is drawn twice the size
  of the others, so that every pin's end is on JSpice's grid.
- A part of your own is a box with pins: for any other shape, draw the symbol in KiCad's symbol editor and place it
  from its library.

### Microcontrollers

- SPI and I²C work as masters only, with no slave mode.
- **STM32.** The STM32 compiles no sketches (its firmware is built elsewhere). Its SPI, I²C and I²S reach the codec
  part, not other bus parts bit by bit. A firmware whose I²S port is a slave to its codec (Rings' later boards) runs at
  48 kHz.
- **AVR.** The AVR has no watchdog, sleep modes or analog comparator.
- **Pico.** The Pico runs one core, and its firmware cannot write to flash (no LittleFS or EEPROM emulation).

The chips are described in [microcontrollers.md](microcontrollers.md).
