# Parts and examples

This guide lists what is in JSpice's library: the basic parts, the synth and logic chips that behave like the real
parts they are named after, the audio parts from the microphone to the speaker, the parts that can be drawn and
taken to a board without a simulation model, and the examples that come with the app.

Microcontrollers and the converter chips wired to them have a guide of their own:
[Microcontrollers](microcontrollers.md).

## The library

The library is the sidebar on the left of the window. Its search field finds parts and examples, and
**Circuit ▸ Add Part…** (⌘K) searches it from the keyboard. Its sections are Tools, Basics, Sources, Switches,
Semiconductors, Tubes & Transformers, Amplifiers, Audio, Synth Chips, Microcontrollers, Timers & Logic, Effects,
Memristors, Instruments, Blocks and Examples.

The parts, by section:

| Section | Parts |
| --- | --- |
| Basics | Wire, ground, net label, resistor, potentiometer, lamp, capacitor, inductor |
| Sources | DC, AC and square-wave voltage sources, current source, white noise, audio input, keyboard pitch and gate; also the [voltage regulators](#voltage-regulators) |
| Switches | Switch, push button; also the [footswitch and jack](#footswitch-and-jack) |
| Semiconductors | Diode, Zener diode, LED, NPN and PNP transistors, NMOS and PMOS transistors, N- and P-channel JFETs |
| Tubes & Transformers | Triode, pentode, transformer |
| Amplifiers | Op-amp, OTA, analog multiplier, comparator |
| Synth Chips | VCO, VCF, ADSR envelope, VCA, sample and hold, clock divider |
| Microcontrollers | ATmega328P / Arduino Uno, ATmega2560 / Arduino Mega, ATtiny85, RP2040 / Raspberry Pi Pico, STM32F405, STM32F373, STM32F103. See [Microcontrollers](microcontrollers.md) |
| Timers & Logic | 555 timer, Schmitt inverter, analog switch, unbuffered CMOS inverter, CMOS logic (gates, D flip-flop, decade and binary counters, analog multiplexers, phase-locked loop), a WM8731 audio codec, a CV DAC (DAC8568, DAC8564, DAC8552, DAC8551, DAC7554). See [Converters](#converters) |
| Effects | Bucket-brigade delay line, digital echo (PT2399), vactrol |
| Memristors | Memristor |
| Instruments | Voltmeter probe, ammeter, speaker; also the [VU meter](#meters) |
| Audio | The [audio parts](#audio-parts) |
| Blocks | The Port part and the circuits saved as blocks, described in [Simulation](simulation.md) |

Transistors, op-amps, OTAs, chips and potentiometers can be flipped as well as rotated.

## Choosing a model

There is one op-amp symbol, one OTA symbol and so on. The specific part is chosen in the inspector's **Model** menu.

A model is found by the other names its part goes by:

- the quad of a dual (TL084, MCP6004, OPA4171),
- another maker's (NJM4558, V2164),
- a newer grade (LME49720).

The name kept is the one shown first.

### Hidden supplies

Chips that share supply pins in real life (one gate of a 40106, one OTA of an LM13700) use a hidden supply set in
the inspector. The 555 has its own VCC and GND pins.

## Op-amps

A model has its open-loop gain, output swing, slew rate, gain-bandwidth and input offset, so an LM358 visibly slews
where a TL072 does not.

| Group | Models |
| --- | --- |
| General | Ideal, TL072, LM358, NE5532, LM741 |
| Pedals | JRC4558 (the Tube Screamer's), LM308 (the RAT's, slewing at 0.3 V/µs), CA3130, CA3140, TL074, TL064, OPA2134, LM833 |
| Eurorack modules | NJM2068 (4ms'), OPA1652, OPA2171 |
| Rail-to-rail on 3.3 V | MCP6002 and LMV358, which scale CVs into a microcontroller's ADC |

An op-amp can swing about half a single supply, as in a 9 V pedal.

The low-noise op-amps for discrete preamps and line stages (NE5534, OPA1612, LM4562) are listed with the
[audio parts](#mic-preamps).

![Triangle and square LFO with two TL072 op-amps](lfo.png)

## OTA and multiplier

| Part | Models | What is modelled |
| --- | --- | --- |
| OTA | LM13700 or CA3080 | Output current `I_abc·tanh(V_in / 2V_T)`, bias pin one or two junctions above V−, output clamps below the supply |
| Multiplier | AD633 and MPY634 | `out = x·y / 10 V`, softly limited; for ring modulators and VCAs |

## Delays, echo and reverb

### Bucket-brigade delay line

Models: MN3207, MN3008, MN3005 (`delay = stages / 2·clock`), for chorus, flanger and echo.

- Its clock is either its own, swept by a control voltage, or the one on its clock pin, as on the real chip. On its
  clock pin it takes a sample at each clock cycle and moves its buckets along, holding the sample at its end.
- It can be driven by an MN3101 or MN3102 clock driver: CP1 and CP2 in antiphase at about `1 / (2.2 R C)`, R from
  RX; an LFO through a resistor into RX sweeps it; VGG is at 14/15 of the supply.
- Driven this way, it counts the driver's cycles exactly however long the steps are, so a 500 kHz flanger clock
  works at an audio step.
- The MN3011 has six taps (396, 662, 1194, 1726, 2790 and 3328 stages).

### Digital echo: PT2399

- The resistance from pin 6 to ground sets the delay, as on the chip: about 11.5 ms per kΩ plus 24 ms, so 31 ms at
  600 Ω and 342 ms at 27.6 kΩ, as in its datasheet.
- Pin 6 is modelled as an internal reference behind about 2.1 kΩ, so a control voltage through a resistor modulates
  the delay too.
- The longer the delay, the slower the chip's clock, so its echo gets darker (about 20 kHz of bandwidth at 30 ms,
  2.4 kHz at 340 ms) and noisier.

### Digital reverbs

- **FV-1 effects processor**, with its eight ROM programs (chorus, flange and tremolo with reverb, pitch shift,
  pitch-echo, test, two plate reverbs after Dattorro), its three pots as Spin assigns them, at 32.768 kHz through
  clipping converters, with stereo outputs. Spin's code is not published, so the programs are rewritten.
- **Belton BTDR-2H brick:** a spring's sound from delay chips, wet only.

The spring reverb tank is with the [audio parts](#spring-reverb).

## Vactrols and optocouplers

- **Vactrol:** VTL5C3, NSL-32. An LED and an LDR whose resistance follows the light with separate attack and decay
  times, for lowpass gates, compressors and opto tremolo.
- **H11F1 photo-FET optocoupler:** a FET channel under 200 Ω at 16 mA that follows its LED within tens of
  microseconds.

## Synth chips

Each synth chip is worked out once per step from its inputs, so they cost almost nothing to simulate.

| Part | Models | What is modelled |
| --- | --- | --- |
| VCO | AS3340 (CEM3340) | One volt per octave with exact tracking; saw, triangle, pulse (width from ±5 V on PW) or sine, PolyBLEP-smoothed so high notes do not alias |
| Function generators | XR2206, ICL8038, LM566 | XR2206: sine or triangle and square at `1 / (R C)`, amplitude modulation on its AM input. ICL8038 and LM566: the frequency set by the timing current as on the chips |
| VCF | AS3320 (CEM3320), SSM2044, IR3109 (Roland's) | Four-pole 24 dB/octave low-pass with soft saturation, one volt per octave, resonance up to self-oscillation |
| Envelope | AS3310 (CEM3310) | ADSR with gate and retrigger inputs and analog-style exponential curves (attack reaches the peak in the attack time; decay and release go nine tenths of the way in theirs) |
| VCA | SSM2164, or linear | SSM2164: exponential, −33 mV/dB. Linear: unity gain at 5 V |
| Sample and hold | Clocked, or LF398 | Clocked: samples on each rising edge. LF398: tracks while high, holds while low, with droop |
| Comparator | LM393, LM311 | LM393 pulled up to 5 V, LM311 ±12 V, with hysteresis |
| Clock divider | CD4013, CD4017 carry out, CD4040 | CD4013: ÷2, a sub-oscillator. CD4017 carry out: ÷10. CD4040: ÷16. With a reset input |
| Noise | White, or MM5837 | White noise, or the MM5837's 17-bit shift register, as in drum machines |

The **LM3900 Norton amplifier** is built from its transistors: its inputs are junctions, and it amplifies the
difference of their currents.

![Sample and hold: a CD4066 switch and a TL072 buffer](sample-hold.png)

## Tubes

Tubes use Norman Koren's equations (smooth, fitted to the published curves) and the capacitances between their
electrodes, so a 12AX7 stage rolls off its top end through the Miller effect as a real one does.

| Part | Models | Notes |
| --- | --- | --- |
| Triode | 12AX7 (ECC83), 12AT7, 12AU7, ECC88 | The grid draws current above the cathode, so an overdriven stage biases itself as in a guitar amp |
| Pentode | 6L6GC, EL34 | With their screen grids |

## Transformer

The transformer has a primary inductance, turns ratio, coupling (leakage) and winding resistances. It blocks DC,
and its low end falls off with the primary inductance.

Presets:

- output (8 kΩ : 8 Ω)
- mains (230 V : 12 V)
- interstage (1 : 2)

Centre-tapped transformers for a diode ring are with the [audio parts](#ring-modulators-and-mixers).

## Diodes and Zeners

- **Diodes:** 1N4148, 1N4001, 1N34A and OA90 (germanium), BAT41, 1N5817, 1N5819 and BAT54 (Schottky). The BAT54S
  is two in series, the clamp on Eurorack inputs.
- **Zener:** a plain 5.1 V one, and the LM4040 precision shunt references (2.5 V and 10 V), their voltage at 100 µA
  held within 10 mV up to 15 mA.

## Transistors, JFETs and MOSFETs

| Kind | Models |
| --- | --- |
| Transistors | 2N3904, BC547C, 2N5088, 2N5089, MPSA18, 2N2222, BC549C, BC108, 2N3906 |
| Germanium transistors | AC128, NKT275 and OC44 |
| Matched transistors | SSM2212, SSM2220 and CA3046 |
| JFETs | J113 and 2SK30A; the N-JFET part also has 2N5457, J201 and 2N3819 |
| MOSFETs | 2N7000, BS170 and BS250 |

Potentiometers have a linear or an audio taper.

### Junction capacitances

Junctions have SPICE's capacitances:

- each diode's, LED's and transistor junction's depletion capacitance, which falls as it is reverse biased;
- the charge a forward current stores for its transit time, which a 1N4001 must give back before it blocks, and
  which makes a BC108's collector roll off its top end through the Miller effect.

The real parts carry their datasheet values.

### Temperature

The circuit's temperature is set in the inspector with nothing selected, or with the `set_temperature` tool (see
[AI control](ai-control.md)).

Diodes, LEDs, transistors, JFETs and MOSFETs work at the circuit's temperature, from −40 to 125 °C. Their
saturation currents are scaled as in SPICE (kT/q is 25.865 mV at 27 °C, with ngspice's constants, as a
manufacturer's card assumes), so a junction drops about 2 mV less per degree hotter and a bias point drifts as it
would on the bench.

## Timers, inverters and switches

| Part | Models | Notes |
| --- | --- | --- |
| 555 | NE555, TLC555 | Has its own VCC and GND pins |
| Schmitt inverter | One gate of a CD40106 or 74HC14 | |
| Analog switch | One switch of a CD4066 or DG411 | |
| Unbuffered inverter | One inverter of a CD4069UB or CD4049UB | Modelled as its two transistors |

Biased by a feedback resistor, the unbuffered inverter is the CMOS amplifier of fuzz pedals and preamps: a gain of
about 25 at 9 V, clipping softly at the rails.

![CMOS inverter in dark mode](cmos-dark.png)

## CMOS logic

The supply of the CMOS logic parts is hidden like the 40106's and set in the inspector.

| Part | Models | Notes |
| --- | --- | --- |
| Logic gate | One gate of a CD4093 (Schmitt NAND, for gated oscillators), CD4011 (NAND), CD4001 (NOR), CD4081 (AND), CD4071 (OR), CD4070 (XOR), CD4077 (XNOR), 74HC132, 74HC00 or 74HC86 | |
| D flip-flop | One half of a CD4013 | With set and reset |
| Decade counter | CD4017 or 74HC4017 | With its ten decoded outputs, clock inhibit and carry out |
| Binary counter | CD4040 or 74HC4040 | Twelve stages, counting on the falling edge |
| Analog multiplexer | CD4051 or 74HC4051 | Eight channels |
| Analog selector | One switch of a CD4053 or 74HC4053 | Two channels |
| Shift register | One half of a CD4015, or a 74HC595 | The 74HC595 with its output latch and enable |
| Phase-locked loop | CD4046 or 74HC4046 | See below |

How the inputs and outputs behave:

- Plain CMOS inputs switch at half the supply, Schmitt inputs at their two thresholds.
- Outputs drive towards the supply or ground through their output resistance.
- The multiplexers connect the selected channel through their on resistance.

The phase-locked loop:

- Its VCO runs from fMin to fMax as VCO IN goes from 0 V to the supply.
- Phase comparator 1 is an XOR.
- Phase comparator 2 is the edge-triggered phase-frequency detector, driving high or low or letting its output go,
  so the loop filter holds while the loop is locked.

## Converters

These are the DACs and ADCs a microcontroller talks to over SPI, I²C or I²S. They sit with the CMOS logic in the
library's Timers & Logic section and, like it, have a hidden supply set in the inspector. How a chip reaches them is described in
[Microcontrollers](microcontrollers.md#converters-and-bus-parts-wired-to-a-chip).

| Part | Models | What is modelled |
| --- | --- | --- |
| SPI DAC | MCP4921 (12 bits), MCP4822 | MCP4921: write 0x3000 plus the code with CS low and OUT goes to `VREF × code / 4096`. It shifts SDI in on SCK's rising edges and latches the word when CS rises, with LDAC low. The MCP4822 has two, A and B (bit 15), and its own 2.048 V reference |
| SPI ADC | MCP3008, MCP3208, MCP3204 | MCP3008: eight channels of 10 bits. MCP3208 (and the four-channel MCP3204): 12 bits, as Mutable Instruments' modules read their CVs, the same frame with two more bits. After a start bit, single-ended or differential and the channel, it samples the input and answers on DOUT, a null bit and then the code, bit by bit as the clock runs |
| I²C DAC | MCP4725 | At 0x60 (0x61 with A0 high), in fast mode or with the write-DAC command, acknowledging each byte by holding SDA low |
| I²S audio DAC | PCM5102 | 16 to 32 bits a sample, reading each channel's word one BCK after LRCK changes, 2.1 V RMS at full scale about ground |

The ADC and the I²C DAC answer within a transfer: a microcontroller calls back as it logs each change to their
pins, so they move on at once, and what they drive back (a DOUT bit, an acknowledge) is what the chip reads from
then on.

The WM8731 audio codec, the CV DAC (DAC8568, DAC8564, DAC8552, DAC8551, DAC7554), the 74HC165 shift register and
the PCA9685 PWM driver are described with the STM32 chips that use them, in
[Microcontrollers](microcontrollers.md#stm32).

## Audio parts

The audio parts go from the microphone to the speaker. Each part is a real chip or transducer chosen in the
**Model** menu, simulated as the circuit inside it, so it exports to SPICE and lays out on the breadboard like any
other part.

Most of them are in the library's **Audio** section. A few are elsewhere:

- The footswitch and the jack are in Switches, the voltage regulators in Sources, and the VU meter and the speaker
  in Instruments.
- The low-noise op-amps (NE5534, OPA1612, LM4562), the headphone drivers (NJM4556, TPA6120) and the TDA2030, LM1875
  and LM3886 power amps are models of the op-amp part.
- The THAT2180 is a model of the VCA part.

### Microphones and pickups

- **Dynamic microphones:** SM58 and SM7B types, with their source impedance, speaking a synthesized voice.
- **Condenser microphones:** large- and small-diaphragm condensers that need 48 V phantom power through 6.81 kΩ per
  leg.
- **Electret capsules,** with their JFET inside, biased through a resistor.
- **Guitar pickups** (single coil, humbucker, P-90, hot humbucker): an inductance and resistance with the coil's
  capacitance, so a cable's capacitance and the volume pot shape their tone as on a real guitar.

### Mic preamps

- **Instrumentation amplifiers:** SSM2019, THAT1510, THAT1512 and INA217, the gain set by one resistor between RG1
  and RG2, with their input noise.
- **Low-noise op-amps** for discrete preamps and line stages: NE5534, OPA1612, LM4562.

### Balanced lines

- **Receivers:** INA134, THAT1240 and THAT1246.
- **Drivers:** DRV134 and THAT1646.
- **An XLR cable** that picks up 50 or 60 Hz hum on both legs, slightly unequally, so a receiver's common-mode
  rejection can be heard working (or a single-ended input heard failing).

### Headphone and power amps

- **Headphone drivers:** NJM4556 and TPA6120.
- **The LM386.**
- **Power amps:** TDA2030, LM1875 and LM3886, with their output swing and slew rate.
- **The speaker** has Thiele–Small models (full-range, guitar, woofer, 32 Ω and 300 Ω headphones): its impedance
  rises at its resonance and with its voice coil's inductance, as an amplifier sees it.

### Dynamics

- **THAT2180 VCA** (−6.1 mV/dB).
- **THAT2252 RMS detector** (+6.1 mV/dB, so the two make a compressor with no scaling between them).
- **THAT4301,** with both and a spare op-amp.
- **Peak and average detectors.**
- **NE570/SA571 compander.**
- **SSM2166 mic preamp,** which compresses above its rotation point and gates below its threshold.

### Ring modulators and mixers

- The MC1496 balanced modulator and the SA612 mixer with its oscillator, both built transistor by transistor.
- Centre-tapped transformers for a diode ring.

### Footswitch and jack

- **The 3PDT footswitch of true-bypass pedals:** three poles, each joined to its bypass or its effect throw. Click
  it like a switch.
- **The switched jack of Eurorack modules (a Thonkiconn):** unplugged, its tip rests on its normal lug, so an input
  reads what it is normalled to. Click it to plug a cable in, and the tip joins the cable's plug, which a wire takes
  to another jack's plug as a patch cable does.

### Voltage regulators

- **Fixed:** LM7805, 78L05, LM7812, the negative 79L05 and LM7912, and the LM1117-3.3 of a microcontroller's
  supply.
- **Adjustable:** LM317 and LM337 (1.25 V between OUT and ADJ, set by a divider).

Each is simulated as an error amplifier holding its output at the reference through a pass transistor, which drops
out at its dropout below the input, with its quiescent current drawn from the input. There is no current limit or
thermal shutdown.

### Tone

- The LM1036 DC-controlled volume, bass and treble chip.
- Passive tone stacks, the Baxandall, a gyrator graphic EQ and a state-variable parametric EQ are in the
  [examples](#examples), built from parts.

### Spring reverb

Long and short tanks, driven at 8 Ω, 150 Ω or 1475 Ω: dispersive springs whose drips and twang come from chains of
all-pass filters, as in the real tank's delay lines.

### Meters

- A VU meter (+4 dBu or −10 dBV, with the needle's 300 ms ballistics) and a peak programme meter, drawn as a needle
  on the schematic and the front panel.
- The LM3914, LM3915 and LM3916 bar-graph drivers lighting ten LEDs.

## Parts without a simulation model

A board needs parts JSpice has no model for: a USB-C connector, a sensor, any chip.

### KiCad's library symbols

Search the library (or ⌘K) for any symbol of KiCad's own libraries by its name, keywords or description ("USB C",
"BME280", "LM358") and place it.

- It is drawn as KiCad draws it (its body, its pins with their names and numbers), turned and flipped like any
  other part, and wired at its pins' ends.
- A symbol of several units (an op-amp's two amplifiers and its supply) is placed a unit at a time, as KiCad places
  it: U1A, U1B, U1C are one package.
- The symbol is kept whole in the circuit's file, as KiCad's schematics keep theirs, so the circuit opens where
  KiCad's libraries are not installed.

### A part of your own

**New Part…** (in the library and the Circuit menu) makes a part of your own: a box with the pins you name and
number down each side, a reference and a footprint, kept in a KiCad symbol library file that KiCad reads too.

### What these parts do

- They are not simulated: their pins are open circuits, and the status bar says which parts they are.
- The inspector has a part's value, footprint (chosen from those the symbol's own footprint filters allow, as
  KiCad's footprint assignment offers them), datasheet and pins.
- They go to the board with the rest of the circuit. See [Printed circuit boards](pcb.md).

## Examples

The examples are in **File ▸ Open Example** and in the library's Examples section.

### Basics

- LED and switch
- Voltage divider
- Capacitor charging
- RC low-pass filter
- LC oscillator
- Half-wave rectifier
- Zener regulator
- Light dimmer
- Blinking LEDs (astable multivibrator)
- Transistor switch
- CMOS inverter
- Op-amp amplifier
- Triangle and square LFO (two TL072s)
- OTA VCA (LM13700)
- 555 LED flasher
- Schmitt trigger oscillator (40106)
- Sample and hold (CD4066 and TL072)

### To listen to

- 555 beeper
- Schmitt oscillator tone (turn the pot to change the pitch)
- OTA tremolo (an LM13700 VCA whose gain a slow LFO sweeps)
- LM13700 resonant filter (a 12 dB/octave state-variable filter with cutoff and resonance pots, on a square wave)
- Wind (noise through that filter)

### Effects

- Ring modulator (AD633)
- BBD chorus (MN3207)
- Fuzz Face (on a sine, and on a recorded guitar riff)
- A single-ended tube amp (12AX7 into 6L6GC and an output transformer)
- Diode-clipper overdrive
- Vactrol lowpass gate

### To play

- Keyboard VCO (1 V/octave)
- Mono synth (VCO, envelope and VCA)
- A full synth voice (VCO through the resonant filter and a VCA, one envelope opening both)
- That voice playing a sequenced bassline

### Synth chips

- A chip synth voice (two AS3340s and a CD4013 sub-oscillator through an AS3320 and a VCA, an AS3310 opening both,
  playing an arpeggio)
- Random notes (noise through a clocked sample and hold into a VCO)
- Comparator PWM (an LM311 comparing a triangle with a slow sine)

### CMOS

- An 8-step sequencer (a CD4093 clock, a CD4040 counter and a CD4051 picking one of eight knobs for a VCO)
- A four-step Baby 10 (CD4017)
- A CMOS drone (CD4093 oscillators, a CD4070 XOR and a CD4013 sub-octave)
- A PLL octave-up (a CD4046 locked to twice its input through a CD4013)
- A two-stage CD4049UB fuzz
- A PT2399 echo with time and repeats knobs

### Blocks

- One tone stage saved as a block and used twice, each copy with its own knob

### Arduino, ATtiny85 and Pico

These come with their firmware built in. See [Microcontrollers](microcontrollers.md).

- **Arduino (ATmega328P):** blink, PWM fade, knob and LED with serial output, melody on a speaker, a sawtooth
  arpeggio sent sample by sample to an MCP4921 DAC over SPI and through a filter
- **Arduino Mega:** a bar graph from a pot
- **ATtiny85:** a dimmer and a breathing LED
- **Raspberry Pi Pico:** knob and LED with 12-bit PWM and USB serial, a melody from PIO

### Audio

- A dynamic mic into an SSM2019 preamp
- A condenser on phantom power
- An electret preamp
- An LM386 amp
- A TDA2030 power amp into a 12" guitar speaker
- A headphone amp
- A balanced line through a humming cable
- A feed-forward compressor (THAT2252 and THAT2180)
- An NE570 compander
- An opto compressor
- A noise gate
- Fender and Marshall tone stacks
- A Baxandall
- A graphic and a parametric EQ
- An LM1036 tone control
- A guitar pickup into a fuzz
- A spring reverb
- An LM3915 level meter

### Chips

- A Tube Screamer and a RAT
- MC1496, SA612 and diode ring modulators
- A Bode frequency shifter
- An XR2206 generator
- An LM3900 amplifier
- A 74HC595 sequencer
- A BBD chorus with its MN3102 clock driver
- An MN3011 multi-tap echo
- An FV-1 reverb
- A Belton brick reverb
- An H11F1 tremolo
- An SSM2166 voice
- A THAT4301 compressor
- A true-bypass pedal
- An Arduino with an MCP4822's two LFOs
- An Arduino reading an MCP3008 and writing an MCP4725
- A Pico playing a sine through a PCM5102 over I²S

### Memristor

- Memristor hysteresis
- Memristor programming

![Memristor hysteresis with an I–V curve scope](memristor.png)
