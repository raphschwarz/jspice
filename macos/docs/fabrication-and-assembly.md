# Fabrication and assembly

Once a board is laid out and routed (see [Printed circuit boards](pcb.md)), JSpice makes what is needed to have it
made and to build it. This guide covers the fabrication files, a board house's limits, panels, looking up the
parts' stock and prices, and assembling the board by hand.

Everything here is in the **PCB** menu and on the **Board** tab beside the board, under *Design*, *Fabrication*
and *Assembly*.

| Command | What it does |
| --- | --- |
| **PCB ▸ Fabrication Files** | Makes the Gerbers, drill files, drawings and assembly files for a board house |
| **PCB ▸ Board House Limits** | Holds a board house's manufacturing limits against the board's rules, and applies them |
| **PCB ▸ Panelize…** | Makes a panel of copies of the board |
| **PCB ▸ Parts, Stock and Prices…** | Looks the board's parts up at a supplier, with your own key |
| **PCB ▸ Hand Assembly** | Lists the parts in the order of soldering them and lights their places on the board |

## Fabrication files

**PCB ▸ Fabrication Files** makes everything a board house needs in a folder. Choose the board house, then where
to put the files; they go in a folder of their own there, named for the board and the house.

### What is made

- **Gerbers** for each layer and the **drill files** with their drill maps, zipped for upload.
- A **fabrication drawing**: the board's outline with the Drawings (`User.Drawings`), Top Fabrication (`F.Fab`)
  and Bottom Fabrication (`B.Fab`) layers, its holes marked, and the title block.
- **Assembly drawings** of the front, and of the back seen from below: the Fabrication layer's outlines and
  values, the silkscreen's references.
- The drawings as **PDF and SVG**.
- **Pick-and-place positions** and the **bill of materials** for assembly.
- A **STEP model** of the board for an enclosure, and a **picture** of it.

### For which board house

The files are named and formatted for the house chosen:

| Menu item | Files |
| --- | --- |
| **JLCPCB…** | Named and formatted for JLCPCB, with its BOM and CPL columns and each part's LCSC number for its assembly service |
| **PCBWay…** | Named and formatted for PCBWay |
| **OSH Park…** | Named and formatted for OSH Park |
| **Any board house (KiCad's names)…** | KiCad's own names and formats, which any board house takes |

A part's LCSC number is given in the inspector, under **Sourcing** (**LCSC part**), with its **MPN** and
**Manufacturer**. A part marked not **Fitted** in the inspector keeps its place on the board but is left out of
the assembly files.

For JLCPCB, PCBWay and OSH Park the board is checked against the house's limits first (see
[Board House Limits](#board-house-limits)): what breaks them is listed before anything is made, with
**Show the Limits…**, **Make the Files Anyway** and **Cancel**.

When the files are made, JSpice says what it made and offers to show them in the Finder. For a named board house,
the zip is what you upload.

### With KiCad, or without

By default the files are made by KiCad's command line, `kicad-cli`, which also runs KiCad's design rules check;
what it finds is shown in the PCB view.

With **Use KiCad** turned off in that menu, JSpice writes the Gerbers and their job file, the Excellon drill files, the
position file, the drill maps and the drawings itself, with KiCad's own plotters (Gerber, SVG and PDF, its stroke
font set in the PDF as KiCad sets it) and writers brought over from KiCad 10. Only the STEP model and the picture
of the board need KiCad.

- These writers are checked against kicad-cli's files of the same boards, byte for byte but for the lines that
  say when a file was made.
- The zones are filled first by JSpice's port of KiCad's filler.
- The PDFs are checked as KiCad writes them with their streams uncompressed; JSpice's own deflate packs them
  otherwise.
- What a board has that these writers do not write as KiCad does is named when the files are made: texts in
  fonts other than KiCad's and knockout texts, a minimum solder mask web width, hatched fills, text boxes,
  tables, barcodes, padstacks, a drawing sheet of the project's own. Look at the files in a Gerber viewer before
  ordering.

These writers need no KiCad at all, and they are what makes the files where KiCad is not installed. In the app
that case does not arise from the PCB view, which asks for KiCad 10 or later before it shows a board (see
[JSpice and KiCad](pcb.md#jspice-and-kicad)); it arises for the `pcb_fabricate` tool of the MCP server running on
its own, which makes an existing board's files this way (see [AI control](ai-control.md)).

## Board House Limits

A board can pass its own design rules and still be refused by the board house. **PCB ▸ Board House Limits** holds
a house's manufacturing limits against the board's rules: JLCPCB's, PCBWay's or OSH Park's, for the service chosen
(2 layers or more, 1 oz or 2 oz copper, OSH Park's 2, 4 and 6 layer and flex services).

Each limit is read from the house's own capability pages (and, for PCBWay and OSH Park, the KiCad rules they
publish themselves), with its page and the day it was read beside it, none from memory.

### The sheet

- **Service** chooses the house's service.
- The table shows each limit, the board's own rule beside it, and how the two stand: the board's rule *asks
  less*, is *the same*, *asks more*, or (for a custom rule) is *not in the rules file*.
- What the house says that cannot be held as a rule is listed under *Not held as rules*.
- **Check the Board Against These Limits** runs JSpice's own design rules check of the board against the house's
  limits alone, whatever the board's own rules are, and says where the board breaks them.

### Apply

**Apply** makes the limits the board's rules the way KiCad holds such limits:

- the Board Setup's constraints in the board's KiCad project: minimum clearance, track width, annular ring, via
  diameter, hole, hole to hole, copper to hole and to edge, silkscreen text height and thickness;
- and, for what the constraints cannot say (a plated pad's ring, a slot's width, a non-plated hole, a hole's
  distance to a track), custom rules in a marked section of the board's rules file, replaced whole each time.

It only tightens what the board's rules already ask, unless told to loosen them too. The router, the checks and
the zone fills go by the limits from then on. While KiCad has the board open its constraints are KiCad's to keep:
close the board in KiCad and apply the limits here.

KiCad's own checks then go by them as JSpice's do. This is checked: KiCad reads the same constraints, and for each
limit but OSH Park's connection width and micro via sizes, kicad-cli's check and JSpice's both find what is two
microns on the wrong side of it and pass what is two microns on the right side.

## Panelize

**PCB ▸ Panelize…** makes a panel of the board for a board house or an assembly line.

### What a panel has

- **Rows and columns** of copies, every second one turned half round if asked, and a second board mixed in by
  rows, columns or a checkerboard.
- **Separation**: the copies held by tabs with mouse bites across a gap, or touching along V-cuts (a line across
  the panel on a layer of their own, with a note).
- **Rails** above and below, left and right or all round, carrying three fiducials (KiCad's own from its Fiducial
  library where it is installed) and unplated tooling holes.
- **Rounded corners** if asked.

Each copy is the board as KiCad's *Append Board* appends one (new ids, nets by their names, groups kept, a
footprint's link to its symbol kept), turned and moved by KiCad's own Rotate and Move, its references with a
suffix if asked. The copies' outlines and the rails make the panel's one outline, cut where the tabs join them.

### The sheet

The sheet asks for the rows, the columns, the separation, the spacing, the rails and their width. **More
Options** holds the rest: the tabs and mouse bites or the V-cut layer, the corner radius, the fiducials, the
tooling holes, which copies are turned half round, the reference suffix, and the second board. It draws the
panel's outline as you change it, and says what the panel has or why it cannot be made.

**Make Panel** writes the panel beside the board as `NAME panel.kicad_pcb` with its project and rules, and its
fabrication files are offered at once. The MCP tool is `pcb_panelize`.

### What is refused

A board whose outline KiCad does not take, V-cuts between boards of different sizes and copies of a board with a
dimension turned half round are refused.

### How it was checked

Checked against KiCad itself on 67 boards (the fixtures, the blinker and 26 freshly made random ones), by random
descriptions, twice over: 128 panels of 461 copies.

- Every one of the 22129 items of KiCad's own grid of the same copies (made with KiCad's append, Rotate and Move)
  is on the panel as KiCad writes it.
- pcbnew finds each copy's items at their places to the nanometre (a footprint at an odd angle in a copy turned
  half round within one, as KiCad reads its drawings back from the file).
- kicad-cli's DRC of each panel is the same as JSpice's own, and inside each copy its board's but for what a
  panel cannot have as its boards have it: a check KiCad stops at its limit of, collisions it meets in another
  order with other copies near, references made longer by their suffix, a board's copper past its edge meeting
  its neighbour's.
- KiCad's zone filler's fills are the same as JSpice's.
- The 1896 Gerber, drill and position files JSpice writes are the same as kicad-cli's, byte for byte.

A dimension's silkscreen is not yet checked by JSpice's own DRC, so a panel's rails meeting one is left out of
that comparison.

## Parts, stock and prices

**PCB ▸ Parts, Stock and Prices…** looks the board's bill of materials up at a supplier you choose, with your own
credentials, kept in your login keychain.

### Suppliers

| Supplier | Your credentials | What it gives |
| --- | --- | --- |
| **Octopart**, through Nexar's API | A Nexar app's client ID and secret | Offers from many distributors (Digi-Key, Mouser, LCSC, Farnell and others), in the currency you ask for |
| **Mouser**'s Search API | A Mouser account's key | Mouser's own stock and prices |

The sheet asks for the credentials when a supplier is first used, with a link to where you get them, and saves
them with **Save in Keychain**; **Change…** and **Forget** are beside them afterwards. **JSpice ▸ Settings**
lists the keys kept, each with **Forget**.

Nexar's free plan has a monthly limit of parts; Mouser's prices are in its account's currency.

### How a part is looked up

A part is looked up by its manufacturer's part number (the inspector's **MPN** and **Manufacturer**, the board's
MPN and Manufacturer fields, or those of a KiCad library symbol), or else by its LCSC number.

### What the sheet shows

Give the number of boards, the country and currency, and whether to take authorized sellers only, and click
**Look Up**.

For the number of boards you give, each line takes the offer that has enough in stock and costs least for the
quantity it must order (at least the seller's minimum, in its steps, at its price break), authorized sellers only
if you ask. The sheet shows:

- each line's references, quantity, value and part, with its seller, stock, order and price (each and total);
- the order's total;
- the lines short of stock.

**Export CSV…** writes them as CSV.

## Hand assembly

**PCB ▸ Hand Assembly** (or the side panel's button) lists the board's parts in lines of one value and footprint,
in the order they are usually soldered: resistors, capacitors and diodes first, then transistors and chips,
connectors and switches last, each kind's values from the least (100 Ω before 4.7 kΩ before 100 kΩ).

![Hand assembly of the blinker's board: the first line's two resistors, R1 and R2, lit on both sides of the board, with the list of values in the side panel](images/pcb-assembly-light.png)

### On the board

- The line chosen lights its places on the board, each boxed with its reference, and darkens the rest; those
  underneath are dashed.
- Both sides of the board are shown at once, side by side or one above the other, where the window has room for
  them at a size to work by; else the side most of the value goes on, or the **Top** or **Bottom** chosen above
  the board.
- Click a part on the board and its value is shown and every place that takes it lights up.

### Ticking off

- Tick each place off as it is soldered, or a whole line with **All Placed**, which goes on to the next.
- What is placed stays ticked for that board until **Start Over**.
- **Select on Board** selects the line's parts, to move or edit them together, and **Done** leaves hand
  assembly.

Parts not fitted, mounting holes and fiducials are left out.
