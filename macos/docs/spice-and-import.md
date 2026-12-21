# SPICE netlists, Eagle schematics, makers' models and schematic capture

This guide covers how circuits come into JSpice from elsewhere and go out again: importing a SPICE netlist as a
schematic, opening an Eagle schematic, importing an op-amp's model file as its maker publishes it (and running it in place of JSpice's own model),
exporting a SPICE netlist, and reading a schematic from a photo, a scan or a PDF.

Everything here is in the **File ▸ Import** and **File ▸ Export** menus.

- [Importing a SPICE netlist](#importing-a-spice-netlist)
- [Opening an Eagle schematic](#opening-an-eagle-schematic)
- [Model files and libraries](#model-files-and-libraries)
- [Switches](#switches)
- [Makers' models](#makers-models)
- [Exporting a SPICE netlist](#exporting-a-spice-netlist)
- [Reading a schematic from an image or PDF](#reading-a-schematic-from-an-image-or-pdf)

## Importing a SPICE netlist

**File ▸ Import ▸ SPICE Netlist…** draws a netlist as a schematic, and lists what it leaves out.

### What is read

| In the netlist | What JSpice makes of it |
| --- | --- |
| R, C, L | Resistors, capacitors and inductors. Each may name a model (see below). |
| V and I sources | DC, SIN and PULSE sources. A 0 V source becomes an ammeter, unless a controlled source reads its current. |
| Diodes, bipolar transistors, MOSFETs and JFETs | The parts, with their `.model` parameters. |
| Coupled inductors | A transformer. |
| E, F, G and H sources | Controlled sources with a gain, POLY, VALUE or TABLE. |
| B sources | Behavioural sources with V= or I=. |
| `.param`, `.func` and `{expressions}` | Constants, functions, and expressions of them. |
| Subcircuits | Blocks, with their parameters: `PARAMS:` defaults, an instance's own values, and `.param` inside them. There is a block for each different set of parameters. |

### Areas and passive models

- **Area.** A diode's, transistor's or JFET's area (after its model's name, or `AREA=` and `M=`) scales its card as
  in ngspice.
- **Models of passive parts.** A resistor, capacitor or inductor may name a model (PSpice's
  `R1 a b R_NOISELESS 1k`): its R, C or L scales the value.
- **Noiseless resistors.** A resistor at absolute zero (`T_ABS=-273.15`, as makers' macromodels mark the resistors
  that stand for no real one) or with `noisy=0` makes no thermal noise.

## Opening an Eagle schematic

**File ▸ Open** (or a double-click in the Finder) opens an Eagle schematic (`.sch`, the XML Eagle has written since
version 6, Fusion's electronics included) as a new, unsaved copy named after it: saving asks where to put a `.jspice`
file, and the `.sch` is never written. Its board, the `.brd` of the same name beside it, comes in as soon as the
circuit is saved, linked to its parts; opening the `.brd` opens the two the same way. **File ▸ Import ▸ Eagle
Schematic…** reads one into the window (its `.brd` too, where there is one) and lists what it assumed. Eagle's older binary files must be saved again from Eagle 6 or later first.

The circuit runs as soon as it opens:

- **Eagle's nets are the connections**, every pin each net touches, on every sheet (a net's name joins it across
  sheets, as in Eagle), and the power pins of gates left off the drawing joined to the net of their name, as Eagle
  joins them. The drawing is checked to connect exactly these nets.
- **Parts become ones that simulate** where the symbol says what they are: resistors, capacitors, inductors, diodes,
  Zeners, LEDs, transistors, op-amps and comparators (each gate its own, U1A and U1B),
  potentiometers, trimmers and sliders, switches, Thonkiconn-style switched jacks and voltage regulators. The maker's
  model is taken from the value or the device's name (`TL072CP`, `MCP6002`, `MMBT3904` as a 2N3904, `78L*` with its
  `05` technology as a 78L05).
- **Values are read as Eagle writes them**: `4k7`, `3n9`, `22U`, `100nF`, `1M` (mega, never SPICE's milli), `4R7`, `10u/25V`, `100n X7R`,
  and potentiometers' tapers (`100kB` linear, `A50k` audio).
- **Supplies come from the power flags**: each supply net whose name is a voltage (`+12V`, `-5V`, `3V3`) gets a DC
  source, unless a regulator or an op-amp already drives it. A virtual ground nothing drives (`VGND`) is held at
  ground by a 0 V source, as JSpice's op-amps have no supply pins and swing either side of it; the net keeps its name.
  These sources are off the board. Ferrite beads are 0.1 Ω.
- **Anything else keeps its Eagle symbol**, drawn as Eagle draws it with its pad numbers as terminal names, as a part
  without a model (a microcontroller, a power header): its pins are open in the simulation.
- **No pin is dropped.** Pins a simulated part has no terminal for (an op-amp's supply pins, a pot's case lugs, a
  second ground pin) are drawn as a small part of their own beside it (U1C), so the package still has every pad on its
  net. The supply gate Eagle leaves off the sheet is drawn too.

### The board

The schematic is also the board's: **PCB** makes from it the same parts as Eagle's board, with the same names (U1,
not U1A and U1B: the gates are units of one package), the same values, and each pad on the net Eagle has it on.
Each part's footprint is named after Eagle's library and package, `Eagle_<library>:<package>` (`Eagle_test:SO8`), so
the footprints of the matching `.brd` link to their parts. A switched jack's normal lug, a switch's lugs and a
footswitch's throws are pads on nets of their own on a board, not joined as the switch is set in the simulation.

### Eagle's board

**File ▸ Import ▸ Eagle Board…** brings in the schematic's `.brd` as the circuit's board (save the circuit first: the
board goes beside it, as `<circuit>.kicad_pcb`, with its KiCad project). Nothing is laid out again:

- **Each of Eagle's parts is a footprint of Eagle's own package**, where Eagle has it, turned as it is, on the
  bottom where Eagle mirrors it, linked to the schematic part it stands for as KiCad links them, so the board and the
  schematic stay in step from then on (a part renamed, given another value or deleted on either side reaches the
  other). Names and values Eagle moved on their own ("smashed") stay where Eagle put them.
- **Pads as Eagle makes them**: round, square, octagonal and long through-hole pads with the copper ring Eagle's
  design rules give them, rectangular and rounded surface-mount pads, holes.
- **The copper**: tracks, arcs, vias (blind and buried too) and pours on every copper layer, each on its net; a pour
  keeps Eagle's isolation, width and rank, and is filled when KiCad (or the PCB view) fills the board's zones.
- **The rest of the board**: its outline and cut-outs, silkscreen, documentation layers, texts, mounting holes,
  restrict areas, and Eagle's net classes (track widths and clearances) in the KiCad project.
- **Eagle's packages become libraries of the board's own** (`Eagle_<library>.pretty` beside it, in the project's
  footprint table), so KiCad finds them again, and a part added later in the schematic can take one.

The drawing keeps Eagle's arrangement: each part where Eagle has it, turned the way its pins point, nudged aside where
JSpice's symbol would overlap a neighbour. Nets between nearby pins are drawn as wires, long runs as labels, ground
and supply pins with their symbols.

## Model files and libraries

The model files a deck names are read from beside it:

- `.include file` reads the file.
- `.lib file section` reads one section of a library.
- `.lib file` reads all of it, as PSpice and LTspice read it.

So a maker's model file can be imported as it comes.

## Switches

Switches are imported as behavioural sources.

- **PSpice's VSWITCH and ISWITCH** (S and W) have the resistance PSpice's reference manual gives: its logarithm is a
  smooth cubic between the off and on controls.
- **ngspice's SW and CSW** are read the same way between VT − VH and VT + VH, without their hysteresis. The import
  says so.

## Makers' models

A maker's model is a part's SPICE model file as its maker publishes it: an op-amp's `.lib` or `.mod` from TI, Analog
Devices, onsemi and others, downloaded from the part's page. Makers' files are theirs to give out, so JSpice ships
none. Each one is imported from the maker's own download.

### Importing a maker's file

**File ▸ Import ▸ Maker's Model…** takes the file. One of its subcircuits becomes a block in the library, its pins
named as the file names them. The block is kept with where it came from:

- the file's name and SHA-256, so the very file, and its revision, can be found again;
- the comment lines it starts with, where makers give the part, the model's revision and its terms;
- when it was imported.

A deck exported with such a block names its file and SHA-256 above its subcircuit.

### What is measured

A model with five pins, in a model's usual order (+in, −in, V+, V−, out), is measured as an op-amp at ±15 V, to set
beside its datasheet:

| Figure | How it is measured |
| --- | --- |
| Input offset voltage | As a follower. |
| Supply current | As a follower. |
| Open-loop gain | In an inverting stage with its + input grounded. |
| Gain-bandwidth product | 100 times where the gain falls through 40 dB. |
| Unity-gain frequency and phase margin | In an inverting stage with its + input grounded, as datasheets measure them, so the common-mode rejection a follower would fold in stays out. |
| Slew rate | On a 10 V step: 10–90 % of the output's swing, from its last 10 % crossing before its 90 % one. Measured as a follower, or in an inverting stage of gain −1, as the part's datasheet measures it. |
| Output swing | Into the load. |

The slew rate is taken from the last 10 % crossing because an output can jump at the step's instant, through the
inputs' clamp diodes or its input stage, and fall back before it slews.

### Downloading from the maker

**File ▸ Import ▸ Download Maker's Model** fetches the parts JSpice knows where to find, straight from their makers.
So far these are TI's TL072, TL074, RC4558, UA741, LM358, OPA2134, OPA1612, OPA1642, OPA1656 and OPA1678; the list is
`MakerModelCatalog` ([MakerModelCatalog.swift](../Sources/CircuitKit/MakerModelCatalog.swift)).

For the part you choose, JSpice:

1. downloads the archive from the maker's site;
2. checks the model file in it against the SHA-256 of the revision the catalog names (a newer revision is refused
   until it has been checked);
3. imports it;
4. measures it at its datasheet's supplies and load;
5. shows the figures beside the datasheet's (the document, revision and table are named) and beside what ngspice
   measures on the same file, with what the model is known to get wrong.

The ngspice figures come from [`tools/spice-reference/maker_models.py`](../tools/spice-reference/maker_models.py),
which downloads each file and spells PSpice's switches, LIMIT and IF for ngspice. Where ngspice gives up on a run
("timestep too small", as a model's overload sensing chatters), it tries Gear's rule and an operating point already
driven. A figure that no way gives is left out.

CI downloads each model and requires JSpice's figures to match ngspice's.

### Known differences between makers' models and datasheets

A maker's model is not always a model of the part as its present datasheet describes it. These are the differences
JSpice knows of and shows with the download:

| Part | What differs |
| --- | --- |
| TL072 | TI's 1989 model is of the original die (3.3 MHz, 13 V/µs, where today's TL07xC is 5.25 MHz and 20 V/µs), and it draws 14.2 mA where the datasheet gives 1.4. |
| TL074 | The TL074's file holds the TL072's model. |
| OPA1678 | The model swings 0.3 to 0.5 V short of its datasheet's output range into 2 kΩ. |
| OPA1612 | The model's gain-bandwidth product is 92 MHz where its datasheet gives 80. |
| RC4558 | TI's 1989 model is the part as its datasheet gave it before its 2024 revision (3 MHz, 300 V/mV, ±13 V into 2 kΩ, where it now gives 4 MHz, 830 V/mV and ±13.8 V). |
| UA741 | TI's model is the classic 741 (1.67 mA), where the 2026 datasheet describes TI's present die (0.13 mA). |

### Running a maker's model in place of JSpice's own

An op-amp part whose model is in the catalog can run its maker's model in place of JSpice's own equations. The parts
are TL072, TL074, LM358, OPA2134, OPA1612, OPA1642, OPA1656 and OPA1678; the LM741 runs TI's UA741 and the JRC4558
runs TI's RC4558, which are the same designs.

Turn on the inspector's **Maker's Model** switch for the op-amp. It:

- downloads the file once. It is kept in `~/Library/Application Support/JSpice/Maker Models`, on this Mac only;
- puts the model's parts in the op-amp's place, on ideal supplies: ± a supply about the op-amp's midpoint, by default
  as the breadboard supplies it (± the swing and 1.5 V, or a single supply's 0 V and twice its midpoint, a pedal's
  9 V).

The circuit keeps the model with its provenance and exports it as the model's subcircuit.

#### How fast it runs

A maker's model is closer to the part, and it is also slower, but TI's newer models play live. At 48 kHz, one step a
sample, real time's budget is 20.8 µs a step. On CI's Mac:

| Circuit | Time a step | Against real time |
| --- | --- | --- |
| One OPA2134 | about 6.5 µs | 3 times real time |
| Two OPA2134s in a row, as a pedal's two op-amps | about 13 µs | 1.5 times real time |
| Two OPA1656s | about 14 µs | |
| TI's LM358 model | about 14 µs | 1.5 times real time |

TI's LM358 model has an output stage that switches itself off and on again about its crossover. Its crossings take a
few iterations more than the rest of the cycle, where they took a dozen. This is what the engine does about them:

- it sees the stage's decisions go round in a cycle and keeps them as held;
- it starts a crossing that does not converge again from before its dead zone;
- it remembers which crossings went which way, so that the next of the same kind starts there at once;
- it starts the step after a crossing from its solution rather than from a guess drawn through the bend.

To time a model yourself, or several in a row, use the command line of `jspice-mcp` (see
[ai-control.md](ai-control.md)):

```
jspice-mcp --benchmark-maker PART [seconds] [stages] [SWITCH=on|off…]
```

## Exporting a SPICE netlist

**File ▸ Export ▸ SPICE Netlist…** writes a deck for ngspice or LTspice with JSpice's own equations:

- op-amps and tubes as behavioural sources;
- transformers as coupled inductors;
- blocks as subcircuits.

A maker's model is carried through the export:

- a block imported from a maker's file is written with its file's name and SHA-256 above its subcircuit;
- an op-amp running its maker's model is exported as the model's subcircuit.

## Reading a schematic from an image or PDF

**File ▸ Import ▸ Schematic from Image or PDF…** reads a drawing into a circuit. The drawing can be a photo or scan,
or the first page of a PDF.

### How it reads

1. The page's text labels are found with their places, from the PDF itself or by the Mac's own text recognition.
2. Claude (claude-opus-5-5, through your Anthropic API key, kept in the login keychain) reads the drawing with them
   into a netlist of JSpice's parts.
3. JSpice builds the netlist, and sends anything that doesn't build (an unknown terminal, an open pin, a net going
   nowhere) back for another look.
4. JSpice draws the result as a tidy schematic, listing the values it was unsure of and anything it left out.

Check the result against the drawing before trusting a simulation.

### How well it reads

How well it reads is measured on drawings of the examples:

- CI renders them with `JSpice --render-drawings <folder>`.
- `jspice-mcp --capture-eval <folder>` reads each back and scores the parts found, their values and their connections
  against the example. It runs in CI when the repository has an `ANTHROPIC_API_KEY` secret.

`jspice-mcp` is described in [ai-control.md](ai-control.md).
