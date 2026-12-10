# Keyboard shortcuts

This guide lists the keys, mouse and trackpad gestures of JSpice by area: drawing and editing the schematic, the view
and the simulation, playing notes, choosing parts, switching between the board views, and the PCB editor.

In the app, **Help ▸ Keyboard Shortcuts** (⌘/, or `?` on the schematic) shows the schematic's keys and every part's
key.

## Drawing

| Key | Action |
| --- | --- |
| `⌘K` or `/` | add a part by name (**Circuit ▸ Add Part…**): type a part's name, its category or a real part it models ("TL072", "LM13700", "vactrol") and press Return |
| `↑` `↓`, `Esc` | in that palette: move through the list, close it |
| a part's key | choose that part to place (see [Parts](#parts)); the same key again goes back to selecting |
| `Esc` | back to selecting (or stop drawing); during a drag, abandon the drag and put things back where they were |
| click, drag | place the chosen part; set its length and direction |
| drag a part | move it; wires attached to it stretch |
| drag an end | resize or turn the selected part |
| double-click a part | show the inspector |
| right-click a part | add a scope or I–V curve (and, where the part allows, a frequency response, a spectrum or MIDI Learn), rotate, flip, delete |

While placing, a ghost of the part follows the pointer and a pill says what you are placing.

## Editing

| Key | Action |
| --- | --- |
| `⌘Z` `⇧⌘Z` | undo, redo |
| `Delete` (`⌫`) | delete the selection |
| `⌘D` | duplicate the selection |
| `←` `→` `↑` `↓` | nudge the selection by one grid unit (`⇧`: five units) |
| `⌘R` | rotate the selection |
| `F` or `⇧⌘R` | flip the selected parts that have a direction: transistors, op-amps, potentiometers and the other parts that stay horizontal or vertical (chips, tubes, transformers, blocks) |
| `Tab` `⇧Tab` | select the next or previous part |
| `⌘A` `⌘C` `⌘X` `⌘V` | select all, copy, cut, paste |
| `⌥⌘T` | tidy up: redraw the circuit as a neat schematic (**Circuit ▸ Tidy Up**) |
| `⇧⌘B` | save the circuit as a block (**Circuit ▸ Save as Block…**) |
| `⌘U` | upload the selected microcontroller's sketch (**Circuit ▸ Upload Sketch**; also **Upload** in the sketch editor) |

## View and simulation

| Key | Action |
| --- | --- |
| `Space` | run or pause |
| `⌘↩` | run or pause (**Simulation ▸ Run or Pause**) |
| `⇧⌘↩` | reset to time zero (**Simulation ▸ Reset**) |
| `⌥⌘I` | show or hide the inspector |
| `⌘=` `⌘-` `⌘0` | zoom in, out, to fit |
| scroll | pan |
| `⌘` + scroll, pinch | zoom |
| `⌥` + drag on empty canvas | pan |
| scroll over a potentiometer | turn it |
| `⇧⌘E` | export the schematic as an image (**File ▸ Export ▸ Image…**) |
| `⌘/` or `?` | show the keyboard shortcuts |

## Playing

With sound on and a keyboard source in the circuit, the computer keyboard plays notes instead of choosing parts.

| Key | Action |
| --- | --- |
| `A` `W` `S` `E` `D` `F` `T` `G` `Y` `H` `U` `J` `K` `O` `L` `P` `;` | notes from C, like a piano keyboard: the middle row plays the white keys, the row above the black keys |
| `Z` `X` | octave down, up |

See [sound.md](sound.md) for the keyboard sources and the sequencer.

## Parts

Many parts have a key of their own: a letter for the common ones, `⇧` and a letter for others. Each part's key is
shown beside it in the library and in **Help ▸ Keyboard Shortcuts**, so they are not all listed here. A part without a
key is added by name with `⌘K` or `/`.

| Key | Action |
| --- | --- |
| letter keys | choose a part (shown next to each part in the library) |
| `H` | net label: labels with the same name are connected; `GND` is ground |

## Board views

| Key | Action |
| --- | --- |
| `⌘1` … `⌘5` | show the schematic, the breadboard, the stripboard, the perfboard, the PCB |
| `⌥⌘B` | switch between the schematic and the PCB (**PCB ▸ Show PCB** / **Show Schematic**) |
| `⌥⌘U` | update the board from the schematic (**PCB ▸ Update Board from Schematic**) |
| `⌥⌘K` | edit the board in KiCad (**PCB ▸ Edit Board in KiCad**) |

The views are described in [breadboard-stripboard-perfboard.md](breadboard-stripboard-perfboard.md) and
[pcb.md](pcb.md).

## PCB editor

The PCB view's keys follow KiCad's. They act while the board has the keyboard (click it, or choose a tool).

### Tools

| Key | Tool |
| --- | --- |
| `X` | Route: route tracks |
| `6` | Route Differential Pair |
| `⇧V` | Add Via |
| `Z` | Draw Zone |
| `A` | Place Footprint |
| `7` `8` `9` | Tune Length: a track's length, a differential pair's, or the skew between its two lines |
| `⌃⇧L` `⌃⇧A` `⌃⇧C` `⌃⇧P` | Draw Graphics: a line, an arc, a circle, a polygon |
| `⌃⇧H` | Draw Dimensions |
| `⌃⇧M` | Measure |
| `Esc` | drop what is being drawn, routed or dragged; then back to the Select tool; then clear the selection |

Apart from `X` and `6`, the tool keys do nothing while a track is being routed.

### Routing

| Key | Action |
| --- | --- |
| click a pad, click, double-click | start a track, fix it so far, finish it |
| `V` | place a via at the track's end, to the next layer (the other side, on two layers) |
| `/` | switch the track's posture |
| `W` `⇧W` | the next track width up, down |
| `Page Down` or `+` (`=`), `Page Up` or `-` | the next copper layer, the previous; changed while routing, a via takes the track there |
| `⌫` | take back the last fixed part of the track |
| `Return` or `End` | route the track on to where its net goes next, and finish there |
| `Esc` | stop routing |

While tuning a length:

| Key | Action |
| --- | --- |
| `1` `2` | the meanders' spacing wider, narrower |
| `3` `4` | the meanders' amplitude higher, lower |
| `Esc` | drop the tuning |

### Editing

| Key | Action |
| --- | --- |
| `R` `F` | with the Select tool: rotate, flip the selected footprints (`R` also turns a selected text) |
| `D` `G` | drag the track or via under the pointer with the router; `G` drags it at any angle |
| `E` | properties: the selected zone's, the pad's under the pointer, or the footprint's |
| `L` | lock the items selected, or unlock them where all are locked |
| `I` or `U` | select all the tracks and vias of the nets of those selected |
| `⌫` | delete the selection; while drawing a zone or a graphic, take back its last corner or point |
| `F1` or `Insert` | add a corner to the selected zone, on its edge nearest the pointer |
| `B` | fill the board's zones again |
| `` ` `` | highlight the net under the pointer (again to stop) |
| `~` | clear the net highlight |
| `H` | dim the layers other than the one worked on, or show them as they are again |
| `W` `⇧W` | with Draw Graphics: the pen 0.1 mm wider, narrower |
| `⌘C` `⌘X` `⌘V` | copy, cut, paste |
| `⌘D` | duplicate the selection |
| `⇧⌘V` | **PCB ▸ Paste Special…** |
| `⌘=` `⌘-` `⌘0` | zoom in, out, to fit |
| `⌘`-click or `⇧`-click | add a footprint to the selection, or take it out |

Modifier keys while drawing and dragging:

| Key | Action |
| --- | --- |
| `⌃` | lines, polygons, zones and dimensions drawn, and points and footprints dragged, go free of the angle they are held to (and off the grid); a rectangle is held square |
| `⇧` | the pointer snaps to nothing; with the Measure tool, the measurement is held to 45° |

The board editor's undo and redo are buttons on its toolbar.

### Footprint editor

| Key | Action |
| --- | --- |
| `R` | rotate the selection 90° |
| `⌫` | delete the selection |
| `Esc` | back to selecting, with nothing selected |
