# Drawing and simulating a circuit

JSpice is a native macOS circuit simulator in the spirit of iCircuit and the Falstad applet: draw a circuit and watch
it run live, with voltages shown as colour and current as moving dots.

This guide covers drawing a schematic, the live simulation, scopes, the analyses you can run on a circuit (frequency
response, knob sweep, tolerances, noise, loop gain, impedance, spectrum and part stress), knob movement, blocks, and
documents and export. To listen to a circuit or play it, see [Sound](sound.md). For the parts and the real parts they
model, see [Parts](parts.md).

![The LED and switch example running: a battery, a closed switch, a resistor and a glowing red LED, with dots of current along the wires and the LED's measurements in the inspector](led.png)

## Drawing a circuit

Editing is fast and keyboard-first: the common parts have a key each, and the selection can be moved, duplicated and stepped
through from the keyboard.

### Picking a part

- **From the library.** Pick a part in the library on the left. The library can be searched.
- **By its key.** Many parts have a shortcut: a letter for the common ones (`R` resistor, `C` capacitor, `W` wire, …),
  ⇧ and a letter for others. The shortcuts are shown in the library and in **Help ▸ Keyboard Shortcuts** (⌘/); see
  also [Keyboard shortcuts](shortcuts.md).
- **From the palette.** ⌘K or / opens a palette (**Circuit ▸ Add Part…**): type a part's name, its category or a real
  part it models ("TL072", "LM13700", "vactrol") and press Return.

### Placing and connecting

- Click to place the part, or drag to set its length and direction.
- While placing, a ghost of the part follows the pointer and a pill says what you are placing.
- Parts connect where their ends meet.
- A part dropped onto the middle of a wire joins it with a T-junction. Wires that merely cross stay apart.
- Wires stretch when you move the parts they connect.

### Editing

- Arrow keys nudge the selection (⇧ for five units).
- ⌘D duplicates the selection.
- Tab steps through the parts.
- **Text** (in Basics) puts a note on the schematic: type its words, over several lines, in the inspector, and set its
  size there. A note is not part of the circuit: it joins nothing and is left out of netlists and boards.

Every edit can be undone and redone, and copy and paste work as in any Mac app (see
[Documents and export](#documents-and-export)).

## Live simulation

The circuit simulates while you draw. You can pause and resume it with the Run/Pause button in the toolbar, Space,
or **Simulation ▸ Run or Pause** (⌘↩); **Simulation ▸ Reset** (⇧⌘↩) restarts from time zero, with capacitors
discharged.

### What the schematic shows

- **Voltages are coloured:** green positive, red negative, grey at 0 V.
- **Current flows as dots** (**View ▸ Current Flow**, or **Current** in the toolbar, turns them on and off).
- **LEDs and lamps glow.**
- **Memristors show their internal state.**

### Speed

JSpice runs in real time when possible:

- Circuits that change slowly enough to watch run in real time (a capacitor charging over a second, a 1 Hz memristor
  loop).
- Faster ones run in slow motion automatically, for example a 100 Hz filter at 5 ms per second, and the status bar
  says so.
- If a circuit is too heavy to keep up, it runs as fast as it can and the status bar shows how far behind it is.

You can also set the speed yourself, from the speed menu in the middle of the toolbar; **Automatic** goes back to
letting JSpice choose.

### Interacting while it runs

- Click switches.
- Hold push buttons.
- Scroll over a potentiometer to turn it.
- Drag sliders in the inspector to change values live.

![The Light dimmer example running: a potentiometer is selected, with its resistance and wiper position as sliders in the inspector, and it dims an LED through a transistor](dimmer.png)

The circuit's potentiometers, switches and push buttons can also appear as hardware controls on a front panel below
the schematic; see [Front panel](sound.md#front-panel).

## Scopes

A scope plots, for any part:

- its voltage, current, power or resistance over time, or
- its current against its voltage: an I–V curve, such as a memristor's pinched hysteresis loop.

To add one, right-click a part and choose a scope from the menu, or select the part and use **Add to Scope** in the
inspector. Scopes appear below the schematic; each has a menu to change what it plots and a button to remove it.

![The Blinking LEDs example running in dark mode, with two scopes below the schematic: one LED's current and one capacitor's voltage over time](images/blinker-dark.png)

![The Memristor hysteresis example with three scopes: the source's voltage, the memristor's resistance, and the memristor's I–V curve drawn as a pinched loop](memristor.png)

The frequency response, the loop gain and the spectrum, described below, are scopes too and sit in the same panel.

## Analyses

Some analyses are scopes that run live while you turn knobs. Others are tools for an AI agent or a script driving
JSpice; those are named here and documented in [AI control](ai-control.md).

### Frequency response

Right-click a part and choose **Add Frequency Response** for a Bode plot of its voltage from 10 Hz to 100 kHz.

- It shows gain in dB and phase, from the circuit's signal source (or any source you pick, under **From**).
- There is a readout under the pointer, and the peak is given alongside.
- It is a small-signal analysis like SPICE's `.ac`, made around the circuit's operating point: a copy of the circuit
  with the driving source held still settles in the background and follows every change.

So the plot is live. Turn a filter's cutoff or resonance knob and watch the curve move, or turn a fuzz's bias and
watch its gain change.

![A frequency response scope in dark mode, under a filter's schematic and its front panel: a gain curve with a resonant peak and a dashed phase curve against frequency, with the From, Tolerances and Sweep controls and the peak and noise readouts beside it](images/response-filter-dark.png)

### Knob sweep

On a frequency response (or a loop probe's loop gain), choose a knob under **Sweep** to draw the response with that
knob at 0, 25, 50, 75 and 100 % as well. The extra curves are coloured from blue to orange and drawn under the
response as the knob is now.

This shows, at a glance:

- a tone control's whole range, or
- a gain knob's effect on a loop's phase margin (the legend gives each position's margin).

How it works:

- Each position is a copy of the circuit settled from rest with the knob there (so a knob that sets a bias moves the
  operating point too) and linearised in the background.
- The readout under the pointer gives each position's gain.
- Knobs inside [blocks](#blocks) can be swept too.

The [`sweep`](ai-control.md) tool does the same for an agent (`"parameter": "position"` with an `ac` measure).

### Tolerances

Tick **Tolerances** on a frequency response to shade where 24 copies of the circuit fall. Each copy has its values
drawn within tolerance:

| Parts | Drawn within |
| --- | --- |
| Resistors | 5 % |
| Capacitors and inductors | 10 % |
| Transistors' gain | 30 % |

The values are normally distributed, with three standard deviations at the tolerance. Each copy is settled and
linearised in the background.

Two automation tools go further (see [AI control](ai-control.md)):

- [`sweep`](ai-control.md) steps a value and measures each step.
- [`monte_carlo`](ai-control.md) measures hundreds of copies (gain and phase, the peak and the corner, an operating
  point, or a waveform's level and frequency) and gives the spread, with tolerances of your choosing, part by part if
  need be.

### Noise

The frequency response also gives the noise at that output from 20 Hz to 20 kHz, and which part makes most of it.
The [`noise`](ai-control.md) tool gives it frequency by frequency, referred to the input too.

The sources counted are:

- every resistor's thermal noise,
- every junction's shot noise,
- the channel noise of field-effect transistors,
- tubes' noise,
- op-amps' input noise:

  | Op-amp | Input noise |
  | --- | --- |
  | TL072 | 18 nV/√Hz |
  | NE5532 | 5 nV/√Hz |
  | LM358 | 40 nV/√Hz |

Each is carried to the output through the linearised circuit, as SPICE's `.noise` does. One solve of the transposed
equations per frequency gives how a current anywhere reaches the output, so all the sources cost one solve. The
result matches ngspice's `.noise` within 0.01 dB.

### Loop gain and stability

A **Loop Probe** (in the instruments) breaks a feedback loop where it is placed:

- its *in* goes on the side that drives the loop (an op-amp's output);
- its *out* goes on the side driven (the feedback network).

In the built circuit the probe is a link, and in a SPICE deck it is the 0 V source SPICE breaks loops with.

Scoped as **Loop Gain** (right-click the probe and choose **Add Loop Gain**), it plots the loop gain T (the return
ratio) from 1 Hz to 10 MHz with the phase margin, crossover and gain margin. The [`loop_gain`](ai-control.md) tool
gives the same with every crossing.

**How T is measured.** T comes from Middlebrook's double injection on the circuit linearised where it settles:

- a voltage injected in series at the break gives Tv = −v(in) / v(out);
- a current injected into it gives Ti = i(in) / i(out);
- T = (Tv Ti − 1) / (Tv + Ti + 2).

This is exact with loading on both sides of the break: a transconductance between two resistors reads gm (Rx ‖ Ry),
where a voltage injection alone reads gm Rx + Rx / Ry.

**How the margins are read.**

- The phase margin is taken where |T| falls through 1 (or rises through it, below an AC-coupled loop's band, as the
  lead left).
- The gain margin is taken where T's phase crosses −180° nearest crossover.

An op-amp closing its loop through two RC sections reads both where the formula puts them.

**Example.** The **Op-amp stability** example drives a cable's 100 nF through 100 Ω with its feedback taken from the
cable: the probe shows 6° of margin and the square wave rings. With 1 nF of cable the margin is back to 53°.

A knob's effect on the margin can be drawn with a [knob sweep](#knob-sweep).

### Impedance

The [`impedance`](ai-control.md) tool gives:

- a node's impedance against frequency (a 1 A test current into it, every source at rest): an amplifier's output
  impedance, a filter node's; or
- what a source sees looking into the circuit (its input impedance).

### Spectrum and distortion

Right-click a part and choose **Add Spectrum** for a live spectrum analyser of its voltage (or current). It shows:

- the fundamental,
- the total harmonic distortion (harmonics 2 to 10),
- the RMS level,
- each harmonic marked on the curve, and a readout under the pointer.

It analyses the last eight scope windows of the signal, sampled evenly and taken through a Hann window, up to the
highest frequency the simulation's steps can show.

Turn a fuzz's gain and watch the harmonics climb.

### Part stress

The [`stress`](ai-control.md) tool runs the circuit from rest and checks each rated part over the run, as a smoke
test:

| Parts | What is checked |
| --- | --- |
| Resistors and lamps | Average power against their rated power (a resistor's is ¼ W unless set) |
| Capacitors | Voltage against their rated voltage (where one is set) |
| Diodes and LEDs | Reversed past their model's breakdown voltage |

It also reports the parts that take the most power.

In the app, the inspector shows a rated part's present share of its rating, orange past half and red past all of it.

Nothing is assumed of a part with no rating: a transistor's, a pot's or an op-amp's limits are not checked yet.

## Knob movement

A potentiometer's inspector has a **Movement** section. **Move back and forth** turns the knob from one position to
the other and back by itself, while you listen and watch the scopes.

- It moves once every quarter second to 16 s (**Once every**), slowing at each end as a foot rocks a wah pedal.
- **From** and **To** set its range.
- Right-click a knob on the [front panel](sound.md#front-panel) for **Move Back and Forth** too.
- The knob goes back where it was when it stops.
- **File ▸ Export ▸ Sound…** records it moving (see [Sound](sound.md#exporting-sound)).

For automation, [`simulate`](ai-control.md) and [`render_audio`](ai-control.md) take a `knobs` argument for the same,
the knobs moving every millisecond of circuit time:

```json
"knobs": [{"part": "WAH", "period": 2, "low": 0, "high": 1}]
```

## Blocks

A block is a circuit used as a part.

### Making a block

1. Give the circuit a **Port** part (in the library's Blocks section) for each of its inputs and outputs.
2. Choose **Circuit ▸ Save as Block…** (⇧⌘B).

The block joins the library's Blocks section.

### Using a block

From the library, a block can be placed in any circuit as one part: a box with the ports as its pins, inputs on the
left and outputs on the right (by each port's side, or by where it is drawn).

- Every copy is a whole circuit of its own, with its own state and its own knobs. The knobs appear in the inspector
  and on the [front panel](sound.md#front-panel) under the block's name.
- Blocks can contain blocks.
- Net labels inside a block stay inside it (only ground is shared), so two copies never join by accident.
- The simulation puts each block's parts in its place, so a block behaves exactly as its parts drawn out would.
- A circuit file keeps its blocks in it, so it opens anywhere.

### Changing a block

Right-click a block and choose **Open Block** to open it as a circuit. Change it and save it again, then **Update
from Library** its copies.

## Documents and export

JSpice is a real Mac document app:

- one window per circuit;
- open and save as `.jspice` files, with autosave;
- open iCircuit files (`.icircuit`, or the Falstad simulator's text files) as they are drawn, converted to a JSpice
  circuit: saving writes a `.jspice` file and leaves the iCircuit file alone. **File ▸ Import ▸ iCircuit Circuit…**
  brings one into the window open. Its scopes come too (a scope on a wire watches a label put at the wire's end), and
  a JK flip-flop becomes a block of a D flip-flop and NAND gates, and text labels become notes. Parts JSpice has no
  counterpart for (two-way switches, transformers) are left out, and named when the file opens;
- undo and redo for every edit;
- copy and paste;
- export the schematic as PNG or PDF (**File ▸ Export ▸ Image…**, ⇧⌘E);
- light and dark mode.

**File ▸ Export** also writes sound and Audio Unit presets (see [Sound](sound.md)) and SPICE netlists (see
[SPICE and import](spice-and-import.md)).
