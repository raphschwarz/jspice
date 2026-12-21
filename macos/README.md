# JSpice for Mac

A native macOS app that takes a circuit from a drawing to a finished board: draw it and watch it simulate live,
listen to it, build it on a breadboard, stripboard or perfboard, lay out its printed circuit board, make its
fabrication files and assemble it.

![LED and switch](docs/led.png)

What the app does is described on the repository's [front page](../README.md) and in the guides below. This page is
for installing it, building it and finding your way round its sources.

## Guides

| Guide | What it covers |
| --- | --- |
| [Drawing and simulating](docs/simulation.md) | The editor, live simulation, scopes, analyses, blocks |
| [Sound](docs/sound.md) | Hearing a circuit, audio in, keyboard and sequencer, front panel, MIDI Learn, Audio Unit |
| [Parts and models](docs/parts.md) | The library, the real parts behind each model, the examples |
| [Microcontrollers](docs/microcontrollers.md) | AVR, RP2040 and STM32 chips running real firmware |
| [SPICE and importing](docs/spice-and-import.md) | SPICE netlists in and out, Eagle schematics and boards, makers' models, reading a schematic from an image |
| [Breadboard, stripboard and perfboard](docs/breadboard-stripboard-perfboard.md) | The three hand-built board views |
| [Printed circuit boards](docs/pcb.md) | Making a board, the board editor, routing, checks, working with KiCad |
| [Fabrication and assembly](docs/fabrication-and-assembly.md) | Fabrication files, board house limits, panels, prices, hand assembly |
| [AI control](docs/ai-control.md) | The MCP server and its tools |
| [Keyboard shortcuts](docs/shortcuts.md) | The keys and gestures, by area |
| [How it works](docs/how-it-works.md) | The simulation engine, how it is checked, the source layout, limitations |
| [Audio Unit checklist](docs/audio-unit-checklist.md) | Checking the Audio Unit in a real host |

## Install

Download **JSpice-macOS.zip** from the latest successful run of the [macos workflow](../../../actions/workflows/macos.yml) (under *Artifacts*), unzip it and move JSpice to Applications. It runs on macOS 14 or later, on Apple Silicon and Intel Macs.

The app is signed ad hoc but not notarized by Apple, so the first time macOS will refuse to open it. Either right-click JSpice and choose **Open**, or allow it under **System Settings → Privacy & Security → Open Anyway**. From the terminal you can instead run `xattr -dr com.apple.quarantine /Applications/JSpice.app`.

The PCB view needs [KiCad](https://www.kicad.org) 10 or later installed, for its libraries; see
[Printed circuit boards](docs/pcb.md) for what uses KiCad and what does not. Everything else works without it.

## Build it yourself

Requires Xcode 15 or later.

```
cd macos
swift test                 # simulation engine tests (the board tests run against KiCad where it is installed)
./scripts/bundle.sh        # builds build/JSpice.app and build/JSpice-macOS.zip
open build/JSpice.app
```

## Sources

The Swift package ([`Package.swift`](Package.swift)) has these targets:

| Target | What it is |
| --- | --- |
| [`Sources/CircuitKit`](Sources/CircuitKit) | The simulation engine, the parts and their models, the microcontroller emulators, and the breadboard, stripboard and perfboard layouts |
| [`Sources/CortexM4`](Sources/CortexM4) | The ARM Cortex-M4 core of the STM32 chips, in C |
| [`Sources/KiCadKit`](Sources/KiCadKit) | KiCad's files read and written as KiCad writes them: boards, schematics, symbols, footprints, projects, fabrication files |
| [`Sources/KiCadRouter`](Sources/KiCadRouter) | The board editor's engine: the router, zone fills, design rules, the 3D board, panels |
| [`Sources/KiCadLink`](Sources/KiCadLink) | The link to a KiCad installation and to a board open in KiCad's PCB editor |
| [`Sources/JSpiceAutomation`](Sources/JSpiceAutomation) | The automation tools and the MCP server |
| [`Sources/jspice-mcp`](Sources/jspice-mcp) | The MCP server's command-line program |
| [`Sources/JSpiceAudioUnit`](Sources/JSpiceAudioUnit) | The Audio Unit extension |
| [`Sources/JSpice`](Sources/JSpice) | The app: its SwiftUI and AppKit interface |

[How it works](docs/how-it-works.md) describes the engine. The board code brought over from KiCad is listed, file by
file, in [`KICAD-NOTICE.md`](KICAD-NOTICE.md); it is under the GNU General Public License version 3 or later.

## How it is checked

The package's tests (`swift test`) cover the engine, the automation tools and the board code. Beyond them, the
emulators and the board code are checked against the programs they follow, with the tools in [`tools/`](tools):

| Folder | Checks |
| --- | --- |
| [`tools/spice-reference`](tools/spice-reference) | The simulation engine and imported makers' models, against ngspice |
| [`tools/avr-reference`](tools/avr-reference) | The AVR emulator, against simavr |
| [`tools/pico-reference`](tools/pico-reference) | The RP2040 emulator, against rp2040js |
| [`tools/arm-reference`](tools/arm-reference) | The Cortex-M4 core, against QEMU, and the STM32 chips with Mutable Instruments' firmware |
| [`tools/kicad-reference`](tools/kicad-reference) | The board code, against programs linked with KiCad's own sources |
| [`tools/kicad-api`](tools/kicad-api) | KiCad's API message definitions, for the link to KiCad's PCB editor |

Two GitHub Actions workflows run on every push:

- [`macos`](../.github/workflows/macos.yml) builds and packages the app on a Mac, runs the tests, validates the Audio
  Unit, builds real firmware for the emulated chips, drives the app with synthesized mouse events, and renders
  screenshots of every view and sheet, which it publishes to the `ci/macos-screenshots` branch. Its runners have no
  KiCad; [`scripts/kicad-linux-tests.sh`](scripts/kicad-linux-tests.sh) runs the board targets' tests on Linux where
  KiCad 10 is installed.
- [`build`](../.github/workflows/build.yml) builds and tests the [Java library](../documentation/README.md).
