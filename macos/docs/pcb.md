# Printed circuit boards

JSpice takes a circuit from schematic and simulation to a board a board house can make. The **PCB** view (⌥⌘B) is
the circuit's printed circuit board: a [KiCad](https://www.kicad.org) project beside the circuit's file, made from
the schematic, placed, routed and checked in JSpice's own board editor, and kept in step with the schematic both
ways, as Eagle and Fusion keep theirs.

This guide covers making the board, the board editor and its router, the board's setup, the checks, and working
with KiCad. Making the fabrication files, panels, buying the parts and building the board by hand are in
[Fabrication and assembly](fabrication-and-assembly.md).

![The PCB view: the blinker's board with two connections still to route, the tools above it and the Board tab beside it](images/pcb-routed-light.png)

## JSpice and KiCad

The board editor is KiCad 10's board code brought over from C++ to Swift and checked against KiCad itself: its
file format, its interactive router, its zone filler, its design rules check, its fabrication writers, its 3D
viewer, its footprint editor, its net inspector, its stackup and impedance calculations, and the rest listed under
[How it is built](#how-it-is-built). KiCad's file format holds the board, so the board is an ordinary KiCad
project that KiCad opens as its own. JSpice is what joins it to the schematic.

KiCad itself (10 or later) is still used for some things:

| What you do | What it needs of KiCad |
| --- | --- |
| Open the PCB view at all: make a board, see it, edit it, keep it in step with the schematic, choose footprints | KiCad 10 or later **installed** (JSpice looks for it where its installer puts it, `/Applications/KiCad/KiCad.app`). Its footprint libraries give the parts their footprints. KiCad does not have to be running. |
| Place, route, drag, draw, pour and fill zones, add teardrops, tune lengths, the checks made as you edit, the net inspector, the 3D view | Nothing more: this is JSpice's own code. Two exceptions: a board with one of the few things JSpice's filler does not fill yet has its zones filled by KiCad's command line, and the 3D view has `kicad-cli` turn footprints' STEP and IGES models into triangles. |
| **Edit in KiCad**, the live link, cross-probing | KiCad's PCB editor open on the board, with KiCad's API on. |
| **PCB ▸ Check Design Rules** (KiCad's full check) | `kicad-cli`. |
| **PCB ▸ Fabrication Files** | `kicad-cli`; or, with **Use KiCad** turned off, JSpice's own writers, which make no STEP model and no picture of the board. |
| **Circuit ▸ Check Schematic** | Nothing: the electrical rules check is brought over too. |
| **File ▸ Export ▸ KiCad Schematic…** | Nothing; KiCad's stock symbols are used where its libraries are installed. |
| **File ▸ Export ▸ Schematic PDF…** | `kicad-cli` plots it where KiCad is installed; otherwise the canvas's drawing is printed. |
| **File ▸ Export ▸ KiCad Netlist…** | Nothing. |

Where KiCad is not installed, or is older than 10, the PCB view says so, with a **Download KiCad** link and a
**Look Again** button for once it is installed, and the PCB menu's commands lead to that view. The one piece of
all this that needs no KiCad at all is JSpice's own fabrication writers, which make the Gerbers, drill and
position files of a board file that already exists: see
[With KiCad, or without](fabrication-and-assembly.md#with-kicad-or-without).

## Making a board from a schematic

1. **Save the circuit.** The board is kept beside the circuit's file, so an unsaved circuit's PCB view asks you to
   save it first.
2. **Open the PCB view**: **View ▸ PCB** (⌘5), or **PCB** in the toolbar.
3. Choose the **Parts** (through-hole or surface-mount) and the **Copper layers** (2, 4 or 6), and click
   **Make Board**.

The board is `circuit.kicad_pcb` (with `circuit.kicad_pro`) beside `circuit.jspice`. A circuit that is renamed or
saved as another file keeps the board it had.

### What goes on the board

Each part goes on a footprint from KiCad's libraries:

| Part | Through-hole | Surface-mount |
| --- | --- | --- |
| Resistors | ¼ W axial | 0805 |
| Capacitors | ceramic discs; radial electrolytics sized by their capacitance | 0805; SMD electrolytics sized by their capacitance |
| Diodes | DO-35 (signal diodes) or DO-41 (rectifiers) | SOD-123 (signal diodes) or SMA (rectifiers) |
| LEDs | 5 mm | 0805 |
| Transistors | TO-92, with their pads in KiCad's order | SOT-23, with their pads in KiCad's order |
| Chips | DIP, with their units packed | SOIC, with their units packed |
| Pots | Alpha pots | Alpha pots (through-hole in either style) |

- Supplies, and what is wired from off the board, go on pin headers.
- The parts are placed in the schematic's order inside an outline round them.
- The supplies and ground are in a *Power* net class with wider tracks.

### A part's footprint and its place on the board

Select a part in the schematic and the inspector's **Board** tab shows it as the board has it:

- **Footprint.** Type it, or **Choose…** one from KiCad's libraries, drawn as it will be on the board: a library
  and one of its footprints, or a search of them all. For a symbol of KiCad's libraries that has footprint
  filters, the list can be held to the footprints the symbol allows. **Use JSpice's Choice** goes back to the
  footprint JSpice gives the part for the board's style.
- **On the board.** A part left off the board is wired to it from elsewhere: a supply, a speaker, a sensor.
- **Fitted.** A part not fitted keeps its place on the board but is left out of the assembly files.
- **Polarity** (electrolytics): **Turn Round** turns the capacitor round on the board.
- **Pinout** (transistors): the legs in the order of the footprint's pads, where the transistor's own order is
  not its footprint's.

A part JSpice has no footprint for is named in the PCB view (*No footprint for …*) until you choose one. With no
part selected, the inspector shows the board's own settings: its parts' style, its copper layers and its file.

### Parts without a simulation model

A part without a simulation model (a symbol of KiCad's libraries, or a part of your own) goes on the footprint
its symbol names or you choose, its units together as one package. Each pad is on the net of the pin of its
number, as KiCad's own netlist of the same schematic has them:

- a pad for each number of a stacked pin;
- a pad two pins share once;
- a hidden power pin on the net of its name;
- a pin left free alone on a net named for it;
- a net nothing names named after its pin as KiCad names it (`Net-(U1-SDA)`).

In the schematic such parts are drawn and wired, not simulated:

- A symbol of KiCad's libraries in a schematic is drawn, wired and taken to the board, not simulated.
- KiCad's power symbols are not offered (JSpice's ground and net labels do their work).
- A symbol's reference and value are JSpice's own labels beside the part, not texts where the symbol puts its
  fields.
- A stacked pin's numbers are written as the symbol has them (`[1-4]`), not set one to a line between braces as
  KiCad sets them.
- A pin's alternate functions are kept with the symbol but cannot be chosen.
- A symbol whose pins need KiCad's 1.27 mm grid (one unit in fourteen of the stock libraries') is drawn twice the
  size of the others, so that every pin's end is on JSpice's grid.
- A part of your own is a box with pins: for any other shape, draw the symbol in KiCad's symbol editor and place
  it from its library.

Placing such parts is described in [Parts](parts.md).

### Change either; the other follows

**Schematic to board.** Every change to the schematic that changes the board (a part added, deleted or given
another value or footprint, a wire moved to another net) goes to the board once the schematic rests:

- With KiCad's PCB editor open on the board and KiCad's API on, it goes to the board in KiCad's open editor, as
  one change KiCad's own Undo takes back.
- With KiCad closed, the board's file is changed instead.
- New footprints arrive below the board, exchanged ones keep their place, and tracks follow their pads to their
  new nets.
- Undoing a change in JSpice takes it back on the board too.

Bringing a board up to date with the schematic follows KiCad's own *Update PCB from Schematic*: footprints matched
by their link to the schematic, exchanged in place, their fields and pads' nets updated and their tracks' nets
carried along, as KiCad's netlist updater does them.

**Board to schematic.** Changes made on the board come back: a part renamed, given another value or footprint, or
marked not to be fitted in KiCad changes the schematic, as one change JSpice's Undo takes back.

- Where both sides changed the same thing, the schematic's change stands.
- A part deleted on the board waits for your word. The side panel lists it under *Deleted on the board*, with
  **Delete from Schematic** and **Put Back**.
- Mounting holes, logos and test points placed on the board alone stay.

The side panel's Board tab says how the two stand: *The schematic and the board agree*, or the changes still to
take to the board with an **Update Board** button. **PCB ▸ Update Board from Schematic** (⌥⌘U) brings the two
together at any time. What each update did, both ways, is listed under *Changes*.

If KiCad has the board open with its API off, JSpice cannot reach it and will not change the file under it: the
panel says so and offers **Turn On KiCad's API** (see [Working with KiCad](#working-with-kicad)).

## The board editor

### The view

The PCB view draws the board as KiCad's PCB editor draws it: copper, pads, holes, silkscreen, the board's outline
and the connections still to route (thin lines between pads).

- **Top** and **Bottom**, above the board, look at it from the top or from underneath (mirrored).
- Moving the pointer over the board shows where it is in millimetres, and the pad and its net, or the part, its
  value and its footprint, under it.
- **View ▸ Zoom In**, **Zoom Out** and **Zoom to Fit** (⌘=, ⌘-, ⌘0) and the zoom control on the board's corner
  zoom it.
- The two buttons beside Top and Bottom open the [net inspector](#the-net-inspector) and the
  [3D view](#the-3d-view).

Above the board are two rows: the tools and what acts on the whole board, and under them the options of the tool
chosen and of what is selected.

### Layer names

The app calls layers by plain names. The board's files keep KiCad's names, and a layer you have given a name of
your own in KiCad keeps it here too.

| In JSpice | In KiCad |
| --- | --- |
| Top Copper, Bottom Copper | F.Cu, B.Cu |
| Inner 1 Copper, Inner 2 Copper, … | In1.Cu, In2.Cu, … |
| Top Silkscreen, Bottom Silkscreen | F.SilkS, B.SilkS |
| Top Solder Mask, Bottom Solder Mask | F.Mask, B.Mask |
| Top Solder Paste, Bottom Solder Paste | F.Paste, B.Paste |
| Top Adhesive, Bottom Adhesive | F.Adhes, B.Adhes |
| Top Courtyard, Bottom Courtyard | F.CrtYd, B.CrtYd |
| Top Fabrication, Bottom Fabrication | F.Fab, B.Fab |
| Drawings, Comments | Dwgs.User (User.Drawings), Cmts.User |
| Engineering Changes 1, Engineering Changes 2 | Eco1.User, Eco2.User |
| Board Outline | Edge.Cuts |
| Margin | Margin |

### The side panel

The panel beside the board has four tabs.

**Board** is the board's state and what to do with it:

- the board's file, or *Open in KiCad: changes go both ways as you make them* while the live link is up;
- whether the schematic and the board agree, and how many connections are still to route;
- the board's size and its corners' radius (see [The outline](#the-outline-graphics-and-dimensions)) and its
  **Copper layers** (see [Board setup](#board-setup));
- *Deleted on the board* and *To look at*, when there is something;
- **Design**: Edit in KiCad, Check Design Rules, Board House Limits;
- **Fabrication**: Fabrication Files, Panelize…;
- **Assembly**: Parts, Stock and Prices…, Hand Assembly;
- what the design rules check found (see [Checks](#checks));
- **Parts**: the board's footprints by reference, each with its value and footprint; click one to select it on
  the board and in the schematic. A footprint the schematic does not have is marked *board only*, a part not
  fitted *not fitted*;
- **Net classes** and **Board setup** (see [Board setup](#board-setup)), and *Notes* and *Changes*.

**Layers** lists the copper layers and then the others, each with its colour, its name and an eye that shows or
hides it. Click a layer's name to make it the layer worked on; a copper layer is then the routing tools' layer
too.

**Objects** lists what is drawn (tracks, vias, pads, zones, footprints on top and underneath, values, references,
unrouted connections, rule warnings and errors, and so on), each with an eye, and a slider for how opaque it is
where that can be set.

**Nets** lists the board's nets and its net classes, each with a colour swatch and an eye:

- Click a swatch to give a net or a net class a colour of its own. **Net Colors** chooses where those colours are
  shown: on all their copper (*All*), on their unrouted connections only (*Unrouted*), or nowhere (*Off*).
- The eye shows or hides a net's (or a class's nets') unrouted connections. Right-click for **Show All Nets**,
  **Hide All Other Nets**, **Highlight** and **Clear Net Color**.

Under the Layers, Objects and Nets tabs are three more controls:

- **Other Layers** shows the layers other than the one worked on as they are (*Normal*), dimmed (*Dim*) or hidden
  (*Hide*); **H** dims them, or shows them as they are again. What is hidden cannot be picked with the pointer
  either.
- **Show Layers** applies one of KiCad's sets of layers at once: all, the copper, one side's (the bottom's seen
  from underneath), a side's assembly view.
- The highlighter highlights a net: click something to highlight its net and darken the rest, click it again or
  click nothing to stop. **`** highlights the net under the pointer with any tool, and **~** clears it. While
  KiCad has the board open, the net is highlighted there too.

What is shown is kept for each board in its project's local settings (the `.kicad_prl`), where KiCad keeps the
same settings, so KiCad's PCB editor and JSpice share them. The nets' colours are kept in the KiCad project.

### The net inspector

The list button above the board opens the net inspector under it: the board's nets, each with its net class, its
length, its vias and their length, its track length, its length to the dies, its pads, and its length of track on
each copper layer, worked out as KiCad's Net Inspector works them out and again as the board changes.

- **Filter** shows the nets whose name or net class holds what you type.
- **Group by net class** groups them; the button beside it has *Show nets without pads* and groups of your own
  (a part of the nets' names, a pattern with `*` and `?`, or a regular expression between slashes).
- Click a column's title to sort by it.
- Click a net to highlight it and zoom the board to it. Right-click it to show or hide its unrouted connections.

![The net inspector under the board](images/pcb-net-inspector-light.png)

### The 3D view

The cube button above the board opens the board in 3D, in a window of its own: the board built as KiCad's 3D
viewer builds it, with its copper, solder mask, silkscreen, paste and plated holes, and its footprints' 3D models.

- Drag to turn the board; drag with the right button or with ⌥ held (or two fingers on a trackpad) to move it;
  scroll or pinch to zoom. **Top** and **Bottom** look at it from above and from below.
- The checkboxes show or hide the **Board**, **Copper**, **Solder Mask**, **Silkscreen**, **Paste** and
  **Models**.
- Footprints' models are found where KiCad finds them. VRML models are read by JSpice; STEP and IGES models are
  made into triangles by `kicad-cli` where KiCad is installed. The line under the board says how many models are
  shown and why any are not.

![The blinker's board in the 3D view, here without its footprints' models](images/3d-view-light.png)

### The tools

The five tools of every day are a click away; the others are in the **More tools** menu beside them, which then
shows the one chosen. **Esc** drops what is under way, and otherwise goes back to **Select**.

| Tool | Key | What it does |
| --- | --- | --- |
| **Select** | | Selects, moves and drags parts, tracks, vias, zones, texts and graphics |
| **Route** | X | Routes a track |
| **Add Via** | ⇧V | Places a via on its own |
| **Draw Zone** | Z | Draws a copper zone or a rule area |
| **Add Text** | | Places text on the silkscreen, copper or a drawing layer |
| **Route Differential Pair** | 6 | Routes two nets of a pair together |
| **Tune Length** | 7, 8, 9 | Tunes a track's length, a pair's length or a pair's skew with meanders |
| **Place Footprint** | A | Places a footprint of KiCad's libraries on the board alone |
| **Draw Graphics** | ⌃⇧L, ⌃⇧A, ⌃⇧C, ⌃⇧P | Draws lines, arcs, circles and polygons (and rectangles) on any layer |
| **Draw Dimensions** | ⌃⇧H | Draws dimensions |
| **Measure** | ⌃⇧M | Measures between two points; it changes nothing |

Beside the tools:

- The **layer** picker is the active copper layer, where tracks are routed and zones drawn. **Page Up** and
  **Page Down** step it.
- The **wand** routes every connection still to route in one go (see
  [Routing what is left](#routing-what-is-left)).
- The **board menu** (the dashed squares beside the wand) holds what is done to the whole board: **Fill Zones**,
  **Ground Pour**, **Teardrops…**, **Remove Teardrops**, **Update All Tuning Patterns**, **Fit Outline to
  Parts** and **Mounting Holes**.
- The bar's arrows undo and redo what was done here.

In the options row, with the tools that use them:

- **Line mode**: lines, polygons, zones and dimensions drawn, and points and footprints dragged, at any angle
  (*Any Angle*), held to horizontal or vertical (*90°*), or to *45°*. ⌃ lets them go free, and off the grid.
- **Magnetic**: what the pointer snaps to, as KiCad's Magnetic Points preferences: pads and tracks (never, when
  creating tracks, or always), graphics, and the items of every layer or only the one worked on. ⇧ snaps to
  nothing.

### Selecting and moving

The **Select** tool selects by a click (⇧ or ⌘ for more) or by a box, and moves by a drag.

**Parts.** Clicking a part selects it on the board and in the schematic.

- Drag a part and the tracks on its pads come with it, as KiCad's router drags a footprint, because it is KiCad's
  (checked against its compiled router move by move): the tracks between its own pads move whole, those out to
  the rest of the board follow its pads on the 45° lines.
- A part that would come too near something stays put unless ⌘ is held as it is let go.
- ⌥ moves it without its tracks.
- **R** rotates the parts selected, **F** turns them over to the other side.

**Tracks and vias.** Click one to select it (⇧ for more, **I** for all of their nets'), and **⌫** deletes what is
selected. The tracks and vias selected take another **Width** or **Via Size** from the menus beside the tools, as
KiCad's Edit Track & Via Properties sets them. Dragging them is described under
[Dragging tracks and vias](#dragging-tracks-and-vias).

**A box.** Drag from where there is nothing to drag and a box selects as KiCad's does, because it is KiCad's
(checked against KiCad's own on thousands of boxes):

- drawn left to right it takes the tracks, vias and parts wholly in it;
- drawn right to left (dashed) it takes those it touches;
- ⇧ adds to the selection, ⌘ toggles, and ⌘⇧ takes away.

**Texts, graphics and zones** are selected by a click too: a text can be dragged, turned with **R** and deleted
with **⌫**; a graphic selected alone shows its points to drag; a zone shows handles on its corners and edges
(see [Zones, pours and teardrops](#zones-pours-and-teardrops)).

**Locks.** **Toggle Lock** (**L**) locks the items selected, or unlocks them where all are locked. A locked item
is not moved, dragged or deleted, unless **Override Locks** is ticked in the routing tools' **Routing Options**.

### Properties

**E** opens the properties of what is selected or under the pointer, as KiCad's Properties does; **Properties…**
beside the tools does the same for the footprint or zone selected.

- **Footprint Properties** (a footprint selected): its fields (each one's name, text, whether it is shown, its
  layer, and its text's size, pen, place and angle; **Add Field** adds one), its position, orientation and side,
  its lock, its component type, and whether it is in the schematic, in the position files and the bill of
  materials, and populated. A second page holds its own clearances, margins and zone connection in place of the
  board's rules'.
- **Pad Properties** (E over a pad): its type, number, net, shape, size, orientation, hole, offset, the copper and
  technical layers it is on and its fabrication property. A second page holds its own clearances, margins and
  thermal reliefs.
- **Zone Properties** (a zone or rule area selected): its name, net, priority, layers and lock; its clearance,
  minimum width, pad connections and thermal reliefs; a solid or hatched fill; island removal and corner
  smoothing; for a rule area, what it keeps out; and how its outline is displayed.

Each sheet sets its properties as one change, checked first as KiCad's dialog checks them, and the board's zones
are filled again.

### Copy, paste, arrays and alignment

- **Edit ▸ Copy**, **Cut** and **Paste** (⌘C, ⌘X, ⌘V) work on the board's items. What is copied is KiCad's own
  clipboard text, so KiCad's editor pastes what JSpice copied and JSpice pastes what KiCad copied. A paste goes
  where the pointer is, its nets matched by name. Any other text on the clipboard is pasted as a text of the
  board.
- **Edit ▸ Duplicate** (⌘D) copies the items selected and places the copies at the pointer.
- **Edit ▸ Paste Special…** (⇧⌘V) asks first, as KiCad's dialog does: keep the parts' references, give them new
  ones or take them off, and keep the nets or take the items off them.
- **Edit ▸ Create Array…** makes a grid or a circle of the items selected, as KiCad's Create Array does: counts,
  spacings, offsets and a stagger for a grid; the centre, the count, the angle (or a full circle) and the
  direction for a circle, with the items turned or not. The items are copied into the array or themselves
  arranged in it, and the copies keep their references or get new ones.
- **Edit ▸ Align and Distribute** aligns the items selected to the top, bottom, left, right or a centre, or
  distributes them evenly by their centres or with even gaps.

### The footprint editor

With one footprint selected, **Edit Footprint…** opens it in the footprint editor, which works as KiCad's
Footprint Editor does. **Footprints ▸ Footprint Editor…** opens the editor empty, to search KiCad's libraries
for a footprint to open.

- **Tools**: select and drag items; place pads (from the last pad placed, numbered on); draw lines, rectangles
  and circles on the layer chosen; place texts; and renumber pads by clicking them in order, from a prefix and a
  starting number you give.
- The selection can be rotated, duplicated and deleted, with undo and redo.
- The side panel sets the footprint's name, description, keywords, reference and value, and the properties of
  the pad selected (number, type, shape, size and hole).
- **Check Footprint** checks it as KiCad's footprint checker does: courtyards, attributes, pads, shorting pads,
  net ties, and silkscreen clipped by the mask.
- **Save**: a board's footprint goes back onto the board (**Update Footprint on Board**); a library's is saved
  into its library as KiCad writes it; **Save As** saves a copy into the library chosen under the name given.

**Footprints ▸ Update All from Library** (or **Update Selected from Library**) updates the board's footprints from
their libraries, as KiCad's Update Footprints from Library does, keeping their texts, attributes and nets.

### The outline, graphics and dimensions

**The outline.**

- **Fit Outline to Parts** (in the board menu) draws the board's edge round the parts again once they are moved.
- The board's width, height and corners' radius can be typed in on the Board tab, where its outline is one
  rectangle (as a new board's is); its outline is drawn again, rounded as KiCad rounds a rectangle's corners.
- Anything drawn on the **Board Outline** layer with the Draw Graphics tool is the board's edge.

**Graphics.** The **Draw Graphics** tool draws lines (chains of them), arcs, rectangles, circles and polygons on
any layer, with the layer's pen (**W** and **⇧W** make it wider and narrower), each as one change. **⌫** takes
the last point back and **Esc** drops what is being drawn. With the Select tool, a graphic selected alone shows
its points, each dragged as KiCad's point editor drags it; **Add Corner** (or **Split**, for a line or an arc) and
**Remove Corner** appear beside the tools.

**Dimensions.** The **Draw Dimensions** tool draws aligned, orthogonal, center, radial and leader dimensions, in
the board's dimension settings; a leader takes the words typed in beside the tool.

**Measure.** Click two points for the distance between them, its x and y and its angle; ⇧ holds it to 45°.

The pointer goes where KiCad's grid helper puts it: to the magnetic points of the items near it, to snap lines,
to the extensions of what it rests on, or to the grid.

### Text

The **Add Text** tool places the words typed in beside it where you click, on the silkscreen (mirrored
underneath), copper or a drawing layer, as KiCad's Add Text does, in the board's text style for the layer (its
KiCad project's). The board's texts are drawn in KiCad's own stroke font. The select tool drags a text, **R**
turns it, **⌫** deletes it.

### Footprints and mounting holes on the board alone

- The **Place Footprint** tool (**A**) looks for footprints of KiCad's libraries by the words typed in (R_0805,
  TestPoint, Logo, Fiducial) and places the one chosen where you click, as KiCad's Place Footprint does: a part
  of the board alone, which the schematic's updates leave be.
- **Mounting Holes** (in the board menu) puts KiCad's M2, M2.5, M3 or M4 holes in the board's corners. They are
  parts of the board alone, which the schematic's updates leave be; a corner with copper in the way is left
  without.

### Zones, pours and teardrops

**Drawing a zone.** The **Draw Zone** tool (**Z**) draws a zone corner by corner on the layer chosen
(double-click the last; ⌫ takes a corner back), as KiCad's Add Filled Zone and Add Rule Area draw them:

- a **Copper Zone** of a net (by default the board's ground), filled as KiCad fills it; or
- a **Rule Area** keeping tracks, vias, pads, pours or footprints out, which the router, the pours and the
  board's check then keep out of it.

**Editing a zone.** Click a zone with the Select tool, where nothing else is under the pointer, and it shows a
handle on each corner and on each edge's middle. Drag a handle to move the corner or the edge, or drag from
inside the zone to move it whole; **F1** (or Insert) adds a corner at the pointer; **⌫** takes away the corner
under the pointer, or else the zone.

**Ground pours.** **Ground Pour**, in the board menu, pours ground copper over the board, **On the Bottom**,
**On the Top**, **On Both Sides** or (on a board with more than two layers) **On Every Layer**, filled round
everything else as KiCad fills it, keeping its clearances and joining the ground pads by thermal reliefs.
**Remove Pours** takes them away.

**Fills.** Each change made here fills the zones again as it is made, so the pours, the router and the board's
check always go by the copper as it now is. **B** (or **Fill Zones**) fills them again whenever wanted, as in
KiCad. They are filled:

- by KiCad, while its editor has the board open;
- otherwise by JSpice's own port of KiCad's zone filler, checked against KiCad's on thousands of random boards;
- with KiCad's command line for the few things it does not fill yet, such as a board's own design rules file.

**Stitching.** **Stitch Ground Pours** ties the top's and the bottom's ground together with a via every 5 mm
wherever both are filled and the router finds room (clear of everything else by the board's rules).

**Teardrops.** **Teardrops…** makes the board's teardrops as KiCad's teardrop manager makes them, because it is
KiCad's (checked against KiCad's own, point for point, on hundreds of boards): on vias, plated and surface pads
and track ends, as long and wide as asked, curved or straight, narrowed to keep clear of other nets. The pours are
filled again round them, and the settings are kept in the KiCad project as its Set Teardrops dialog keeps them.
**Remove Teardrops** takes them all away.

## Routing

The **Route** tool (**X**) routes tracks as KiCad's interactive router does, because it is KiCad's router: its
walkaround and shove routers, brought over from KiCad 10's C++ to Swift and checked against KiCad's own compiled
code, route for route. There is no autorouter: tracks are routed one at a time, by you or by the
[wand](#routing-what-is-left).

### A track

1. Click a pad (or a track's end).
2. Move the pointer: the track walks round what is in the way at the clearances of the board's net classes and
   design rules (the KiCad project's), in 45° lines. A dashed line shows where the net goes next.
3. Click to fix the track so far.
4. Double-click to finish it.

| Key | While routing |
| --- | --- |
| **V** | Places a via and carries on on the other side (or choose another layer) |
| **/** | Flips the corner |
| **⌫** | Takes back the last fixed part |
| **Esc** | Stops, keeping what is fixed |
| **End** | Routes on to the nearest pad of the net |
| **W** | Steps the width (or choose one; by default the net class's) |

### Widths

The width menu beside the tool sets the width of new tracks and the size of their vias: **Net Class Values** (the
default), one of the project's [pre-defined sizes](#pre-defined-sizes), as KiCad's track width menu offers them, or
a width from the list.

### Walk around or shove, and corners

The **Routing Options** menu beside the width holds the router's settings:

- **Walk Around** or **Shove**. With **Shove**, new tracks push other nets' tracks and vias aside instead of
  walking round them (shown where they go as you move; pads and holes stay put), as KiCad's shove mode does.
- **Corners**: the corners new tracks take, 45° or 90°, mitred or rounded into arcs, as KiCad's track corner
  mode.
- **Override Locks**.

A board's arc tracks are taken as KiCad's router takes them: routed from and to, walked round and dragged (an arc
dragged by its middle bends, tangent to the tracks either side), and written back as arcs.

### Vias

While routing, **V** places a via and carries on on the other side.

The **Add Via** tool (**⇧V**) places a via on its own as KiCad's Add Vias does, because it is KiCad's:

- snapped onto the track, pad or drawing under the pointer;
- of the net of what it is put on, or of the zone whose fill it is in, asking which where several meet;
- refused where the board's rules keep it off other nets' copper or holes or out of a rule area;
- splitting the track it is put on.

It takes the pre-defined via size chosen in the routing tool's width menu.

### Differential pairs

The **Route Differential Pair** tool (**6**) routes a pair of nets KiCad takes for one (named like USB_P and
USB_N, or D+ and D-) as KiCad's does: both tracks together at the net class's diff pair width and gap, from the
pad clicked and its partner. **V** takes both through vias.

### Length tuning

The **Tune Length** tool tunes a track's length (**7**), a differential pair's (**8**) or the skew between a
pair's two lines (**9**) with meanders, as KiCad's length tuner does, because it is KiCad's (brought over and
checked against its compiled code, step by step).

1. Type the length (or skew) to reach in beside the tool.
2. Click the track and move along it: the meanders fill the stretch to reach the length (or skew), within
   0.1 mm. They are outlined green once they reach it, orange while short, red when long.
3. **1** and **2** widen and narrow their spacing; **3** and **4** raise and lower their amplitude.
4. A click keeps them as one change; **Esc** drops them.

What is tuned stays a **tuning pattern** in the board, kept as KiCad keeps one (its meanders, the line they were
placed over, its settings and what it came to), because it is KiCad's (its tuning patterns brought over and
checked against KiCad's own editor, its tools used with the pointer as a user uses them): KiCad reads JSpice's
patterns and JSpice KiCad's, and either can tune them again.

- Click one of a pattern's tracks with the select tool and the pattern is selected, its target and amplitude
  beside the tools. A new target tunes it again, as KiCad's properties do.
- **⌫** (or **Delete Pattern**) deletes it, and its line runs straight again.
- With the tune tool, clicking one of its tracks drags its end, as KiCad's point editor does.
- **Update All Tuning Patterns** (in the board menu) tunes every pattern again, as KiCad's Edit menu does.

### Dragging tracks and vias

With the Select tool, drag a track or a via and KiCad's dragger (brought over as the router was, and checked the
same way) moves it, its neighbours following on the 45° lines (a track's end drags its corner), walking round what
is in the way or shoving it aside as the router's choice is.

- **D** drags the one under the pointer until a click, **G** at any angle, **Esc** drops it.
- Drag one of several tracks selected and they are all dragged together, as KiCad's multi-track drag does (its
  MULTI_DRAGGER, brought over and checked the same way).

### Routing what is left

- With the Select tool, click a connection still to route (its line of the ratsnest lights up under the pointer)
  and the router routes it there and then.
- The wand routes every connection still to route in one go, one connection at a time as you would:
  **Route All Connections**, or **Route All but Ground (for a Pour)**. It is one change, which undo takes back.

### Where the changes go

While KiCad has the board open, each change goes into its editor as one change KiCad's Undo also takes back
(pours by the board's file); otherwise into the board's file.

## Board setup

### Copper layers

**Copper layers**, on the Board tab, sets the board's copper layers (2 to 32) as KiCad's Board Setup sets them,
because it is KiCad's (checked against KiCad's own dialog, driven step by step):

- the stackup is brought to the new layers as its Physical Stackup page brings it (the board as thick as its
  stackup made it, the dielectrics shared out as 0.1 mm prepregs and cores);
- the tracks, vias, drawings and texts on the layers taken away are deleted, and zones taken off them, once you
  say so.

### Net classes

The **Net classes** on the Board tab set each class's track width, gap, via and drill, and the nets it takes
(names, or patterns such as `+*V`, separated by commas): the router routes with them at once, and the board's
KiCad project keeps them. While KiCad has the board open they are KiCad's to change, in its Board Setup.

### Width for impedance

**Width for Impedance…** under a class works out its track width for a target impedance on a layer (or a
differential pair's width at a gap, or its gap at a width) as KiCad's Board Setup works it out for a tuning
profile, because it is KiCad's: KiCad's transmission line calculations (a microstrip on an outer layer, a
stripline on an inner one, coupled lines for a pair; its PCB Calculator's coplanar waveguides came with them),
brought over and checked against KiCad's own compiled code to the last bit of every number.

The dielectric's height, εr and loss tangent and the copper's thickness are read from the board's own stackup
between the layer and its reference planes. Applied, the result is the class's track width, or its differential
pair width and gap.

### Pre-defined sizes

**Board setup**, on the Board tab, keeps the project's pre-defined track widths and via sizes (KiCad's Pre-defined
Sizes): **Add Track Width** and **Add Via Size** add one, the minus beside one takes it out. The routing tool's
width menu offers them as KiCad's does, and the via tool then takes the via size chosen.

### Physical stackup

**Physical Stackup…**, under Board setup, edits the board's stackup as KiCad's Physical Stackup page does: a row
for each layer with its thickness (a dielectric's can be locked), its material from KiCad's lists or typed in,
its εr and loss tangent, and its colour; a dielectric's type and sublayers; and the board's thickness as the
layers add up. With it are the Board Finish page's settings: the copper finish, impedance control, edge card
connectors and a plated board edge. The board's thickness, and the via heights that length tuning counts,
follow.

### Custom rules

**Custom Rules…**, under Board setup, edits the board's rules file (its `.kicad_dru`, beside the project) as
KiCad's Custom Rules page does. **Check Rule Syntax** checks it as that page does and lists the errors, each
with its line; clicking one takes the editor there. **Save** saves it beside the project, and the board's
routing, checks and fills go by it from then on.

A board house's limits can be made the board's rules too: see
[Board House Limits](fabrication-and-assembly.md#board-house-limits).

## Checks

### As you edit

As you route, JSpice checks the board itself after each change and marks what it finds, on the board and under
*Design rules, as you edit* on the Board tab. These are KiCad's own checks, brought over from KiCad 10 and checked
against kicad-cli on thousands of random boards (the same violations, in KiCad's words):

- clearances and shorts;
- zones overlapping;
- track widths;
- holes and annular rings;
- the board's edges;
- keepout areas;
- footprints' courtyards;
- solder mask bridges;
- isolated copper, copper slivers and starved thermal reliefs;
- the silkscreen (over itself, the solder mask and the board's edges; its texts' height and thickness);
- dangling tracks and vias;
- connections still to make.

### Check Design Rules

**PCB ▸ Check Design Rules** (also on the Board tab) runs KiCad's full design rules check, with `kicad-cli`
(zones filled first), and marks what it finds on the board; the Board tab lists it under *Design rules check*.
Once the board changes, JSpice's own check takes over again.

### Check Schematic

**Circuit ▸ Check Schematic** runs KiCad's electrical rules check, brought over from KiCad 10 to run without
KiCad:

- pins left free;
- inputs and power inputs nothing drives;
- outputs wired together (KiCad's pin conflict matrix);
- no-connect flags on wired pins or on nothing;
- labels on nothing or on one pin;
- wires that end nowhere;
- nets given two names;
- sheet pins and hierarchical labels that do not match;
- units of a package left out;
- different footprints in one package;
- similar labels and the rest, with KiCad's severities.

Choose a violation and its parts are selected.

Checked against kicad-cli on 300 random schematics full of mistakes, 6322 of the 6338 violations KiCad reports are
the port's, check, severity and items, as are all 528 on the examples. KiCad's checks of its library tables, of
buses, text variables, net classes and simulation models are not ported, and the check says so rather than pass
them.

## Working with KiCad

### Edit in KiCad

**Edit in KiCad** on the Board tab, or **PCB ▸ Edit Board in KiCad** (⌥⌘K), opens the board in KiCad's PCB
editor, in its own window: place, route, pour zones, add mounting holes and logos there as in any KiCad project.
The PCB view follows the editor as you work: copper, pads, holes, silkscreen and the connections still to route,
from the top or underneath.

### The live link and KiCad's API

The live link goes through KiCad's API, which is off until it is turned on. JSpice offers to turn it on when you
first open the board in KiCad; or turn it on in KiCad's **Preferences ▸ Plugins ▸ Enable KiCad API**. If KiCad is
already running, turn it on there.

With the API on and the board open in KiCad:

- changes to the schematic go into KiCad's editor as you make them, and changes made in KiCad come back (see
  [Change either; the other follows](#change-either-the-other-follows));
- what you route or change in JSpice's PCB view goes into KiCad's editor too, each as one change KiCad's Undo
  takes back;
- the Board tab reads *Open in KiCad: changes go both ways as you make them*.

While KiCad has the project open, a few settings are KiCad's to keep until it closes the board: the net classes,
the pre-defined sizes, the nets' colours and a board house's limits are changed in KiCad, or here once the board
is closed there.

### Cross-probing

- Select a part in the schematic and KiCad selects its footprint; select footprints in KiCad and JSpice selects
  their parts.
- Select a wire and KiCad highlights its net.
- Clicking a part in the PCB view selects it in both.

### KiCad schematics

**File ▸ Export ▸ KiCad Schematic…** writes the circuit as a KiCad 10 schematic that KiCad opens as its own:

- the parts of its board netlist on KiCad's stock symbols (Device:R, Device:C, Device:LED…, where KiCad's
  libraries are installed and the symbol has the part's pads under the names JSpice gives them) or on box symbols
  made from their pads;
- an op-amp's or a chip's units each a unit;
- a part of KiCad's on its own symbol;
- a block part as a sheet of its own, its nets that leave it on hierarchical labels and sheet pins;
- each pin wired to a label named for its net;
- the title block (**Circuit ▸ Title Block…**, kept with the circuit).

The netlist KiCad exports from it is the board netlist: on the 94 example circuits, every one of their 1235 nets
is the board's in kicad-cli's netlist of the schematic, name for name and pad for pad, every part with its value
and footprint, and every file is byte for byte what KiCad saves when it has read it.

The parts are laid out anew on a grid, in the order they are drawn, and joined by their labels, not by the
circuit's own wires.

### Netlist and PDF

- **File ▸ Export ▸ KiCad Netlist…** writes the netlist alone, for KiCad's **File ▸ Import ▸ Netlist**.
- **File ▸ Export ▸ Schematic PDF…** has KiCad plot every sheet where it is installed, and prints the canvas's
  drawing with a title block where it is not.

## Files

The board is read and written as KiCad writes it, byte for byte, so a board JSpice has changed reads in KiCad as
if KiCad had saved it.

| File | What it is |
| --- | --- |
| `circuit.kicad_pcb` | The board |
| `circuit.kicad_pro` | Its KiCad project: net classes, pre-defined sizes, constraints, teardrop settings, nets' colours |
| `circuit.kicad_prl` | The project's local settings: what the view shows, the net inspector's settings |
| `circuit.kicad_dru` | The board's custom rules, where it has any |

### The example board

[`pcb`](pcb) holds the blinker example's board: made by JSpice from the example's schematic, autorouted with
[Freerouting](https://github.com/freerouting/freerouting) through KiCad's Specctra export, with a ground pour
underneath. (That is how this example file was made; JSpice itself has no autorouter.) KiCad's design rules check
finds no violations, nothing unconnected and no difference from the schematic; changing a resistor's value in
JSpice then changes just that on the routed board.

![The blinker example's board](pcb/blinker-3d.png)

## How it is built

The printed circuit board is in targets of its own. The code in them that comes from KiCad is listed, file by
file, in [`KICAD-NOTICE.md`](../KICAD-NOTICE.md): it is KiCad's authors' work as much as JSpice's, under the GNU
General Public License, version 3 or later. How each piece was checked against KiCad is recorded in
[`tools/kicad-reference`](../tools/kicad-reference/README.md).

**`Sources/KiCadKit`** (Foundation only, so it builds and is tested on Linux too) reads and writes KiCad's boards:

- S-expressions written back as KiCad's own formatter writes them (its *Prettify* ported character for character,
  so a board read and written comes back byte for byte);
- footprints placed, turned and flipped onto a board as KiCad places them from its libraries (checked against
  footprints KiCad itself placed, turned and flipped);
- KiCad's netlist updater (`BOARD_NETLIST_UPDATER`: footprints matched, added, exchanged, removed, their fields
  and pads' nets updated, and the nets carried along each track's copper as KiCad's connectivity does);
- the ratsnest, a new board from KiCad's own template, and KiCad's footprint library tables;
- `kicad-cli` for the design rules check and the fabrication files.

It reads KiCad's symbol libraries too:

- `Symbol.swift` reads them as KiCad's parser reads them: units and body styles, derived symbols, shapes, pins,
  fields.
- `SymbolFormat.swift` writes them as KiCad writes them: every one of the 223 stock libraries of KiCad 10.0.8,
  22911 symbols, read and written back is byte for byte the file KiCad itself saves.
- `SymbolGraphics.swift` draws a symbol's unit as KiCad draws it, checked against `kicad-cli`'s own drawing of
  each of the stock libraries' 28355 units and body styles.
- `SymbolLibrary.swift` finds a symbol among the twenty thousand without reading the libraries whole: one pass
  over each file for the symbols' names, keywords and descriptions, kept between runs.

And it holds KiCad's schematics:

- `Schematic.swift` writes a schematic's sheets as KiCad's writer does (random schematics with sheets under their
  roots, 306 files of 200 of them, come back byte for byte from `kicad-cli sch upgrade`).
- `SchematicConnectivity.swift` is KiCad's connection graph and the netlist it exports (on 300 random schematics,
  2995 of KiCad's 3017 nets name for name and node for node; the rest are nets KiCad names by the order of its
  memory).
- `SchematicERC.swift` is KiCad's electrical rules check on it.

**`Sources/KiCadRouter`** (Foundation only, as KiCadKit) is the board editor's engine: KiCad's geometry and
the polygon clipper it uses, its interactive router with its draggers and length tuner, the zone filler, the
design rules check and the rules file's language, teardrops, the stackup and the transmission line calculations,
the editing tools (graphics, dimensions, zones, properties, clipboard, arrays, alignment, locks, snapping), the
footprint editor, the net inspector, the 3D view's board, panels, and the plotters and writers of the fabrication
files.

**`Sources/KiCadLink`** speaks to KiCad's PCB editor while it runs, through KiCad's API: its protocol buffer
messages, generated from KiCad's own `.proto` files ([`tools/kicad-api`](../tools/kicad-api)), over the NNG
request socket KiCad listens on, spoken directly. The changes an update makes to the board go to the editor as one
commit, footprints made whole from their library definitions as the API takes them, and anything the API cannot
carry goes by the board's file, which KiCad then reads again.

In **`CircuitKit`**:

- `GenericPart.swift` is a part without a simulation model (a KiCad symbol in the schematic: where its pins' ends
  go on JSpice's grid, 2.54 mm to the grid unit wherever that holds them all and 1.27 mm where a symbol needs it,
  its units as one package, and its pads as KiCad's netlist has them).
- `PCB.swift` is the circuit as its board has it (the breadboard's parts on KiCad footprints, with KiCad's pad
  numbering and net names).
- `PCBSync.swift` is the forward and back annotation, with a record of what the board had when the two were last
  together, from which a difference is known to be the board's or the schematic's.
- `KiCadSchematicExport.swift` makes the circuit a KiCad schematic and `SchematicCheck.swift` checks it.
