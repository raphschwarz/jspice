# Breadboard, stripboard and perfboard

JSpice can show a circuit as you would build it by hand: on a solderless breadboard, on stripboard (Veroboard) or on
perfboard. This guide covers the three board views, how each layout is checked against the schematic, the side panel
with each part's holes and the bill of materials, and the printable sheet you can build from.

- [What the three views are for](#what-the-three-views-are-for)
- [Breadboard](#breadboard)
- [Stripboard](#stripboard)
- [Perfboard](#perfboard)
- [What is checked](#what-is-checked)
- [The side panel](#the-side-panel)
- [Printable sheets](#printable-sheets)

## What the three views are for

Each view lays the circuit in the window out on a real kind of board, tells you which hole every leg goes in, and
lists what to buy.

| View | Shortcut | The board | Use it to |
| --- | --- | --- | --- |
| **Breadboard** | ⌘2 | White solderless breadboards | Try the circuit out without soldering |
| **Stripboard** | ⌘3 | Veroboard: copper strips, cut where needed | Solder a permanent build on strips |
| **Perfboard** | ⌘4 | A pad round each hole and nothing joining them | Solder a permanent build, joining pads with wire |

Choose a view in the **View** menu, with its shortcut, or with the view buttons in the toolbar. ⌘1 goes back to the
schematic and ⌘5 shows the printed circuit board. All the shortcuts are in [shortcuts.md](shortcuts.md).

The layouts are worked out from the schematic, so there is nothing to draw: change the schematic and the boards
follow. For a board made by a board house rather than by hand, the next step is the printed circuit board:
see [pcb.md](pcb.md).

## Breadboard

The **Breadboard** view shows the circuit built on white solderless breadboards.

![The Fuzz Face example on a full-size breadboard, with the side panel beside it](images/breadboard-fuzz-light.png)

*The Fuzz Face example on a full-size breadboard. The side panel reports that the board matches the schematic, then
lists the supplies on the rails and each part's holes.*

### Board sizes

Choose the size of breadboard you have at the top of the view. The choice is remembered.

| Size | Points | Columns | Rails |
| --- | --- | --- | --- |
| Full size | 830 | 63 | Yes |
| Half size | 400 | 30 | Yes |
| Mini | 170 | 17 | No rails, so the supplies go on strips joined by jumpers |

The circuit is laid out on as many boards side by side as it needs. Their rails are joined, and the bill of
materials counts the boards.

### What the layout shows

- **Chips** straddle the channel, with every pin number from the datasheet. Op-amps, gates, inverters and switches
  are packed several to a package, and spare units are noted.
- **Transistors** have their legs in their real order, with the flat face towards you: EBC for a 2N3904, CBE for a
  BC547C, SGD for a 2N3819.
- **Electrolytic capacitors** have their + leg on the higher DC voltage, and a voltage rating from the operating
  point (or the capacitor's own rated voltage).
- **Supplies** are on the rails.
- **Jumpers** are coloured by net.
- **What is wired from off the board** is shown too.

Hover a hole to see its net.

## Stripboard

The **Stripboard** view lays the same circuit out on Veroboard.

![The Fuzz Face example on stripboard, with the side panel beside it](images/stripboard-fuzz-light.png)

*The Fuzz Face example on stripboard: the supplies on the top and bottom strips, and the cuts marked with a cross.
The side panel's notes say what to do to the board.*

The layout shows:

- the supplies on the top and bottom strips;
- parts standing across the strips;
- chips straddling a cut, with pin 1 top left;
- the holes where the strips must be cut;
- the wire links;
- pots and switches wired from the panel by their lugs.

Its bill of materials adds the board and chip sockets.

## Perfboard

The **Perfboard** view lays the circuit out on perfboard: a pad round each hole and nothing joining them.

- The parts stand where the stripboard puts them.
- Where stripboard would have a piece of strip joining two or more pins, the perfboard has a trail on the copper
  side: the pads joined along the row by tinned copper wire. The trails are drawn silver, seen through the board.
- There are no strips to cut.
- The wire links are the same as on stripboard, on the parts' side.

Its bill of materials gives the board's size and the wire's length.

## What is checked

Every layout is checked hole by hole against the schematic's nets.

- The **breadboard** is checked this way, and so is the **stripboard**.
- The **perfboard** is checked the same way, and a trail run over another net's pad counts as a short.

The result is the first thing in the side panel: **Matches the schematic** when every connection on the board agrees
with the schematic, or else a list of what the board would connect differently.

## The side panel

Each board view has a side panel beside the board. From top to bottom it has:

| Section | What it lists |
| --- | --- |
| The check | **Matches the schematic**, or the problems found (see [What is checked](#what-is-checked)). |
| **Supplies** | Where each supply is on the board: a breadboard's rails, or a stripboard's strips. |
| **Notes** | What to do to the board, such as cutting the strips of a stripboard. |
| **Parts** | Each part with the hole each of its pins goes in, and how the part is turned. |
| **Off the board** | What is wired from off the board, such as pots and switches on the panel, and where each wire goes. |
| **Bill of materials** | What to buy: how many of each part, and which parts of the schematic they are. |

The Supplies, Notes and Off the board sections appear only when there is something to list.

### Bill of materials

The bill of materials is for the board you are looking at:

- a breadboard's counts the boards;
- a stripboard's adds the board and chip sockets;
- a perfboard's gives the board's size and the wire's length.

**Copy CSV**, in the section's heading, copies it to the clipboard as comma-separated values with the columns
Quantity, Part and Designators.

## Printable sheets

Each board view's **Printable Sheet…** button saves the board as an SVG drawing at its true size: holes 2.54 mm
apart, with a ruler of ten holes to check the print's scale against.

The sheet has:

- every part in its holes, with its name;
- the strips and cuts, trails, links or jumpers;
- under the board, the parts with their holes, the bill of materials and the notes.

Printed at 100 %, a stripboard's or perfboard's sheet can be laid over the board itself.

The `board_sheet` tool of the MCP server saves the same sheet, for any of the boards, to a file or as its reply. See
[ai-control.md](ai-control.md).
