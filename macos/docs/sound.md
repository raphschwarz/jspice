# Sound

A JSpice circuit can be heard as well as watched. This guide covers listening to a circuit through a speaker part,
playing a sound file or a live instrument into it, playing it from a keyboard, a MIDI keyboard or the step sequencer,
the front panel of knobs and switches, MIDI Learn, exporting sound, and running a circuit as an Audio Unit in a music
app.

Drawing the circuit, scopes and the analyses are in [Drawing and simulating a circuit](simulation.md). The audio
parts and the sound examples are listed in [Parts](parts.md).

## Hearing a circuit

Put a speaker (⇧O) across an output and press **Sound** in the toolbar. The button is available once the circuit has
a speaker.

- The circuit runs in real time, one simulation step per audio sample, on a thread of its own, and you hear it
  through the Mac's output.
- The sound passes through a DC blocker and a soft limit, so a stuck rail is silent and nothing clips harshly.
- You can turn a potentiometer or flip a switch while it plays.
- The speaker's **full scale** sets the voltage that plays at full volume.

## Playing sound into a circuit

The **Audio In** source (⇧P) plays a sound into the circuit. What it plays is chosen in the inspector:

- **A built-in guitar riff.**
- **A sound file:** any sound file macOS can read (WAV, AIFF, MP3, AAC…). It is mixed to mono, can be up to a minute
  long, and is kept in the circuit file.
- **The Mac's live input**, while sound is on, so a guitar through an audio interface plays the circuit in real time.

The riff or file plays once or looped.

The source's **level** is the voltage of full scale: 0.5 V by default, about a guitar's pickup.

The **Fuzz Face on a guitar riff** example puts it together.

### Exporting sound

**File ▸ Export ▸ Sound…** renders the speaker to a 24-bit WAV file offline:

- as long as you like, and however heavy the circuit is;
- through the same DC blocker and soft limit as the live sound;
- with any knob that is [moving back and forth](simulation.md#knob-movement) recorded moving.

## Playing a circuit

Two sources turn a circuit into an instrument:

- **Keyboard Pitch** (⇧K) puts out 1 V per octave (0 V at C2).
- **Keyboard Gate** (⇧G) puts out a gate while a key is held.

The newest key sounds, and the pitch stays on the last note after release. Give the pitch some **glide** for
portamento.

### From the Mac's keyboard or a MIDI keyboard

With sound on, play the keyboard sources:

- from the Mac's keyboard: A W S E D F T G Y H U J K O L P ; as in GarageBand, with Z and X to change octave;
- or from any MIDI keyboard (notes and pitch bend).

### Step sequencer

A **step sequencer** plays the keyboard sources by itself. It is in the inspector when the circuit has a keyboard
source.

- Up to 32 steps of notes or rests, at a sixteenth note each.
- Tempo and gate length can be set.
- It keeps time with the circuit, so it is exact with sound on and in automated simulations (see
  [AI control](ai-control.md)).

### Examples

- **Keyboard VCO** is a real 1 V/octave oscillator: a PNP exponential converter and an LM13700 triangle core.
- **Mono synth** plays its square wave through an LM13700 VCA opened by an attack–release envelope (the gate charges
  it through a DG411 switch).

## Front panel

Below the schematic, the circuit's potentiometers, switches and push buttons appear as hardware controls on a
faceplate, like a plugin's interface for testing an audio circuit:

- knobs to drag (double-click to centre),
- bat toggles to flip,
- buttons to hold,
- LEDs as panel lamps,
- a level meter for the speaker that turns red when the sound clips.

Double-click a label to rename the part.

Toggle the panel with **Show ▸ Front Panel** in the toolbar (or **View ▸ Front Panel**).

![A Schmitt oscillator circuit running in dark mode: below the schematic, a front panel with one knob for the potentiometer and a level meter for the speaker, and below that two scopes](images/panel-dark.png)

Knobs inside [blocks](simulation.md#blocks) appear on the panel too, under the block's name. Right-clicking a knob
offers **Move Back and Forth**, which turns it by itself; see [Knob movement](simulation.md#knob-movement).

## MIDI Learn

A knob, switch or button can be tied to a control on a MIDI controller:

1. Right-click a knob, switch or button, on the front panel or the schematic, and choose **MIDI Learn** (the part's
   inspector has a **MIDI Learn** button too).
2. Move a knob, fader or button on the MIDI controller.

From then on the controller turns that knob (across its whole travel) or flips that switch (on from 64 up). Knobs
inside blocks can be learned too.

- The mapping is saved with the circuit and shown under the control.
- **Forget** takes it away.
- Esc cancels learning.

## Audio Unit

JSpice.app carries an Audio Unit for Logic, GarageBand, Ableton Live and any other music app. It has two forms:

| Audio Unit | What it does |
| --- | --- |
| **JSpice: Circuit Effect** | Runs a circuit with the track's sound in its audio inputs |
| **JSpice: Circuit Instrument** | Plays a circuit from MIDI notes on its keyboard sources (the last note held sounds) |

- **Presets.** Its presets are the sound examples and every circuit saved with **File ▸ Export ▸ Audio Unit…** (kept
  in `~/Music/JSpice/Audio Units`).
- **Parameters.** The circuit's knobs and switches are the plugin's parameters, for automation.
- **Sessions.** The session saves the whole circuit.

To check it in a real host, follow the [Audio Unit checklist](audio-unit-checklist.md).
