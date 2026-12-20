# Microcontrollers

JSpice has microcontrollers that run your code. Put one in a circuit, write a sketch as in the Arduino IDE, and
upload it: the sketch is compiled with the board's real compiler and Arduino core, and the chip runs the firmware
instruction by instruction, driving and reading the circuit around it. The STM32 chips run firmware built elsewhere,
such as the firmware of Mutable Instruments' Eurorack modules.

This guide covers the chips, how a sketch or a firmware file gets into one, the converters and bus parts wired to a
chip, the debugging tools, what Chip Support downloads, and the limitations. The other parts of the library are in
[Parts and examples](parts.md).

![The melody example: an ATmega328P playing a tune on a speaker, with the chip's model, clock and program in the inspector](images/arduino-melody-dark.png)

## The chips

| Chip | Board or modules | Pins | Supply and clock | Runs |
| --- | --- | --- | --- | --- |
| ATmega328P | The Arduino Uno's chip | D0–D13 and A0–A5, as on the board | 16 MHz | Sketches |
| ATmega2560 | The Arduino Mega | D0–D53 and A0–A15 | 16 MHz | Sketches |
| ATtiny85 | | PB0–PB5, numbered 0–5 in the sketch | 8 MHz | Sketches |
| RP2040 | The Raspberry Pi Pico | GP0–GP22 and GP26–GP28, the LED on GP25 | 3.3 V, 125 MHz | Sketches (arduino-pico) |
| STM32F405 | Mutable Instruments' Rings, Clouds, Elements, Warps and Marbles | 49 pins of the 64-pin package | 3.3 V | Firmware built elsewhere |
| STM32F373 | Plaits, Stages, Tides 2 | 53 pins of the 64-pin package | 3.3 V | Firmware built elsewhere |
| STM32F103 | Braids, Peaks, Frames, Streams | 35 pins of the 48-pin package | 3.3 V | Firmware built elsewhere |

A chip's pins drive the circuit through their output resistance and read it with real logic thresholds and optional
pull-ups (and pull-downs on the Pico).

## Writing and uploading a sketch

1. Put a microcontroller in the circuit and select it.
2. Write a sketch as in the Arduino IDE (`setup()`, `loop()`, `pinMode`, `digitalWrite`, `analogRead`,
   `analogWrite`, `delay`, `millis`, `tone`, `Serial`…). **Microcontroller ▸ Edit Sketch…**, or **Edit Sketch…** in the
   inspector's Program section, opens it.
3. Upload it with **Microcontroller ▸ Upload Sketch** (⌘U) or the inspector's **Upload** button.

The sketch is compiled with the board's real compiler and Arduino core, and the chip runs the firmware instruction
by instruction. If the sketch does not build, the inspector lists the errors with their line numbers. The
inspector's **Restart** button starts the circuit, and the chip, from the beginning.

Compiling needs the compiler and the core, which [Chip Support](#chip-support) installs the first time. The
[examples](#examples) come with their firmware built in, so they run without it.

### Loading firmware built elsewhere

**Load Firmware…** in the inspector (or the `load_firmware` tool, see [AI control](ai-control.md)) loads a firmware
file built elsewhere, an Intel HEX file or a raw image, as a programmer flashes it. This is how the STM32 chips get
their firmware: they compile no sketches.

## AVR: ATmega328P, ATmega2560 and ATtiny85

- **ATmega328P:** the Arduino Uno's chip, pins D0–D13 and A0–A5 as on the board.
- **ATmega2560:** the Arduino Mega: D0–D53 and A0–A15, six timers, four serial ports.
- **ATtiny85:** PB0–PB5, numbered 0–5 in the sketch; 8 MHz, no serial port.

The three are one AVR emulator with each chip's layout, at 16 MHz (8 MHz for the ATtiny85). It has:

- timers and PWM;
- the ADC;
- the USARTs (the first is shown in the inspector's serial monitor);
- SPI and two-wire (I²C) as masters, on the Uno and the Mega: `SPI` and `Wire` clock their bits out on the pins at
  the rates they set, and an I²C address is acknowledged only if something in the circuit pulls SDA low;
- external and pin-change interrupts;
- EEPROM.

It was checked against simavr instruction for instruction over millions of instructions of real sketches on all
three chips.

### ATmega168, ATmega88 and other clocks

The Uno's part can be set to the **ATmega168** or **ATmega88** (the same pins with less memory; the 88's interrupt
vectors a word each), as in Eurorack modules' AVR firmware (Mutable Instruments' Branches, the 4ms Rotating Clock
Divider). It can also be set to another clock (Mutable Instruments' Grids runs its 328P at 20 MHz). Sketches are
built for the chip and clock it is set to.

### How the emulator keeps up

- Each opcode is decoded once, into a table.
- A timer takes the ticks that only count all at once, and is looked at only at its compare matches, TOP, BOTTOM
  and overflows (and where the program reads its counter, as `micros()` does), which made the Arduino examples a
  sixth to a third faster.
- A busy-wait (a loop polling a flag that an interrupt or a peripheral sets) is counted at once up to the next
  event, all to the same cycle.
- The interpreter runs inside the run's loop rather than being called for every instruction (a tenth faster).

## RP2040: the Raspberry Pi Pico

The RP2040 part is the Raspberry Pi Pico: GP0–GP22 and GP26–GP28, 3.3 V, the LED on GP25. It is a port of
[rp2040js](https://github.com/wokwi/rp2040js) running arduino-pico firmware at 125 MHz. It has:

- the Cortex-M0+ core;
- timers and alarms;
- PWM;
- the ADC;
- GPIO interrupts;
- DMA;
- the hardware divider and interpolators;
- SPI and I²C controllers as masters (bit by bit on the pins, like the AVR's);
- the USB controller, with a simulated computer at the other end of the cable so `Serial` reaches the serial
  monitor.

PIO state machines (behind `tone()` and the I2S library) run in simulated time at their clock dividers, each block
visited only once one of its instructions falls due.

It was checked against rp2040js to the nanosecond on real sketches.

The core runs its instructions in stretches up to the next alarm or PIO instruction, the clock ticked once for each
stretch (and brought up to date whenever an instruction reaches a peripheral), to the same nanosecond as ticked
after every instruction. With the interpreter inside that loop, the Pico examples run a sixth faster.

## STM32

The three STM32 chips run firmware built with its maker's tools, loaded with **Load Firmware…**. They are the
chips of Mutable Instruments' modules, and those modules' own firmware boots and runs on them.

### STM32F405

Mutable Instruments' Rings, Clouds, Elements, Warps and Marbles; 49 pins of the 64-pin package, 3.3 V.

- **Firmware:** built with its maker's tools and loaded as the HEX file their makefiles leave (Load Firmware…). A
  firmware built to sit behind a bootloader starts from its own vector table.
- **Core:** an ARM Cortex-M4 core with its FPU, in C ([`Sources/CortexM4`](../Sources/CortexM4)). It was checked
  instruction by instruction against QEMU's Cortex-M4 (fuzzed: Thumb, Thumb-2, the FPU's flags and NaNs, IT blocks)
  and by a self-test of its interrupts, priorities and FP context.
- **Peripherals,** at their registers (RM0090): the clock tree and PLLs, flash with sector erase and programming (a
  firmware's saved settings), GPIO, EXTI, both DMA controllers, the ADCs, timers (update and compare events, PWM on
  their pins), SPI and I²S with the full-duplex extensions, I²C, the USARTs (USART1 on the serial monitor), the DAC
  and RNG.
- **Codec:** its I²S frames go to a **WM8731** codec part wired to its I²S and I²C pins, whose line outputs and
  inputs sit about half its supply at 1 V RMS full scale.

Rings, Clouds, Elements, Warps and Marbles boot and run from Mutable's own firmware. CI builds Rings from Mutable's
repository and plays it, strummed, through the codec ([`tools/arm-reference`](../tools/arm-reference)).

It runs about 90 million instructions a second where it is developed, where Rings runs at about three quarters of
real time.

### STM32F373

Plaits, Stages, Tides 2; 53 pins of the 64-pin package, 3.3 V.

- **Core:** the same core as the F405.
- **Peripherals** (RM0313): its clock tree, flash in 2 KB pages, DMA in channels, its 12-bit ADC and its three
  16-bit sigma-delta ADCs (injected groups, single-ended or differential, by DMA), SPI and I²S, the USARTs (USART3,
  Mutable's debug port, on the serial monitor) and timers 2–19. Its I²C is kept, not run.
- **Plaits** boots and drones at middle C from Mutable's firmware into a **PCM5100** on its I²S pins, at about
  three times real time where it is developed.
- **Tides 2** loops into its **DAC8564**, and **Stages** streams its six CVs to its **DAC8568**. These are the CV
  DAC part (the DAC8568 is the octal one), which takes the words these modules send over I²S: a DAC8568 word each
  frame, a DAC8564 word each PCM word.

CI builds Plaits and Tides 2 and checks Plaits' pitch and Tides 2's swing and rate.

### STM32F103

Braids, Peaks, Frames, Streams; 35 pins of the 48-pin package, 3.3 V.

- **Core:** a Cortex-M3, run as the M4 without its FPU.
- **Peripherals** (RM0008): its GPIO (CRL and CRH) and AFIO, its clock tree, flash in 1 KB pages, DMA1, two ADCs,
  timers 1–4, SPI, I²C and USARTs (USART1 on the serial monitor).
- **Converters:** their DACs on SPI are the CV DAC part (a word after each fall of its SYNC, on any of the chip's
  pins), and an MCP3204 or MCP3008 on an SPI port answers the chip frame by frame.
- **Braids** plays its first shape into its DAC8551 at 96 kHz, reading its CVs from its MCP3204 (CI builds it and
  checks its pitch).
- **Peaks, Frames and Streams** run their DACs at 48, 32 and 31 kHz a channel.

### What the model does not run

What the firmware reaches that the model does not run is said in the circuit's problems, with where in the firmware
it first did:

- a peripheral the model leaves out, such as CAN, USB or SDIO;
- one whose registers it keeps without running them, such as the F373's I²C;
- an address where the chip has nothing.

### The watchdog and resets

The independent watchdog runs on all three STM32s. A firmware that stops reloading it is reset when it runs out, as
is one that asks for a reset (SYSRESETREQ), its RAM kept and RCC_CSR saying why. The circuit's problems say how
often.

## Converters and bus parts wired to a chip

The converter parts themselves (the SPI DACs and ADCs, the I²C DAC, the I²S audio DAC) are described in
[Parts and examples](parts.md#converters).

### Logic parts on a chip's pins

Logic parts wired straight to a chip's pins see everything the chip does on them, however fast.

- The chip logs those pins' changes as it runs: the AVR after each instruction and at each SPI and two-wire event
  within one, the Pico as its GPIOs change.
- The simulator plays them into the logic parts in order.
- An SPI word clocked out at 8 MHz, sixteen bits within one step of the circuit, reaches an MCP4921 DAC bit by bit.

### How a converter is reached on the STM32s

On all three STM32s, a converter (codec, DAC, ADC) is reached only as the firmware has set the chip up, as on a
board:

- Each of its terminals must be on a pin carrying the matching signal of one port, by the pin's alternate function
  (or the F103's remaps, from ST's own pin data: [`tools/arm-reference/pinmap.py`](../tools/arm-reference/pinmap.py)).
- The port must run in a mode the part takes:
  - an SPI DAC's data changing on SCLK's rising edge, an ADC's on its falling one, MSB first, the chip the master;
  - a PCM5102 sent I²S or left-justified frames;
  - a WM8731 given its MCLK.

When the chip's frames flow and a part wired to it is not reached, the circuit's problems say which terminal is on
which pin, what the firmware has that pin carry, and what it would need, and the part gets nothing: a board wired
or programmed wrong does not seem to work.

### SPI parts on the STM32s

An SPI port as a master drives its SCK (at its idle level) and MOSI, and puts each frame on them edge by edge, in
its mode. The parts that take their bits from the pins (a 74HC595, an MCP4921 or MCP4822) therefore take them from
the chip's SPI as they do from its GPIO writes, the clock and its edge checked as above. MCP3x0x ADCs work
bit-banged too.

A **74HC165** (the parallel-in shift register that reads a panel's buttons and switches) shifts its inputs onto the
port's MISO, which the port reads just before each sampling edge, so a firmware reading it in the wrong SPI mode
misses D7 as on the board.

### I²C parts on the STM32s

An MCP4725 answers on an I²C bus, as does a **PCA9685**: sixteen 12-bit PWM outputs for a panel's LEDs. Its
registers are written and read through the chip's I²C or bit by bit from GPIO writes, its outputs switch at its
prescaler's rate between their ON and OFF counts, and it is asleep from reset as the chip is.

## Debugging

### Serial monitor

The inspector's serial monitor shows what the chip sends on its serial port:

| Chip | What the serial monitor shows |
| --- | --- |
| ATmega328P, ATmega2560 | The first USART |
| ATtiny85 | No serial monitor: it has no serial port |
| RP2040 | `Serial` over USB, through the simulated computer at the other end of the cable |
| STM32F405 | USART1 |
| STM32F373 | USART3, Mutable's debug port |
| STM32F103 | USART1 |

It also has a field to send text to the chip.

### Bus Trace and Pins

On the STM32 chips, the inspector has two more sections:

- **Bus Trace** shows what goes over the chip's buses as a logic analyzer would decode it: each SPI and I²S frame,
  I²C address, byte and stop with its acknowledge, USART byte, with its time.
- **Pins** shows what each pin carries as the firmware has set it up.

### Debugger

**Debugger**, also in the inspector of an STM32 chip, starts a GDB server for the chip, as a debug probe's server.
Connect to it with:

```
arm-none-eabi-gdb firmware.elf -ex "target extended-remote localhost:3333"
```

(or an IDE's debugger). The debugger then sets breakpoints, steps, reads and writes registers (the FPU's too) and
memory, loads firmware into flash and resets the chip (`monitor reset`), while the firmware runs in the circuit.

Halted, the core runs no instructions, but the chip's clock and peripherals run on with the circuit, as on a chip
whose debug freeze bits are clear.

## Chip Support

**Microcontroller ▸ Chip Support…** installs the compiler and the core the first time, downloaded and checked against their
checksums into JSpice's Application Support folder. There is nothing else to install.

| Chips | What is downloaded | Size |
| --- | --- | --- |
| AVR | avr-gcc and the Arduino AVR core, from Arduino's package index | about 40 MB |
| Pico | arm-none-eabi-gcc and Earle Philhower's [arduino-pico](https://github.com/earlephilhower/arduino-pico) 6.2.0, from its package index | about 240 MB |

An Arduino IDE already on the Mac is used too.

## Examples

The examples come with their firmware built in, so they run without Chip Support. They are in
**File ▸ Open Example** and in the library's Examples section:

- **Arduino (ATmega328P):** blink, PWM fade, knob and LED with serial output, melody on a speaker, a sawtooth
  arpeggio sent sample by sample to an MCP4921 DAC over SPI and through a filter.
- **Arduino Mega:** a bar graph from a pot.
- **ATtiny85:** a dimmer and a breathing LED.
- **Raspberry Pi Pico:** knob and LED with 12-bit PWM and USB serial, a melody from PIO.
- **With converter chips:** an Arduino with an MCP4822's two LFOs, an Arduino reading an MCP3008 and writing an
  MCP4725, and a Pico playing a sine through a PCM5102 over I²S.

The full list of examples is in [Parts and examples](parts.md#examples).

## Limitations

- SPI and I²C work as masters only, with no slave mode.
- The STM32 compiles no sketches (its firmware is built elsewhere).
- An STM32 firmware whose I²S port is a slave to its codec (Rings' later boards) runs at 48 kHz.
- The AVR has no watchdog, sleep modes or analog comparator.
- The Pico runs one core, and its firmware cannot write to flash (no LittleFS or EEPROM emulation).
