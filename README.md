# JSpice

[![macos](https://github.com/raphschwarz/jspice/actions/workflows/macos.yml/badge.svg)](https://github.com/raphschwarz/jspice/actions/workflows/macos.yml)
[![build](https://github.com/raphschwarz/jspice/actions/workflows/build.yml/badge.svg)](https://github.com/raphschwarz/jspice/actions/workflows/build.yml)

JSpice for Mac is an electronics workbench in one app: draw a circuit and watch it run, listen to it, build it on a
breadboard, lay out its printed circuit board, and send it to a board house. One document goes from the first idea
to the soldered board.

![The blinking LEDs example running: voltages as colour, currents as moving dots, scopes under the schematic](macos/docs/images/blinker-dark.png)

It is a native macOS app, in [`macos/`](macos/README.md). This repository also holds the Java library the project
started from, [documented separately](#the-java-library).

## From an idea to a finished board

### 1. Draw it, and it runs

Pick a part, click to place it, drag to wire it. The circuit simulates while you draw: voltages are shown as colour,
current as moving dots, LEDs glow. Click switches, turn potentiometers and change values while it runs. Slow circuits
run in real time and fast ones in slow motion, automatically.

→ [Drawing and simulating](macos/docs/simulation.md)

### 2. Measure it

Scopes show any part's voltage, current or power over time, or an I–V curve. Beyond the scope there is a live
frequency response, a spectrum analyser with distortion, noise, loop gain with phase margin, impedance, component
tolerances and a part stress check: the measurements of a bench and of a SPICE deck, on the circuit as it runs.

![A frequency response scope under a filter](macos/docs/images/response-filter-dark.png)

→ [Scopes and analyses](macos/docs/simulation.md#analyses)

### 3. Hear it and play it

Put a speaker on an output and the circuit plays through the Mac, one simulation step per audio sample. Play a guitar
or a sound file into it, play it from the computer's keyboard, a MIDI keyboard or a step sequencer, and turn its knobs
on a front panel. The app carries an Audio Unit, so a circuit can run as an effect or an instrument in Logic,
GarageBand or Ableton Live.

→ [Sound](macos/docs/sound.md)

### 4. Use real parts

Parts are modelled on real ones, chosen by name: op-amps, OTAs, transistors and diodes with their manufacturers'
figures, tubes, transformers, synth chips, delay lines, CMOS logic, audio converters, microphones, speakers and
more. Microcontrollers (Arduino's AVR chips, the Raspberry Pi Pico's RP2040 and three STM32s) run real firmware,
instruction by instruction, wired into the analog circuit. SPICE netlists, Eagle schematics and boards and makers' model files can be imported,
and the circuit exported as a SPICE deck.

→ [Parts and models](macos/docs/parts.md) · [Microcontrollers](macos/docs/microcontrollers.md) ·
[SPICE and importing](macos/docs/spice-and-import.md)

### 5. Build a prototype

The same circuit is shown built on a solderless breadboard, on stripboard or on perfboard: every part in its holes
with real pin orders, jumpers, the strips to cut, and a bill of materials. Each layout is checked against the
schematic, and can be printed at true size.

![A fuzz pedal laid out on a breadboard, with each part's holes listed beside it](macos/docs/images/breadboard-fuzz-light.png)

→ [Breadboard, stripboard and perfboard](macos/docs/breadboard-stripboard-perfboard.md)

### 6. Lay out the board

The PCB view is a board editor: place the footprints, route tracks with a push-and-shove router, pour zones, and see
the result in 3D. The board is checked against its design rules as you edit and stays in step with the schematic in
both directions. Boards are KiCad files, read and written as KiCad writes them, so a board can be opened in KiCad at
any point. The view needs KiCad installed, for its footprint libraries; KiCad does not have to be running.

![A routed board in the PCB view](macos/docs/images/pcb-routed-light.png)

→ [Printed circuit boards](macos/docs/pcb.md)

### 7. Have it made, and build it

Fabrication files for a board house, a check of the board against that house's limits, panels, a parts list priced at
a supplier with your own account, and a hand assembly mode that lights up where each value goes on the board.

![Hand assembly: one value's places lit on the board](macos/docs/images/pcb-assembly-light.png)

→ [Fabrication and assembly](macos/docs/fabrication-and-assembly.md)

### And an AI agent can drive it

JSpice comes with an MCP server, so an agent such as Claude can build, simulate and measure circuits in the app.

→ [AI control](macos/docs/ai-control.md)

## Install

Download **JSpice-macOS.zip** from the latest successful run of the
[macos workflow](https://github.com/raphschwarz/jspice/actions/workflows/macos.yml) (under *Artifacts*), unzip it and
move JSpice to Applications. It runs on macOS 14 or later, on Apple Silicon and Intel Macs.

The app is signed ad hoc but not notarized by Apple, so the first time macOS will refuse to open it. Either
right-click JSpice and choose **Open**, or allow it under **System Settings → Privacy & Security → Open Anyway**. From
the terminal you can instead run `xattr -dr com.apple.quarantine /Applications/JSpice.app`.

Simulating and the breadboard, stripboard and perfboard views need nothing else. The PCB view needs
[KiCad](https://www.kicad.org) 10 or later installed, for its symbol and footprint libraries; the
[PCB guide](macos/docs/pcb.md) says what uses KiCad and what does not.

To build it yourself, see [`macos/README.md`](macos/README.md#build-it-yourself).

## Documentation

| Guide | What it covers |
| --- | --- |
| [Drawing and simulating](macos/docs/simulation.md) | The editor, live simulation, scopes, analyses, blocks |
| [Sound](macos/docs/sound.md) | Hearing a circuit, audio in, keyboard and sequencer, front panel, MIDI Learn, Audio Unit |
| [Parts and models](macos/docs/parts.md) | The library, the real parts behind each model, the examples |
| [Microcontrollers](macos/docs/microcontrollers.md) | AVR, RP2040 and STM32 chips running real firmware |
| [SPICE and importing](macos/docs/spice-and-import.md) | SPICE netlists in and out, Eagle schematics and boards, makers' models, reading a schematic from an image |
| [Breadboard, stripboard and perfboard](macos/docs/breadboard-stripboard-perfboard.md) | The three hand-built board views |
| [Printed circuit boards](macos/docs/pcb.md) | Making a board, the board editor, routing, checks, working with KiCad |
| [Fabrication and assembly](macos/docs/fabrication-and-assembly.md) | Fabrication files, board house limits, panels, prices, hand assembly |
| [AI control](macos/docs/ai-control.md) | The MCP server and its tools |
| [Keyboard shortcuts](macos/docs/shortcuts.md) | The keys and gestures, by area |
| [How it works](macos/docs/how-it-works.md) | The simulation engine, how it is checked against ngspice, the source layout, limitations |

## The Java library

JSpice began as a SPICE-inspired analog circuit simulator written in Java by [Knowm](https://knowm.org), with an
emphasis on memristors: DC operating point, DC sweep and transient analysis, driven from Java code or from YAML and
SPICE netlists. It is still here, in [`src/`](src), built with Maven, and is the simulation engine of
[memristor-discovery](https://github.com/knowm/memristor-discovery).

→ [JSpice, the Java library](documentation/README.md)

The Mac app is a separate program with its own engine, written in Swift; it does not use the Java library.

## License

JSpice is distributed under the GNU General Public License version 3; see [`LICENSE`](LICENSE).

The Mac app's board code includes code brought over from [KiCad](https://www.kicad.org), which is under the GNU
General Public License version 3 or later. [`macos/KICAD-NOTICE.md`](macos/KICAD-NOTICE.md) lists those files and
where each comes from.
