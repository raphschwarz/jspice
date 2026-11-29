# KiCad reference

The tools used to check JSpice's board router (`Sources/KiCadRouter`, ported from KiCad's) against KiCad's own code:
programs linked with KiCad 10.0.8's geometry library (`libs/kimath`), its polygon clipper (`thirdparty/clipper2`),
its PCB editor's router (`pcbnew/router`) and its transmission line calculations (`common/transline_calculations`,
`pcb_calculator/transline`), compiled from KiCad's sources as they are. They link KiCad's code, so they
are under KiCad's license, the GNU General Public License version 3 or later (see `../../KICAD-NOTICE.md`).

- `build.sh`: fetches the parts of KiCad's sources these need from KiCad's GitLab, compiles them (with a C++20
  compiler, wxWidgets 3.2, and Boost's and GLM's headers: on Ubuntu, `g++ libwxgtk3.2-dev libboost-dev libglm-dev`) and builds the
  programs. With no argument it writes the router tests' fixtures; with a number, sets of that many cases of each kind
  for `KICAD_GEOMETRY_REFERENCE`, `KICAD_CLIPPER_REFERENCE`, `KICAD_ARC_GEOMETRY_REFERENCE` and
  `KICAD_TRANSLINE_REFERENCE` (`KICAD_REFERENCE_ONLY=transline` builds `kicad-transline` alone, without compiling
  the router). It compiles KiCad's
  code with `NDEBUG`, as KiCad's release builds are compiled: KiCad's plain assertions are left out, as they are in
  the KiCad its users run, which goes on past one of them (the shove's, that a via it moves ends a line's first or
  last segment, which it need not when the line has arcs). Built from 10.0.8, it makes every fixture below that it
  and `scenes.py` make the same, byte for byte, as built from 10.0.7 (10.0.8 changed the router only where it asks
  the board what a zone joins, which `router.cpp`'s scenes have no board for, and `libs/kimath` not at all in what
  it answers).
- `geometry.cpp`: random cases, chosen to reach the corners (segments along the 45° directions or nearly, touching,
  overlapping, of no length; chains that share points; shapes close together), with KiCad's answers for them: vector
  lengths and resizing, `rescale`, segment distances, intersections and collisions, `DIRECTION_45` and the traces it
  starts, line chain simplification, splitting, intersections, inside tests and collisions, shape against shape
  collisions with their distances, and the router's hulls (`BuildHullForPrimitiveShape`) and where paths cross them
  (`HullIntersection`), and points triangulated as the ratsnest triangulates a net's anchors (`delaunator`: its
  triangles and half edges). `GeometryTests.swift` checks the port gives the same answers, to the nanometre.
  Also the line walkarounds (`LINE::Walkaround`) the router's walkaround mode is made of; arcs (`SHAPE_ARC`: their
  centres, angles, boxes, polylines, hulls, and collisions with every shape either way round, asked how close or
  not); pads' shapes as KiCad makes them polygons (rectangles with rounded or cut corners, trapezoids, circles,
  grown or shrunk, the error inside or outside); polygons cut into triangles as KiCad cuts zones and keepouts
  (`POLYGON_TRIANGULATION`: star-shaped, convex and rectilinear outlines, points crowded or in line, outlines with a
  hole fractured in, chains that cross themselves, where KiCad's own cutting subdivides, splits or fails); and polygon
  sets as KiCad's router cuts a keepout zone's outline (`SHAPE_POLY_SET::CacheTriangulation( false )`: outlines with
  holes in them, across them and over each other, holes touching the outline and each other, outlines that touch or
  cross themselves, points in line and repeated, spikes, waists of no width, several outlines and islands in holes,
  many points, points and holes crowded within its 50 nm, outlines like real keepouts', degenerate ones, on grids of a
  nanometre to ten millimetres; then a few found to need its second try, or to fail it), with what `Simplify` and
  `Fracture` make of each on the way and the fractured outlines split where they touch themselves (each case in a
  child process, as `clipper.cpp`'s). `kicad-geometry COUNT SEED` makes other random cases than `build.sh`'s.
  With `--arcs` (`kicad-geometry --arcs COUNT [SEED]`), chains of segments and arcs as the router keeps a track's
  path (`SHAPE_LINE_CHAIN` with its arcs: each built from points and arcs, arcs one after another sharing the point
  between them, some closed, some ending where they start), and what KiCad makes of each: which point is on which arc,
  the next shape, its length; the chain cut (`Slice`), spliced (`Remove`, `RemoveShape`, `Replace`, `Insert`,
  `Append`), split at a point, a point moved, turned round, simplified each way, its arcs made points, closed or
  opened; the nearest point; collisions with points, segments and shapes (other chains with arcs, arcs, pads'
  shapes) both ways round, asked how close or not; the traces `DIRECTION_45` starts in each corner mode, rounded
  ones too; paths with arcs walked round a hull (what the walk leaves of the path keeps its arcs); and a line's arc
  dragged (`LINE::DragArc`). Each case runs in a child process: one of KiCad's assertions might stop it (none has),
  and a closed chain's nearest end of an arc is not asked, as KiCad reads past its points there.
  `ArcGeometryTests.swift` checks the port keeps the same points, the same arcs (to their centres: an arc turned
  round keeps the centre it had) and the same note of which point is on which arc. The fixture,
  `kicad-arc-geometry.json`, is `kicad-geometry --arcs 25`.
- `router.cpp`: KiCad's interactive router itself (`PNS::ROUTER` with its line placer, diff pair placer, walkaround,
  shove, dragger, optimizer, meander placers) on a board given as JSON: pads, tracks, vias, an outline, simple clearance rules, and the routes to make
  on it, step by step as the router tool drives it (pointer moves, with the item under the pointer if one is given,
  vias, layer switches, clicks that fix part of a route, undo, posture flips; walking around obstacles, shoving them
  or marking them). It writes the head, tail and trace after each step, what each route fixed and what it put on the
  board, and why the router would not start a route it refused. For a scene that asks (`"removeItems": true`) it
  also writes what each route took off the board (a route that shoves a track replaces it), which the routes after
  it then no longer find there, and, after each step, the board as the router has it then (the branch it is routing
  on: what the shove has pushed where, and what has sprung back), when it has changed. `RouterTests.swift` routes
  the same boards with the port, with the same rules (`SceneRouting.swift`), and must get the same, point for point.
  Tracks can be arcs (`"kind": "arc"`, their start, mid and end: `syncArc`'s `PNS::ARC`), and a route can turn its
  corners in any of KiCad's corner modes (`"cornerMode"`: 0 mitred at 45°, KiCad's default, 1 rounded at 45°, 2
  mitred at 90°, 3 rounded at 90°); the lines it writes then carry their arcs (each one's start, mid, end and centre)
  and which point is on which (`"shapes"`), and what a route puts on and takes off can be arcs. Where KiCad's line
  placer reads an arc as a segment (`simplifyNewLine` takes what is at a joint it tidies for a `SEGMENT`, whatever it
  is), which is undefined, `patch.py` has it say so and `router.cpp` stops with exit status 3; `scenes.py` leaves
  such boards out. Valgrind finds nothing wrong in KiCad's router on scenes with arcs and rounded corners (47 of
  them, of every mode, real boards among them).
  An undo that would leave KiCad's shove holding a branch the undo deletes (its springback stack keeps branches of a
  fixed stage the undo kills) is where KiCad's behaviour is undefined, a use after free; `router.cpp` sees it coming
  and stops with exit status 3, and `scenes.py` leaves such boards out. (Valgrind finds one more slip in KiCad's
  shove, which changes nothing: a line's destructor asks a via already freed with its branch whether the line owns
  it.) A shove gives up after a second by the clock (`ROUTING_SETTINGS::ShoveTimeLimit`), which would make what it
  does depend on how fast the machine is; `router.cpp` and the tests set no time limit, and both stop on the
  iteration limit alone. A board can also be a real one as `board-scene.py` gives it (`"rules": {"board": true,
  ...}`): every item KiCad's router takes from a board (pads, drawings and texts on copper, outlines, keepout zones,
  which it cuts into triangles with KiCad's code as `syncZone` does, leaving out one it cannot cut, and writes with
  the first route, tracks, vias) with the clearances KiCad's rule resolver would give it
  (net classes, pads' and footprints' own clearances, the board's minimums, hole and edge clearances). One case in
  `kicad-board-routes.json` keeps what KiCad's router does on a board whose hole clearance is 0: it takes tracks
  along a mounting hole's very edge, which KiCad's DRC then finds touching the hole (`BoardRoutingTests` measures
  such contacts and fails only on a track that cuts in).
  A route can be a drag instead (`"drag": {"item": INDEX, "at": POINT, "freeAngle": true}`): KiCad's dragger
  (`PNS::DRAGGER`, started by `ROUTER::StartDragging` as the router tool's drag (D) and free angle drag (G) start it)
  drags the track's segment, or its corner where the point is within half the track's width of one of its ends (or the
  virtual via there, where the track's width changes, three tracks meet or a locked one ends), or the via with the
  tracks on it, walking round what is in its way, shoving it or marking it, through the route's pointer positions and
  clicks (a click with Ctrl held, `{"fix": POINT, "force": true}`, keeps a drag that collides, marking obstacles; one
  that is kept ends the drag). After each step it writes whether the move worked, what the dragger dragged
  (`DRAGGER::Traces`), whether it is marking obstacles (its first move failed) and whether what it drags is clear, and
  the board as the dragger has it, when it has changed; then what the drag kept put on the board and took off it. The
  router's settings for a drag: the whole dragged track optimized (`"optimizeEntire": true`), its segments not
  smoothed (`"smooth": false`), violations allowed marking obstacles (`"allowViolations": true`). A drag kept deletes
  the dragger's branches of the world (`NODE::Commit` lets go of them), and `router.cpp` asks the dragger nothing more
  then. Valgrind finds nothing wrong in KiCad's dragger on these scenes but the shove's slip above, when a drag that
  shoved a via is over and its shove deleted, which changes nothing.
  A route can be a footprint's drag (`"cdrag": {"items": [INDEX...], "at": POINT}`): the items the route names (a
  footprint's pads, then its keepout zones and drawings on copper, as `ROUTER_TOOL::InlineDrag` gathers them; all the
  router's items made of each, a zone's triangles on each of its layers) handed to `ROUTER::StartDragging`, which
  drags solids all of them with KiCad's `PNS::COMPONENT_DRAGGER`, from where the route says (the footprint's anchor,
  where the move warps the pointer to it, or the pointer), through the route's pointer positions and clicks as a drag
  goes. The dragger moves the solids by the pointer's offset, a track from one dragged pad to another (a line of them)
  whole with them, and the end of each line out of a dragged pad with its pad, as a line's corner is dragged; it walks
  round nothing and shoves nothing, and keeps a drag (a click) only where what it moved collides with nothing, unless
  forced (Ctrl) or violations allowed. After each step it writes what the drag dragged (`Traces`: the solids moved,
  where they are now, the tracks moved whole, the lines) and the board as the dragger has it, as a drag's; then what
  the drag kept put on the board and took off it, the footprint's items among them, each moved by the offset of its
  solid, as `PNS_KICAD_IFACE::Commit` moves the footprint, for the routes after it. A copy of a pad the drag makes
  takes its rules from its original's (KiCad's copy keeps its `BOARD_ITEM`; `patch.py` has a copy keep its original's
  serial number for this). The dragger also looks for tracks ending inside a pad's hull off its centre, to drag their
  ends with it, but asks whether such a track collides with the pad, which one of the pad's net never does where the
  user has no net-blind rules of their own: KiCad leaves them where they are, and so does the port. A drag that would
  move a track whole onto one of the same net the branch has already (two between the same two pads, or a footprint
  moved by the distance between two of its pads) has KiCad's branch refuse the copy and free it, which the dragger
  keeps among what it dragged and the router then asks what it collides with, a use after free: `router.cpp` sees it
  coming and stops with exit status 3, and `scenes.py` leaves such boards out. Valgrind finds nothing wrong in KiCad's
  dragger on these scenes (400 of them).
  A route can be several tracks dragged together (`"mdrag": {"items": [INDEX...], "at": POINT}`), as the router tool
  drags the tracks selected: the segments and arcs the route names, in its order, handed to `ROUTER::StartDragging`,
  which drags more than one with KiCad's `PNS::MULTI_DRAGGER`, from where the route says, through its pointer
  positions and clicks as a drag goes. KiCad's dragger (a demonstration, its comment says) takes the line of each, the
  one the pointer is on (or nearest it) the primary one, and drags their ends, where the pointer is at the end of one
  and every line's end is free, else their segments: the primary's to the pointer, each other line's as far off it as
  it was, those running its way, in the first of three postures that works; then walks round what is in the way
  (each line in turn, nearest first and then nearest last, the way that adds less kept), shoves it (the lines all
  heads of one shove) or marks it (each line cut short of those before it), as the route's mode says; a click keeps
  the drag only where the last move got there, or violations are allowed. After each step `router.cpp` writes what
  the dragger lists as dragged (the other lines, dragging their ends) and the board as it has it, as a drag's. Two of
  KiCad's ways the port keeps: the second walk's lines are given back to the lines the other way round, by their
  places in the walk; and a corner drag's line that comes to nothing is left out of what is kept, the primary too.
  Valgrind finds nothing wrong in KiCad's dragger on these scenes (400 of them) but the shove's slip above (in 2),
  the shove's destructor asking a via freed when a drag that shoved it was kept.
  A route can be a differential pair (`"diffPair": true`, the router tool's Route Differential Pair): KiCad's diff
  pair placer (`PNS::DIFF_PAIR_PLACER`, in the router's `PNS_MODE_ROUTE_DIFF_PAIR`) routes the pair from the pad, via
  or track end the route starts on and the nearest of the same kind of its coupled net's. Which nets are pairs goes
  by the names the scene gives them (`"netNames"`), as `BOARD::MatchDpSuffix` has it: a last P or N, + or - (digits
  and underscores after it aside), the net with the other the coupled one. The pair goes at its width and gap
  (`"dpWidth"`, `"dpGap"`, and `"dpViaGap"` for its vias' own), its vias' holes kept the rules' hole to hole and hole
  clearances apart (as `ImportSizes` takes them), and `"minClearance"` is the board's minimum clearance, a gap under
  which refuses the start; it goes through the route's pointer positions (the last with a pad, via or track end of the
  pair's nets under it, where the pair snaps to the pair there), vias, layer switches (which a pair makes only from its
  vias), posture flips, clicks (`"fixAll": false`: all of the pair but its last segments fixed) and undo (which a
  pair's placer has none of). After each step it writes the pair's two lines (`DIFF_PAIR_PLACER::Traces`), for each
  move whether the pair got there clear, and the board as the placer has it, when it has changed. A pair's placer
  commits each part as it is fixed, so what it takes off the board is gone for the rest of the route too: an item the
  route names after a fix took it off is nothing under the pointer, and what a fix takes off of what an earlier one
  of the same route put on was not put on after all. A fix with no move since the last one (whose node the placer let
  go of) has KiCad's placer add the pair to a node it has not got, a null pointer; `router.cpp` sees it coming and
  stops with exit status 3, and `scenes.py` leaves such boards out. Valgrind finds nothing wrong in KiCad's pair placer
  on these scenes but the shove's slip above (a pair's vias are the shove's heads' vias). Two of KiCad's ways a pair
  goes that are its own: walking round, a pair none of whose walks clears what is in its way is left with no path at
  all, and counts as clear (`tryWalkDp` takes its best walk, a pair with no path if there was none, whenever its best
  score is above 0, which it always is); and shoving, the vias a pair ends in are committed where they were made, not
  where the shove pushed them, off the pair's tracks. The port does both.
  A route can be a length tuning (`"tune": {"item": INDEX, "at": POINT, "layer": LAYER, "mode": MODE}`): KiCad's
  meander placers, in the router's `PNS_MODE_TUNE_SINGLE` (`"mode": "single"`, the default: `MEANDER_PLACER`, a
  track's length), `PNS_MODE_TUNE_DIFF_PAIR` (`"diffpair"`: `DP_MEANDER_PLACER`, a differential pair's, both its
  lines meandered together) or `PNS_MODE_TUNE_DIFF_PAIR_SKEW` (`"skew"`: `MEANDER_SKEW_PLACER`, one line of a pair
  tuned to a skew against the other), started on the track the route names, from where it says, as KiCad's tuning
  pattern starts one (`PCB_TUNING_PATTERN::Update`), and given the route's settings (`"meander"`: the target length,
  `"targetLength"`, and its `"targetMin"` and `"targetMax"`, else KiCad's default tolerance either side; or the target
  skew, `"targetSkew"`, `"skewMin"`, `"skewMax"`; the amplitudes, `"minAmplitude"` and `"maxAmplitude"`, the
  `"spacing"`, the `"step"` they change by, the `"cornerStyle"` (`"round"` or `"chamfer"`) and `"cornerRadius"` (a
  percentage of the spacing), `"singleSided"`, the `"initialSide"` (-1 left, 0 the pointer's, 1 right), and
  `"keepEndpoints"`, whether the tuned part keeps the points it is cut from the rest of the line at, as the pattern
  has it); then pointer positions (the end of the stretch to tune), the meanders' amplitude or spacing stepped
  (`{"amplitude": SIGN}`, `{"spacing": SIGN}`) and a click that keeps the tuning (`{"fix": POINT}`, forced to finish,
  as the pattern's EditFinish keeps it), the router stopped after, whether it was kept or not. It writes the path the
  tuning measures (`TunedPath`: its lines and vias, from pad to pad or as far as the net goes, through vias and pads
  in line, the longest way on from each end of the track's line) and the length it starts at, and after each step
  the tuned line (or the pair's two, `"p"` and `"n"`), the tuning's status (0 too short, 1 too long, 2 tuned) and
  length (`TuningLengthResult`: a skew tuning's skew), the settings as the placer has them then (a move can turn the
  side the meanders start on round, the steps change the amplitude and spacing), and the board as the placer has it,
  when it has changed; then what the tuning put on the board and took off it. The length is KiCad's
  `PNS_KICAD_IFACE_BASE::CalculateRoutedPathLength`, as `LENGTH_DELAY_CALCULATION::CalculateLength` works it out for
  the path with none of its optimisations asked for: the lines' lengths, and for each via between lines on two
  layers the board's thickness between them (`StackupHeight`; the scene's `"stackupHeights"`, by router layer). The
  router's items have no board items behind them, so what KiCad asks of a PAD or PCB_VIA of the path (its lines cut
  to the pads' and vias' copper, the pads' pad-to-die lengths, a via inferred in a pad) is not asked here, nor by the
  port of a scene's world; the port asks it of a board's (`BoardWorld`'s pads, `TuningPatternTests` checking it on
  real boards against KiCad's editor, below); and neither tunes in the time domain (delays, from a board's tuning
  profiles).
  KiCad's walk along the net gives up after half a second by the clock (`FollowBranchTimeoutMs`), which would make
  what it measures depend on how fast the machine is; `router.cpp` sets no limit, nor does the port. A pair's tuning
  fixed before any move has made it a node adds the pair to a null pointer; `router.cpp` sees it coming and stops
  with exit status 3, and `scenes.py` leaves such boards out.
- `board-scene.py`: what KiCad's router sees of a real board (`board-scene.py BOARD.kicad_pcb [OUT.json]`, through
  KiCad's `pcbnew` Python module): the items `PNS_KICAD_IFACE_BASE::SyncWorld` makes of it, in its order, with their
  shapes as KiCad's own `GetEffectiveShape` gives them, the board's rules as KiCad's design rules engine resolves
  them, and its nets. `BoardWorldTests.swift` reads the same board with `BoardWorld` and must find the same items,
  shapes and rules, to the nanometre: custom pads too, their anchors and pieces merged into one outline as KiCad
  merges them (a pad with a curve among its pieces aside: the port draws a convex outline round it, and says so);
  vias with their types (blind, buried, micro), which `router.cpp` gives KiCad's router's vias and writes with those
  a route puts on (a via shoved or dragged keeps its type, and the port writes it back into the board so); and the
  layers each pad and via is flashed on (`FlashLayer`, which KiCad's router asks of a pad's or via's board item,
  `IsFlashedOnLayer`), those of one kept only on the layers connected to it by the board's connectivity. (KiCad's
  router asks a via's copy, one the shove or a drag moved, the board via it keeps as its parent; `router.cpp` asks a
  copy itself, which is flashed on every layer it is on: the same for every via but one flashing only where
  connected, which no router scene has.)
- `boards.py`: random boards made by KiCad itself (`boards.py [--custom-pads] OUTDIR COUNT [SEED]`; on four layers,
  blind, buried and micro vias too, from random numbers of their own): footprints from KiCad's own
  libraries with every kind of pad, turned and flipped, on two or four layers; nets in net classes chosen by
  pattern, of different priorities; pads' and footprints' own clearances; tracks, vias, drawings on copper; outlines
  with rounded corners (arcs, or a rectangle's own corner radius) and round cut-outs; keepout zones of several shapes
  on some of the copper layers, some with holes, some in footprints, now and then one KiCad's router cannot cut into
  triangles (drawn from random numbers of their own, so that the rest of each board is what it was before they were
  added); on half of them copper zones (of a net or none, on one layer or a few, of different priorities and pad
  connections, also from random numbers of their own), filled by KiCad's zone filler. Each is saved with its project, and `board-scene.py` run on it. With `--custom-pads`, the footprints are
  drawn from all of KiCad's library footprints with a custom pad instead (some 600: pads of polygons, lines, arcs,
  circles and rings, rectangles, filled or outlined, of some width or none; keepout zones of their own, some with
  arcs, some on no copper layer).
  `Tests/KiCadRouterTests/Fixtures/boards` holds five (`random-2-43` and `random-2-51`, with keepout zones, as
  `boards.py` makes them now; the other three as it made them before it drew keepouts and rounded rectangles);
  `KICAD_BOARD_REFERENCE` names another folder of them. With `--pairs` (`boards.py --pairs OUTDIR COUNT [SEED]`),
  boards with differential pairs to route instead: a connector and a chip, two pairs of their pads (pins 1 and 2, 3
  and 4) of two pairs' nets, the pairs in a net class with a diff pair width and gap of its own or in the default
  class; resistors and tracks of other nets across the way. `Tests/KiCadRouterTests/Fixtures/pairboards` holds three
  (`boards.py --pairs ... 3 20261026`). With `--arcs`, arc tracks too, from random numbers of their own (so that the
  rest of each board is as it is without them): lines of segments and arcs, each arc tangent to the segments either
  side, out of pads of their net or from anywhere, some arcs one after another, now and then a locked one.
  `Tests/KiCadRouterTests/Fixtures/arcboards` holds three (`boards.py --arcs ... 3 20261103`). With
  `--unconnected-layers`, plated pads and vias kept only on the copper layers connected to them, from random numbers
  of their own (their unconnected layers removed, or all but their ends, a via's kept on its ends only), more vias,
  in the board's zones (of their nets mostly) and on its pads, copper zones on every board, and four layers on most,
  set before the zones are filled: KiCad's flashing of them (`PAD::FlashLayer`, `PCB_VIA::FlashLayer`), which asks
  the board's connectivity which tracks, vias and pads join each on each layer and the zone layer connections the
  filler left it. `Tests/KiCadRouterTests/Fixtures/flashing` holds four (`random-flashing-20261126-1`, `-17`, `-21` and
  `-22` of `boards.py --unconnected-layers ... 24 20261126`), with their `.drc` (`drc.py`), `.fills` and `.flashing`
  (`fills.py`), for `DRCTests`, `FillTests` and `BoardWorldTests`.
- `stackups.py`: boards of random stackups (`stackups.py OUTDIR COUNT [SEED]`: two to eight copper layers; a
  stackup of their own, copper and dielectrics of random thicknesses, dielectrics of up to three sublayers, now and
  then a thickness not given, or none, KiCad's default from the board's thickness and layers, now and then a solder
  mask layer left out; now and then a project that does not use heights for lengths), and the board's thickness
  between each two of their copper layers as KiCad's length calculation counts it for a via
  (`LENGTH_DELAY_CALCULATION::StackupHeight`), which a length tuning adds for each via on its path. KiCad's Python
  module does not reach the stackup, so the heights come from kicad-cli's DRC: a net for each pair of layers (a track
  on the one, a through via, a track on the other) and a rule that no net be longer than a micrometre, the DRC's length
  of each (to a tenth of a micrometre) less its tracks'. Each board is written with its project and BOARD.stackup
  (JSON: each pair of layers and the height between them). `StackupTests` checks the port's (`Stackup`, which
  `BoardWorld` gives the router's interface) against them; `Tests/KiCadRouterTests/Fixtures/stackups` holds
  `stackups.py ... 12 20261109`, and `KICAD_STACKUP_REFERENCE` names another folder of them. `stackups.py measure
  BOARD.kicad_pcb...` measures boards of its own whose stackups were changed elsewhere: each read and written again by
  KiCad (`pcbnew.LoadBoard`, `SaveBoard`: the stackup as KiCad reads it back), and its heights measured as above.
  `StackupEditTests` edits each board's stackup as Board Setup's Physical Stackup and Board Finish pages do
  (`BoardEditing.setStackup`, `BoardStackupEditing.swift`: thicknesses, sublayers, locks, materials from KiCad's lists
  or named, colours, the finish and the edge options, by random numbers of the board's own), and checks the port's
  stackup and thickness against KiCad's reading of them and its heights against KiCad's;
  `Tests/KiCadRouterTests/Fixtures/stackupedits` holds `stackups.py measure` of the port's edits of the 12 boards
  (written with `KICAD_STACKUP_EDIT_DUMP`).
- `boardsetup.py`: KiCad's Board Setup dialog, driven as a user drives it, for checking the port's
  `BoardEditing.setCopperLayerCount` (`BoardSetup.swift`, with `BoardStackup.swift`) and its pre-defined sizes against.
  Neither the dialog nor the board's stackup is reached by KiCad's Python module, so it runs KiCad's PCB editor itself
  under Xvfb (`xvfb-run pcbnew`, with an action plugin of its own in a folder of its own and a copy of the user's KiCad
  configuration): once the board is open, the plugin opens File ▸ Board Setup..., goes to its Physical Stackup page,
  picks a copper layer count there as a click on its choice does, presses OK (and OK on the warning of items on removed
  layers) and saves the board with File ▸ Save; each step a run of its own on the board the step before saved.
  `boardsetup.py dialog BOARD.kicad_pcb...` changes each board's count step by step (from two layers to 4, 6 and 2; from
  four to 6, 2 and 4; from six to 2, 8 and 4; from eight to 4 and 2) and writes `BOARD.setup` (JSON) beside it: for
  each step the board KiCad saved, summarized (its layer table, thickness and stackup, every item's layers, a via's
  type, a zone's fills and properties, a group's members, every pad's layers), whether KiCad warned of items on removed
  layers, and the stackup of kicad-cli's Gerber job file of it (whose writer brings the stackup to the board's layers
  first, and leaves the thicknesses out where it had to: so the job file says whether the stackup was up to date); and,
  where its project has pre-defined sizes, the project's lists before and after the dialog's Pre-defined Sizes page
  (opened, OK, saved). `boardsetup.py edge OUTDIR` writes a board of six layers with what removing layers reaches
  (blind, buried and micro vias, tracks and arcs on every layer, drawings, texts on inner layers, zones on several layers
  with fills and hatch positions, a rule area on every copper layer, groups, a footprint with a drawing on an inner
  layer), a stackup of its own (colours, a locked dielectric, sublayers, materials not given, a type neither core nor
  prepreg) and pre-defined sizes out of order, as KiCad saves it. `boardsetup.py check BOARD.kicad_pcb...` summarizes
  boards the same way, with their job files' stackup and the sizes KiCad's router takes for each pre-defined size as
  its track width menu picks them (JSON on standard output). `BoardSetupTests` makes KiCad's steps with the port on the
  boards of `Tests/KiCadRouterTests/Fixtures/boards`, `stackups` and `setup` (which holds `boardsetup.py edge`'s board),
  checks its boards against KiCad's, and, where KiCad is installed, has KiCad read the port's boards (`check`).
  `boardsetup.py rules BOARD.kicad_pcb` checks rules files on the dialog's Custom Rules page instead: each of its
  `RULE_CASES` (broken in each of the ways KiCad's rules parser, its expression compiler and its plausibility check
  report, and some whole) put in the page's editor and checked with its Check rule syntax button, one after another,
  and `BOARD.rules` (JSON) written beside the board: each case's text, its report as the page shows it, and its links'
  targets (`line:column`, where a click on one takes the editor). `RulesCheckTests` checks the port's
  (`DesignRulesCheck.check`, with `DesignRulesParser`'s reports) against them, message for message and link for link;
  `Tests/KiCadRouterTests/Fixtures/rulescheck` holds those of `Fixtures/boards`' random-2-43.
- `drc.py`: kicad-cli's design rules check of boards (`drc.py BOARD.kicad_pcb...`): its report of each, as the
  board is (its zones not refilled), errors and warnings, next to it as `BOARD.drc` (JSON, its date taken out).
  `DRCTests` checks the port's DRC (`BoardDRC`) against it: the same violations of the checks it makes, between the
  same items, in the same words. The boards of `Tests/KiCadRouterTests/Fixtures/boards` have theirs.
- `fabrication.py`: kicad-cli's fabrication files of boards (`fabrication.py BOARD.kicad_pcb...`), made with the
  options JSpice's fabrication package asks for: its Gerbers of the copper layers, solder mask, silkscreen, paste and
  the edge (`pcb export gerbers --subtract-soldermask --check-zones`, the zones filled first) with their job file, its
  Excellon drill files (`pcb export drill`, millimetres, decimal) and its position file (`pcb export pos`, CSV, both
  sides, without the parts not fitted), next to each board as `BOARD.fabrication` (JSON): KiCad's name for its build,
  whether the Gerbers have Protel extensions and the drill files are apart (one board in four, by its name, is made
  JLCPCB's way: Protel extensions and one drill file), and each file's name and text, the lines that say when it was
  made left out (a Gerber's `%TF.CreationDate` and `G04 Created by KiCad`, a drill file's `; DRILL file` and
  `; #@! TF.CreationDate`, the job file's `CreationDate`: the only lines that differ between two runs of kicad-cli
  on one board). It runs kicad-cli on a copy of the board, with its project and rules, so that nothing is left beside
  it. With them go its drawings for fabrication and assembly and its drill maps, made as the package asks for them:
  the fabrication drawing (`pcb export pdf --mode-multipage --layers Dwgs.User,F.Fab,B.Fab --common-layers
  Edge.Cuts,Cmts.User --include-border-title --no-property-popups`), the assembly drawings of each side as PDF and SVG
  (`--mode-single --layers F.Fab,F.SilkS,Edge.Cuts`, the back's of `B.Fab,B.SilkS,Edge.Cuts` with `--mirror`) and
  the drill maps as PDF and SVG (`pcb export drill --generate-map`), the PDFs' streams written uncompressed (with
  `DebugPDFWriter=1` in the `kicad_advanced` file of a KiCad configuration folder of the script's own,
  `KICAD_CONFIG_HOME`); each is kept as the SHA-256 of its bytes and their count, its date line left out (an SVG's
  `<title>SVG Image created as ... date ...`, a PDF's `/CreationDate (D:...)`: again the only lines that differ
  between two runs). `fabrication.py --drawings BOARD.kicad_pcb...` adds them to a board's `.fabrication`, its other
  files left as they are. `FabricationTests` checks the port's writers (`BoardFabrication`: `GerberPlotter`,
  `GerberJobFile`, `ExcellonWriter`, `PlaceFile`, on its own teardrops and zone fills) and plotters (`SVGPlotter`,
  `PDFPlotter`, the drill map) against it: the same files, byte for byte.
  `fabrication.py --boards DIR COUNT [SEED]` writes boards of what the other random boards do not have (blind, buried
  and micro vias between every pair of layers, vias tented on one side, oval holes turned, unplated holes with and
  without copper, pads of every shape with offsets and solder mask and paste margins of their own, their footprints'
  and the board's, pads' fabrication properties and pin functions, footprints on the back at odd angles, not fitted and
  left out of the position files, texts of every justification, mirrored, of several lines, bold and italic, on
  silkscreen and copper, tracks and drawings on copper with solder mask openings, rounded rectangles, curves, dashed
  and dotted lines, a dimension, a revision with characters a Gerber file reserves, a zone), each read and saved by
  KiCad, with their
  `.fabrication` files. `Tests/KiCadRouterTests/Fixtures/fabrication` holds `--boards ... 8 20261129`'s, and three
  of the other fixtures' boards with theirs: `teardrops`' random-74-25 (teardrops made again before the fill),
  `regressions`' edited-95-13 (a rules file, custom pads, a rectangle of no height) and `flashing`'s flashing.kicad_pcb
  (pads and vias kept only on the layers connected to them).
- `panels.py`: KiCad's own side of a panel the port made (`panels.py PLAN.json`; `PanelTests` writes the plan: the
  panel's file, the boards it is of, and for each copy which board, the angle and centre KiCad's Rotate turns it by,
  the vector its Move moves it by, nm, and its references' suffix). Through KiCad's `pcbnew` module: the same grid made
  by KiCad, the first board opened and each other copy appended into it by KiCad's own append
  (`PCB_IO_KICAD_SEXPR.LoadBoard` with a board to append to, what File ▸ Append Board reads a board with: new ids,
  nets by name, groups' members by their new ids), each copy's items turned and moved by KiCad's own Rotate and Move,
  saved as `PANEL.grid.kicad_pcb`; the port's panel and each board as KiCad reads and writes them again
  (`.resaved.kicad_pcb`); and `PANEL.panel` (JSON): for each copy, the board's items pcbnew does not find on the panel
  at their place (kind, layers, net, sizes and points to the nanometre, a zone's fills too; a footprint of a copy
  turned half round within a nanometre, as KiCad reads its drawings' and pads' points from the file, from the
  footprint's place and their own), the panel's items that
  are no copy's, and the panel's outline as KiCad makes a polygon of it (outlines, holes, area). `PanelTests` checks
  the port's panels (`Panel`) by it, and by `drc.py`, `fills.py` and `fabrication.py` of the panel and its boards.
- `placed.py`: boards' texts and footprints as KiCad reads them (`placed.py BOARD.kicad_pcb...`, JSON on standard
  output): each text's words, layer, place, angle, size, pen, bold, italic, kept upright, mirrored and
  justification, beside what KiCad's Add Text gives a new text on its layer by the board's project, and each
  footprint's reference, value, library id, place, angle, side, board-only attribute and pads' nets. `PlacingTests`
  runs it on boards the port's `BoardEditing.addText` and `addFootprint` placed texts and footprints on.
- `properties.py`: zones', footprints', pads' and other items' properties as KiCad reads, sets and writes them.
  `properties.py read BOARD.kicad_pcb...` (JSON on standard output): through KiCad's `pcbnew` module, each zone's and
  rule area's name, net, layers, priority, lock, clearance, minimum width, pad connection, thermal gap and spoke
  width, fill mode and hatch, island removal and its area, corner smoothing and radius, outline display, keepouts and
  placement, and its outline and holes; each footprint's place, angle, side, lock, attributes, clearance, zone
  connection, margins and fields (text, shown, place on the footprint, size, pen, italic, layer, angle, kept upright,
  knockout, mirrored) and pads (number, type, shape, place, angle, size, trapezoid, hole, offset, layers, rounding and
  chamfers, clearance, zone connection, thermal spokes and gap, margins, net, fabrication property); each track's,
  via's and drawing's lock; and each track's and via's net (which KiCad, reading a board, gives a track from the
  pads it joins). `properties.py resave IN OUT`: the board read and written again by KiCad. `properties.py apply
  PLAN.json`: the plan's changes made by KiCad's own code to each board it names, and the board saved: a zone's
  settings given by `ZONE_SETTINGS` (`operator<<` of the zone, the values set, `ExportSetting`, the net as
  `Edit_Zone_Params` sets it), its outline by `SHAPE_POLY_SET`'s `SetVertex`, `InsertVertex`, `RemoveVertex`,
  `RemoveContour` and `RemoveNullSegments` as the point editor changes it, and zones moved (`ZONE::Move`).
  `ZoneEditingTests` edits zones on boards with the port (corners and edges dragged, corners added and taken away,
  zones moved, their properties set as the dialogs set them), and checks that KiCad reads every property and outline
  back as set, that KiCad's code making the same changes writes the same zones, and that `fills.py` and `drc.py` of
  the edited boards are what the port's `ZoneFiller` and `BoardDRC` make of them; `PropertiesTests` sets footprints'
  and pads' properties and locks items, and checks KiCad reads them back as set, writes each footprint changed as the
  port wrote it (its drawings and pads in KiCad's own sorted order, a nanometre's turn of an item on a footprint
  turned off square aside), that the nets of the tracks, vias and copper drawings the port wrote (given them as each
  change was pushed, as `BOARD_COMMIT::Push` propagates them) are those KiCad reads them with (the nets its
  connectivity gives them as it reads the board), and that `drc.py` of the boards is what `BoardDRC` finds (a board
  with a plated pad kept only on the layers connected to it left out, which `BoardDRC` names as what it does not
  follow). With `--draw OUT.kicad_pcb`, the board both edit
  (`Tests/KiCadRouterTests/Fixtures/zoneedits/zones`, with its `.fills` and `.drc` for `FillTests` and `DRCTests`):
  on four copper layers, zones with holes, of several nets, layers, priorities, fill modes and smoothings, one
  locked, rule areas (one with a hole, one on two layers), footprints on both sides at 0, 90, 30 and 45 degrees with
  pads of every shape (rectangle, rounded, chamfered, oval, round, trapezoid, custom, plated and unplated holes,
  offsets), tracks and vias, some of them locked.
- `boxes.py`: what KiCad's box selection takes on boards (`boxes.py BOARD.kicad_pcb...`): rectangles drawn on each
  (a third anywhere, the others round an item's box with each side moved by up to 0.6 mm) and, through KiCad's
  `pcbnew` module, the tracks, arcs, vias and footprints whose `HitTest( BOX2I, aContained )` holds, wholly in each
  and touched by it, next to the board as `BOARD.boxes` (JSON). `BoxSelectionTests` checks the port's
  (`BoxSelection`, which the PCB view's box selection goes by) against them; the boards of
  `Tests/KiCadRouterTests/Fixtures/boards`, `arcboards`, `courtyards` and `silk` have theirs.
- `editing.py`: KiCad's copy, paste, duplicate, Create Array and align and distribute, done by KiCad's own PCB editor,
  for checking the port's (`BoardClipboard.swift`, `BoardClipboardEditing.swift`, `BoardArray.swift`,
  `BoardAlign.swift`) against. None of them is reached by KiCad's Python module, so, as `tuning.py` does, it runs the
  editor under Xvfb with an action plugin of its own and a copy of the user's configuration (a micrometre grid, magnetic
  items off, hotkeys of its own for align and distribute), and drives it as a user does: the view zoomed to fit and its
  scale read from the status bar, items selected by a box drawn with the pointer, the tools started by their keys, the
  pointer moved and clicked to place what they move, Create Array's fields filled in, the clipboard read and written
  through `wx.TheClipboard`; the selection (`pcbnew.GetCurrentSelection`) and the pointer written down at each step.
  `editing.py copy OUTDIR BOARD.kicad_pcb...` copies each board into OUTDIR (written again by KiCad first) and writes
  `BOARD.copies`: the view's scale and, for each copy (everything; a box's items; a footprint alone), the box, the
  selection, the pointer at Ctrl+C and the clipboard's text. `editing.py paste BOARD.kicad_pcb [SOURCE.kicad_pcb]`
  pastes those copies (or SOURCE's) one after another where the pointer is clicked, the box's also with Paste
  Special's unique references, and a text that is not KiCad's: `BOARD-pasted.kicad_pcb` (or `BOARD-from-SOURCE`) and
  `.pastes`; with `--ours COPIES` the port's copies of the same selections instead (`BOARD.ours`, which
  `ClipboardTests` writes with `KICAD_CLIPBOARD_DUMP`), into `BOARD-ours-pasted`: so KiCad reads the port's clipboard
  text. `editing.py duplicate BOARD.kicad_pcb` duplicates the box's items and the footprint (Ctrl+D, moved, a click);
  `editing.py array BOARD.kicad_pcb` runs Create Array on the box's items with each of `ARRAYS` (grids of counts,
  spacings, offsets and stagger by rows and by columns, centred or not; circles about a centre, by an angle or a full
  circle, either way round, the items turned or not; the selection arranged; references kept or made unique), each a
  run of its own, `BOARD-array-N.kicad_pcb` and `BOARD.arrays` with the dialog's fields as KiCad read them;
  `editing.py align BOARD.kicad_pcb` runs each of the ten align and distribute actions on the box's items, the pointer
  over one of them or not, the board saved after each (`BOARD-align-N.kicad_pcb`, `BOARD.aligns`);
  `editing.py locks BOARD.kicad_pcb` (on `Fixtures/zoneedits/zones`: `ZONES_LOCK_CASES`) draws boxes round items locked
  and not (R1 alone; R1 and R2, which is locked; R2, a locked track and via and a track that is not; the locked track
  alone), the Selection Filter's Locked items off (KiCad's default, under which a box or a click selects no locked
  item) or on, and does each of Move (M, the pointer moved and clicked), Rotate, Flip, Delete, Duplicate (Ctrl+D,
  moved and clicked), Cut and Drag (D) on what is selected, the toolbar's Override locks off or on, each in an editor
  of its own, the board saved after it (`BOARD-locks-N.kicad_pcb`); `BOARD.locks`: each run's selection, what the
  infobar said as the action started, and what it changed (the items moved, turned, turned over or taken away, and
  how many it added, as the pcbnew module reads the boards saved: `editing.py locks-changes BOARD.kicad_pcb`).
  `PropertiesTests` checks the port's locks stop each as KiCad's did, and its actions do what KiCad's did
  (`Fixtures/locks/zones.locks`). `ClipboardTests`
  and `ArrayAlignTests` make the same with the port and check its texts against KiCad's, character for character, and
  its boards against KiCad's, item for item (ids aside; and the nets of the tracks, vias and drawings of a cluster of
  no pads, which, where a copy joins two nets there, KiCad takes from the first item with a net its search comes to,
  starting at the item of the lowest address in memory: each such cluster of one net on both boards).
  `Tests/KiCadRouterTests/Fixtures/clipboard` holds them for `Fixtures/boards`' random-2-15 and random-2-43,
  `arcboards`' random-arcs-20261103-0 and `setup`'s edge-6: copies, pastes and ours pastes of all four, duplicates of
  the three whose box took items, edge-6's copy of everything pasted into random-2-15 (of fewer layers), arrays of
  random-2-15 and edge-6, aligns of random-2-15 and random-2-43; the projects of the boards KiCad saved left out.
  `KICAD_CLIPBOARD_REFERENCE` names another folder of them.
- `appearance.py`: KiCad's Appearance panel and the board's part of the project's local settings (the `.kicad_prl`'s
  `board`: visible layers as LSET's hexadecimal, visible objects by name, opacities, high contrast mode, active layer
  and preset), for checking the port's (`LocalSettings.swift`: `KiCadAppearanceControls`, `KiCadBoardAppearance`,
  `KiCadLocalSettings`). Neither reaches KiCad's Python module, so, as `boardsetup.py` does, it runs pcbnew under Xvfb
  with an action plugin of its own. `appearance.py BOARD.kicad_pcb...` writes `BOARD.appearance` (JSON) beside each
  board: two runs of KiCad, the first on the board with no local settings, the second on what the first left, each
  clicking the panel's controls at random as a user does (a layer's eye, an object's eye, an opacity slider let go,
  Normal, Dim or Hide for inactive layers, a layer's name, a built-in preset), then File ▸ Save twice: each run's
  steps, the `.kicad_prl` the first Save wrote (KiCad writes it before it copies the frame's display options and active
  layer into it, so it has those as the board was opened) and the one the second left (with them as the editor has
  them, as closing the editor writes them).
  `AppearanceTests` opens each board on the same settings, makes the same steps with the port and checks its settings
  against both files, and that every file KiCad wrote comes out byte for byte as it was when the port reads
  and writes it. The boards of `Tests/KiCadRouterTests/Fixtures/nets` have theirs.
- `netdisplay.py`: the nets' and net classes' colours and the nets whose ratsnest is hidden, as KiCad keeps them (the
  project's `net_settings`: each net's colour in `net_colors`, each class's `pcb_color`; the local settings' `board`:
  `hidden_nets`, `hidden_netclasses`, `net_color_mode`), changed in the Nets tab of KiCad's Appearance panel, for
  checking the port's (`NetDisplay.swift`, KiCadKit's `NetColors.swift` and `KiCadAppearanceControls`). As
  `appearance.py` does, it runs pcbnew under Xvfb with an action plugin of its own. `netdisplay.py BOARD.kicad_pcb...`
  writes `BOARD.netdisplay` (JSON) beside each board: two runs of KiCad, the first on the board's project with no
  local settings, the second on what the first left, each doing random steps through the tab's own controls (a net's
  swatch double clicked and the colour picker given a colour as `#RRGGBB`, or its Clear Color, then OK; the same of a
  net class's swatch; a net's or a net class's eye; All, Ratsnest or None), then File ▸ Save twice and the editor
  closed: the `.kicad_pro` and `.kicad_prl` each left (File ▸ Save writes the project before the view's nets' colours
  and hidden nets are copied into the settings, so it has those as opened; closing the editor copies them,
  `SaveProjectLocalSettings`). `NetDisplayTests` opens each board on the same files, makes the same steps with the
  port and checks its project colours and local settings against all three, and that each `.kicad_prl` comes out
  byte for byte as KiCad wrote it. The boards of `Tests/KiCadRouterTests/Fixtures/nets` have theirs. (KiCad's
  configuration must have been through its first-run wizard and have its library tables, else the wizard stops the
  board opening; `KICAD_CONFIG_HOME` names another one.)
- `nets.py`: KiCad's Net Inspector and its Highlight Net on boards, for checking the port's (`NetInspector.swift`,
  with `LengthCalculation`, and `NetHighlight.swift`). Neither the panel nor the highlight tool reaches KiCad's Python
  module, so, as `boardsetup.py` and `tuning.py` do, it runs pcbnew under Xvfb with an action plugin of its own and
  drives it as a user does. `nets.py BOARD.kicad_pcb...` writes `BOARD.nets` (JSON) beside each board: in a first run
  (the board's `.kicad_prl` made to show every net, from a random active copper layer, inactive layers now and then
  dimmed or hidden, now and then a copper layer, tracks, vias, pads or a side's footprints hidden) View ▸ Panels ▸ Net
  Inspector opened and each net's row read (every column's text: name, net class, total length, via count, via length,
  track length, die length, pad count, each copper layer's length), the rows' order sorted by each column up and down
  (the model's `Compare`), the nets shown for filter texts typed in its filter box; then the view zoomed to fit and
  calibrated as `tuning.py` does, and at points near pads, tracks, vias and zones and anywhere on the board the pointer
  moved there and the highlight key (`` ` ``) pressed: the net codes KiCad highlights (its board's `std::set`, read as
  libstdc++ lays one out) and whether it highlights at all. In a second run the nets grouped by net class and by custom
  group rules (a wildcard pattern, regular expressions between `^` and `$` and between slashes, a part of a name), each
  group's sums and its nets. And through KiCad's `pcbnew` module each track's `BOARD::GetTrackLength`, to the
  nanometre. `nets.py boards OUTDIR COUNT [SEED]` makes random boards for it: nets routed between their pads on two,
  four or six layers of random thicknesses (lines of segments and arcs, vias of every type, vias in pads, lines ending
  off a via's centre in its copper, branches, stubs, lines of no length, pads' lengths to their dies, flipped
  footprints, zones, net classes by pattern, names such as `R1`, `R10`, `4k7` and `sig3` that KiCad's
  `ValueStringCompare` sorts in its own way, the project's use of via heights now and then off). `NetInspectorTests`
  and `NetHighlightTests` check the port against them: the same rows, orders, filtered nets, groups and track lengths,
  and the same net highlighted at each point with the same five pixels' accuracy. KiCad measures some things in the
  order of its items' places in memory, which differs from one run of it to another: which pad a via joined to pads of
  both sides finds first (its height through the board or none), and in which order a cluster's lines are merged and
  cut by vias at both ends (a few nanometres); there the tests take KiCad's value where the port comes to it with
  another of those orders, and count them. The boards of `Tests/KiCadRouterTests/Fixtures/nets` have theirs.
- `graphics.py`: boards' graphics and dimensions as KiCad reads them (`graphics.py BOARD.kicad_pcb...`, JSON on
  standard output): each `PCB_SHAPE` (its kind, points, an arc's middle and centre as KiCad has them once read, a
  rectangle's corner radius, a polygon's corners, pen, fill and layer) beside what KiCad's drawing tools give a new
  graphic on its layer (`GetLineThickness`; a polygon filled but on Edge.Cuts and the courtyards), each dimension
  (its kind, points, height, the text `Update` made, where and at what angle, what it measured, and the lines
  `GetShapes` holds), the board's dimension defaults, and each item as `pcbnew.SaveBoard` writes it again.
  `graphics.py --transform OPS.json BOARD` first moves and turns items as KiCad's `Move` and `Rotate` do (a rotation
  of no centre about the one `EDIT_TOOL::Rotate` takes for an item alone). `GraphicsTests` runs it on boards the
  port's tools drew on (`GraphicTool`, `DimensionTool`, `ShapePointEditor`, `BoardEditing.addShape`, `setShape`,
  `addCorner`, `removeCorner`, `moveDrawings`, `rotateTexts`, `removeDrawings`): KiCad reads every graphic and
  dimension as the port made it and writes it again as the port wrote it; and has kicad-cli's DRC and the port's
  agree on outlines the port's line, arc and polygon tools drew.
- `drawing.py`: KiCad's drawing tools and point editor driven by the pointer, for checking the port's against. As
  `tuning.py` does, it runs pcbnew under Xvfb with an action plugin of its own and a copy of the user's configuration
  (a micrometre's grid, magnetic snapping off, the plan's angle snap mode). `drawing.py boards OUTDIR COUNT [SEED]`
  makes boards to draw on (an outline; their projects' line widths and dimension defaults random) and beside each
  `BOARD.plan`: lines (chains, finished by a double click or a click in the same place), rectangles, circles, arcs
  (centre, start, then the pointer round to the end), polygons (finished by a double click or a click on the first
  corner), a dimension of each kind, then edit points of what was drawn dragged (a line's ends, a rectangle's corners,
  sides and centre, a circle's centre and rim, an arc's start, middle, end and centre, a polygon's corners), each
  drag kept a millimetre from the graphic's other edit points. KiCad's point editor also snaps a dragged point to the
  graphic as it was (its edit points, and at 45° or 90° where the lines of those angles cross it: KiCad 10's
  construction geometry and snap lines), which the port does not: an arc is not dragged at 45° or 90°, nor a
  rectangle's side or a polygon's corner at 45°.
  `drawing.py draw BOARD...` does each plan in KiCad: the tool picked from the Place menu (highlighted first, as a
  pick from the menu bar is: KiCad takes a command it was not highlighted for as a hotkey's, of the pointer's place,
  and its drawing tools then start with a click there), the pointer moved to a pixel where the view puts a whole
  micrometre (the view's transform fitted to the status bar's readings of the pointer at fifty pixels, each a
  micrometre of the grid, to well under that) and clicked; the board saved after the drawing (`BOARD-drawn`) and after
  the edits (`BOARD-edited`), and `BOARD.drawn`: every event, the ids of what each step made, the system's drag
  threshold, and `graphics.py`'s reading of the two boards.
  `DrawingToolsTests` gives the port's tools and point editor the same events on `Tests/KiCadRouterTests/Fixtures/
  drawing` (`drawing.py boards ... 3`, then `draw`; `KICAD_DRAWING_REFERENCE` names a folder of more): every
  graphic and dimension the port makes is KiCad's, to the nanometre, and every graphic its point editor leaves.
  (No Ctrl: in KiCad 10 it takes the grid away as well as the angle, and the pointer's place is then known only to
  a pixel.)
- `snapping.py`: where KiCad's grid helper snaps the pointer to the board's items (`PCB_GRID_HELPER::BestSnapAnchor`,
  its magnetic points), for checking the port's (`BoardSnapping.swift`: `PCBGridHelper` on a `SnapBoard`). With
  `drawing.py`'s action plugin it runs pcbnew under Xvfb, its configuration's grid a micrometre, its Magnetic Points
  snapping to pads, tracks and graphics always, its angle snap off and KiCad 10's extension snaps off
  (`kicad_advanced`'s `EnableExtensionSnaps=0`: the construction geometry it activates after the pointer rests half
  a second, which goes by the clock). `snapping.py boards OUTDIR BOARD.kicad_pcb...` copies boards with graphics of
  their own added on F.Cu (crossing lines, a circle, an arc, a rectangle) and writes each a plan: lines from near an
  anchor (a pad, a track's end, a via, a footprint, a zone's corner, a graphic's point) to near another, level with it
  or anywhere, some boards opened on local settings that dim the inactive layers or hide objects. `snapping.py draw
  BOARD.kicad_pcb...` draws them with Place ▸ Draw Lines, the pointer moved to pixels as `drawing.py` moves it, and
  writes `BOARD.snapped`: every event, the lines each step drew and their ends. `SnappingTests` gives the port the
  same pointer positions in the same order, a grid helper of its own for each line, the board as it then was, and
  checks each line's ends against KiCad's, to the nanometre (`Tests/KiCadRouterTests/Fixtures/snapping`;
  `KICAD_SNAPPING_REFERENCE` names a folder of more). `snapping.py tools OUTDIR BOARD.kicad_pcb...` writes each board
  a plan of KiCad's other tools that snap (`BOARD.tplan`): footprints moved with M (`EDIT_TOOL::doMoveSelection`),
  zones and a rule area drawn (`DrawZone`), texts and a footprint placed (`PlaceText`, `PlaceFootprint`), graphics'
  and zones' corners dragged with the point editor, the pointer near the board's anchors, now and then with Shift or
  Ctrl held; `snapping.py use BOARD.kicad_pcb...` does them in KiCad and writes `BOARD.used`: every event and what
  each step changed. `SnappingTests` does the same with the port (`SelectionMove`, `PolygonDrawing`,
  `PointEditorSnap`, the grid helper's grid kinds) on the board as each step found it, and checks every footprint's
  place, zone's corners, text's place and edited point against KiCad's, to the nanometre (where Ctrl took the grid
  away and nothing was snapped to, within the half micrometre the view's transform knows the pointer to).
  KiCad 10's extension snaps and its line modes: `snapping.py extend OUTDIR COUNT [SEED]` makes boards of graphics on
  F.Cu (lines at any angle and at 0°, 45° and 90°, arcs, a circle, a rectangle), tracks, a via, two footprints and a
  zone, each with a plan (`BOARD.xplan`) of lines to draw in one of the line modes (free, 45°, 90°: the boards in
  turn): the pointer moved to the points of one to three items, resting there or not, then to the line's start, then
  along the extensions of the items it rested on, to where they cross each other, the snap lines through the start
  or another item (that one rested on first, now and then), to an anchor or anywhere, some moves with Ctrl or Shift
  held; every place the pointer goes but those near an item's point is kept clear of where KiCad's hover activation
  could hit two items, or a text (the port has none), at once. `snapping.py extended BOARD.kicad_pcb...` draws them
  with KiCad's extension snaps on, and writes `BOARD.extended` (the lines each step made as the live board has them:
  KiCad 10.0.8's saved file leaves out a line the same as another, which a plan's lines can be). The construction
  manager's activation timer runs on
  the clock, so `ExtensionSnapTimeoutMs` is set to a day and a shim preloaded into pcbnew (`TIMER_SHIM`, built with
  `cc`) notes the GLib timeout wxWidgets starts for it; where the plan rests the pointer, the plugin calls that
  timeout's callback, as GLib would at its expiry, and notes whether one was pending. `SnappingTests`
  (`ExtensionSnappingTests.swift`) gives the port the same moves and rests (`PCBGridHelper.rested`) and a `GraphicTool`
  in the line mode, and checks that it had a proposal pending at the same rests as KiCad, and each line's ends, to the
  nanometre.
- `rules.py`: random design rules for boards (`rules.py [--fills] [--all] [--seed SEED] BOARD.kicad_pcb...`): a
  rules file beside each board (`BOARD.kicad_dru`, where KiCad's DRC engine finds it, and the port's `BoardDRC`,
  `ZoneFiller` and `BoardRouter` with it), of one to six rules of random conditions on what the board has: its net
  classes, nets (now and then by a wildcard), layers, footprints' references and library links, pads' numbers, types
  and shapes, via types, widths and sizes with units (millimetres, mils, inches), its named rule areas for
  `intersectsArea` and `enclosedByArea`, the courtyard functions, `memberOfFootprint`, `hasNetclass`, `inDiffPair`,
  `getField`, `L`, arithmetic, `!`, `&&` and `||`; one or two constraints each (copper, hole and edge clearances,
  track widths, via diameters, hole sizes, annular widths, hole to hole, disallows, assertions of a random test, so
  that KiCad's report has each item's evaluation of it), now and then a rule's layer and a severity; and now and then
  a rule KiCad cannot read (none of the file's rules then) or compile (an unknown property or function, a number
  without units: the rules before it kept, as KiCad keeps them). Each board's rules come from random numbers of its own
  (its name and the seed); about one board in three gets none (all of them with `--all`). With `--fills`, the zone
  filler's constraints too (physical clearances, thermal relief gaps and spoke widths, zone connections). Then `drc.py`
  and `fills.py` on the boards have KiCad check and fill them by their rules, and `DRCTests` and `FillTests` check the
  port's against them; a board with what the port does not follow as KiCad does (`BoardDRC.unsupported`,
  `ZoneFiller.unsupported`) is left out and counted. `BoardRoutingTests` routes such boards by their rules too, and
  KiCad's DRC checks the routes by them (their clearances: KiCad's router takes sizes from the rules' minimums and
  optimums, and leaves their maximums to the DRC).
- `tuning.py`: KiCad's tuning patterns (`PCB_TUNING_PATTERN`, a generator kept in the board) made, tuned again and
  deleted by KiCad's own PCB editor, for checking the port's (`TuningPatterns.swift`, `TuningPatternGenerator.swift`,
  `TuningPatternEditing.swift`). KiCad's Python module reaches neither its tuning tools nor its generators (a board's
  `Generators()` are bare pointers), so, as `boardsetup.py` does, it runs pcbnew under Xvfb with an action plugin of its
  own (in a folder of its own, with a copy of the user's KiCad configuration whose grid is a micrometre), driving the
  editor as a user does: its window made the size of a large screen, the view zoomed to fit, the pointer moved to two
  places and the status bar read at each (the view's scale and offset worked out from them), then KiCad's tools used
  with the pointer itself (`wx.UIActionSimulator`: X's pointer moved and clicked, keys pressed) and its menus by their
  events. `tuning.py boards OUTDIR COUNT [SEED]` makes random boards to tune, saved by KiCad (lines of tracks between
  pads at 0, 45 and 90 degrees, now and then a corner rounded by an arc track; single tracks and differential pairs of
  a net class of their own; pads of other nets beside them; the project's tuning pattern settings random), and beside
  each `BOARD.plan`: the tunings to make (a mode, the point of a straight run of a line to click, a way point, and the
  end, off the line on the side the meanders are to start on). `tuning.py place BOARD...` makes them with KiCad's Tune
  Length of a Single Track, Tune Length of a Differential Pair and Tune Skew of a Differential Pair
  (`DRAWING_TOOL::PlaceTuningPattern`): the tool picked from the Route menu, a click on the track, the pointer moved
  on twice, a click, Escape; File ▸ Save: `BOARD-placed`, and `BOARD.placed`, where KiCad's pointer was at each step.
  `tuning.py edit BOARD-placed...` changes its patterns' properties in the file (a target from the length each came to,
  amplitudes, spacing, corners, side, single-sidedness, an end moved) and adds patterns of no base line on lines not
  tuned yet (`BOARD-edit`), then KiCad's Edit ▸ Update All Tuning Patterns (`GENERATOR_TOOL::RegenerateAllOfType`:
  `EditStart`, `Update` and `EditFinish` of each in turn) and Save: `BOARD-updated`; given a board of no patterns
  (such as one of `Fixtures/boards`) it adds patterns only. `tuning.py remove
  BOARD-updated...` deletes one pattern as a user does (a click on one of its tracks, which selects the pattern, and
  Delete: `genRemove`, its line made straight along its base line again): `BOARD-removed`, and `BOARD.removed`.
  `tuning.py rules BOARD-placed...` gives the patterns targets by rules of the board's own (`BOARD-rules.kicad_dru`:
  length rules of the single tracks' nets, mostly shorter than they came to, in each way a rule gives a length (min,
  opt and max; opt; max; min and max), length rules of pairs and skew rules of pairs, one pattern overriding the
  rules), then Update All Tuning Patterns (`EditStart` taking each target from the rules: `BOARD-rules-updated`).
  `tuning.py check BOARD...` gives each board as KiCad reads it (JSON): its generators by the items of their uuids
  (`PCB_GROUP` underneath: their names, layers and members), each generated item as KiCad writes it again
  (`pcbnew.SaveBoard`: the properties as its `SetProperties` took them and `GetProperties` gives them back), and
  kicad-cli's DRC of it (each violation by its type and the items it names, described); `tuning.py saved BOARD...`
  writes `BOARD.saved` beside each, its generated items as KiCad writes them having read it (KiCad cuts a length to
  the nanometre toward 0 as it reads it, so that one it wrote can come back a nanometre short). `TuningPatternTests`
  makes the same with the port on `Tests/KiCadRouterTests/Fixtures/tuning` (`tuning.py boards ... 3 20261129`, then
  `place`, `edit`, `remove` and `rules`, and `saved` on `BOARD-rules-updated`, whose lengths KiCad reads back a
  nanometre short; `KICAD_TUNING_REFERENCE` names a folder of more, with `saved` run on its boards), the rules' boards
  by their rules as the port's router has them (`RouterRules`), and
  `Fixtures/tuningboards` (`edit` on boards of `Fixtures/boards` and `Fixtures/arcboards`, whose lines end in pads on
  one side and in vias: the lengths KiCad measures clipped to their copper, with the vias it infers in the pads):
  every track and every pattern (its properties, its members by their shapes) to the nanometre; KiCad's patterns read
  and written back as KiCad wrote them (or as `BOARD.saved` has them); and, where
  KiCad is installed, the port's boards read by KiCad (`check`) with the port's members, written back as the port wrote
  them, its DRC finding on them what it finds on its own. The pointer's places that the view's scale gives only to a
  micrometre are taken where KiCad's patterns keep them (a pattern's origin and end are the points of its line its
  clicks came to; a skew pattern's other base line ends at the point of the other line nearest the way point), each
  move on the side of the line KiCad's pointer was on. A pattern's end dragged with KiCad's point editor is not driven
  (the port's drag is its `EditStart`, `Update` and `EditFinish`, as KiCad's), nor the time domain (delays, from a
  board's tuning profiles), which the port does not tune in.
- `courtyards.py`: KiCad's courtyards of boards' footprints (`courtyards.py BOARD.kicad_pcb...`): each footprint's
  `FOOTPRINT::BuildCourtyardCaches`, through KiCad's `pcbnew` module, its front and back courtyards (each polygon's
  outline and holes, their points), the width it gives the first outline and whether it found either side
  malformed, next to the board as `BOARD.courtyards` (JSON). `CourtyardTests` checks the port's
  (`BoardDRC.courtyards`, made with `Outlines.convertOutlineToPolygon`, the port of `ConvertOutlineToPolygon`)
  against it, point for point. With `--draw OUT.kicad_pcb`, a board of footprints whose courtyards are drawn to take
  the conversion down its other ways (holes, islands in them, holes and outlines crossing, chains that do not close,
  close within the chaining distance, cross themselves or branch, arcs, circles, curves, rounded rectangles and
  rectangles turned off square, a chain through the origin, where a polygon's ends are); with
  `--random OUT.kicad_pcb COUNT [SEED]`, footprints of random courtyards (outlines of lines, arcs and curves in no
  order, some drawn the other way round, their ends now and then a little apart, with circles, rectangles, polygons
  and other outlines inside them, across them or beside them; every other arc's ends then swapped in the file, as
  other tools may write them). `Tests/KiCadRouterTests/Fixtures/courtyards` holds `drawn` (`--draw`) and `random`
  (`--random ... 60 20261104`), and the boards of `Fixtures/boards` have theirs too.
- `outlines.py`: boards whose outlines take KiCad's outline check (`invalid_outline`) down its ways (`outlines.py
  OUT`): no edges, drawings too small to see, outlines crossing, chains open, branching or doubling back, arcs,
  circles, curves, rounded rectangles and polygons, some filled, footprints' outlines that are holes in the board's
  and those that are not, each board with kicad-cli's report next to it (`drc.py`'s), no project of its own.
  `Tests/KiCadRouterTests/Fixtures/outlines` holds them, which `DRCTests` checks.
- `copper.py`: each copper layer's copper as KiCad's sliver check makes it (`copper.py BOARD.kicad_pcb...`): through
  KiCad's `pcbnew` module, each item on the layer in `forEachGeometryItem`'s order made polygons by its
  `TransformShapeToPolygon` (ARC_LOW_DEF, the error inside), zones by their fills, all united, next to the board as
  `BOARD.copper` (JSON: each layer's polygons, outline and holes). `CopperTests` checks the port's
  (`BoardDRC.copperLayerPolygons`) against it, point for point. With `--draw OUT.kicad_pcb`, a board of copper of the
  kinds random boards do not have (texts on copper, every kind of drawing, footprints turned off square, arc tracks,
  blind vias, plated and unplated holes, a custom pad, a footprint's zone, a rule area) and filled polygons with spikes
  sharper and blunter than the sliver check's limit, then `drc.py` on it. `Tests/KiCadRouterTests/Fixtures/copper`
  holds `drawn` (`--draw`), and the boards of `Fixtures/boards` have theirs too.
- `board3d.py`: the board as KiCad's 3D viewer builds it (`board3d.py BOARD.kicad_pcb...`): through KiCad's `pcbnew`
  module, `BOARD_ADAPTER::createLayers`' polygons made by KiCad's own functions in its order (the board's outline by
  `GetBoardPolygonOutlines( poly, true, nullptr, false, true )`; each copper layer's tracks and flashed vias, its
  footprints' pads (`TransformPadsToPolySet`), texts and fields shown (`TransformTextToPolySet`) and drawings, the
  board's drawings and texts, its zones' fills; the technical layers', with the masks' and pastes' margins, the masks'
  openings over vias not tented and over tracks with a mask of their own as `createTrackWithMargin` draws them, and pads
  on the silkscreen as `buildPadOutlineAsPolygon` outlines them; the holes' polygons), each simplified, then clipped
  and holed as `RENDER_3D_OPENGL::reload` clips the layers, with the board body, the masks and the plated holes' walls,
  written next to the board as `BOARD.board3d` (JSON). The script puts KiCad's functions together in `createLayers`'
  order, read off `board_adapter.cpp` and `create_layer_items.cpp`. `Board3DTests` checks the port's (`Board3D`)
  against it, point for point. With `--draw OUT.kicad_pcb`, a board of what random boards do not have (pads with mask
  and paste margins of their own and their footprint's, absolute, relative and negative; pads on the silkscreen; tracks
  and an arc with mask openings of their own; vias tented and not on each side, a blind and a buried via on four
  layers; plated and unplated holes and slots; a zone on a mask layer; texts and drawings on every layer; a footprint on
  the back; a stackup with colours of its own, named and `#RRGGBBAA`, and an ENIG finish). With `--render
  BOARD.kicad_pcb...`, kicad-cli's renders of each board from the top and the bottom (`kicad-cli pcb render`: KiCad's
  3D viewer itself, orthographic, basic quality, which draws its colours flat, the stackup's colours, the layers the
  board's plot settings plot), each pixel taken to the nearest of the few colours the render is made of, with where
  the board's outline falls in it, as `BOARD.render`; `Board3DTests` compares what the port's slabs show at each
  pixel. With `--models OUT.kicad_pcb`, a board of footprints with a model of our own (`models/part.wrl`) placed every
  way, and kicad-cli's VRML export of it with the models in it (`OUT-kicad.wrl`), which `Board3DTests` compares the
  port's models with, triangle by triangle. With `--step-models OUT.kicad_pcb`, a board of footprints with STEP
  models of our own (`models/a.step`, an L-shaped body with a round hole, and `models/b.step`, a body with two pads
  in another colour, each a small board exported by `kicad-cli pcb export step`) placed every way (turned, moved,
  scaled, rotated about each axis, on the back, two on one footprint), each footprint's courtyard the box round its
  models' boxes as they are placed and 0.1 mm more, with a footprint of a VRML model, one not fitted and one whose
  model is missing; `STEPModelTests` has KiCad's exporter make the models triangles (`kicad-cli pcb export glb`, as
  the 3D view does) and checks them placed against KiCad's export of the whole board and within the courtyards.
  `Tests/KiCadRouterTests/Fixtures/board3d` holds `drawn` (`--draw`, and `--render`) and `models` (`--models`),
  `Fixtures/stepmodels` the STEP models' board (`--step-models`); `Fixtures/boards`, `copper`, `silk` and `flashing`
  hold their boards' `.board3d`, and `random-2-43`, `random-2-82` and `copper/drawn` their `.render`.
- `glb.py`: a binary glTF 2.0 file (`kicad-cli pcb export glb`'s) read with Python's standard library alone
  (`glb.py FILE.glb`), as the glTF 2.0 specification has it, not as the port reads it: each node's name, mesh,
  children and world matrix (its parents' times its own: a matrix, or translation, rotation and scale), each mesh
  primitive's mode, vertices, normals, material and triangles (indexed or not; triangles, strips and fans) with the
  box round each node's triangles where its matrix puts them, and each material's factors, written as JSON with every
  number as `float.hex()` writes it. `STEPModelTests` reads the same files with the port's reader (`GLTFAsset`) and
  must get every number the same, to the last bit: the models' own export, KiCad's export of the whole board, and a
  file the test makes to take the reader where kicad-cli's files do not (matrices, scales, nested nodes, byte, short
  and int indices, interleaved vertices, strips, fans and lines).
- `fills.py`: KiCad's zone fills of boards (`fills.py [--twice] BOARD.kicad_pcb...`): through KiCad's `pcbnew` module,
  each board's zones filled by `pcbnew.ZONE_FILLER(board).Fill(board.Zones())` (its footprints' zones are not
  filled, and keep what they were read with), and each zone's filled polygons on each of its layers (outline and
  holes, their points, and whether KiCad keeps each as an island) written next to the board as `BOARD.fills` (JSON,
  the zones by uuid, the layers by their canonical names). With `--twice` each board is filled a second time from
  its first fill and any difference is said: none of the reference boards differs, so KiCad's threads do not change
  what it makes. `FillTests` checks the port's (`ZoneFiller`) against it, polygon for polygon and point for point,
  and the fills written back as KiCad writes them. With `--draw OUT.kicad_pcb`, a board taking the filler down the
  ways random boards do not (thermal reliefs on pads of every shape at several angles, custom pads with and without
  spoke templates, solid, no and through-hole-only connections, pads' and footprints' own connections, gaps, spoke
  widths and angles and clearances, a custom pad by its convex hull, coincident pads, zones of several priorities of
  one net and of others, keepouts of fills and of tracks only, islands removed always, never and below an area, a
  zone of no net, a zone too thin in places, tracks, arcs, vias, texts and drawings of other nets, the board's edge
  with a cut-out, unplated holes, hatched zones turned and with smoothed holes, chamfered and filleted corners, zones
  on no copper and on three copper layers with a hole, a footprint's own zones, a net tie, a teardrop), filled and
  written as above; with `--draw-open OUT.kicad_pcb`, a small board whose edges do not close, its outline inferred
  from their box. `Tests/KiCadRouterTests/Fixtures/fills` holds both (`drawn`, `open`). Where a board has plated pads
  or vias kept only on the copper layers connected to them (`(remove_unused_layers yes)`, `(keep_end_layers yes)`, a
  via's `(start_end_only yes)`), the zone layer connections the filler leaves each of them too, as `BOARD.flashing`
  (JSON, by uuid: the copper layers it is flashed on whatever connects there, `ZLO_FORCE_FLASHED`, as KiCad writes
  them; the filler finds them from the zones' outlines before it fills, and drops those its fills do not reach after),
  which `FillTests` checks the port's against, and as written back. With `--draw-flashing OUT.kicad_pcb`, a board of
  such pads and vias taking KiCad's flashing of them down the ways random boards do not (on four layers, vias of each
  mode in zones of their net and of others, under a higher zone of another net and under one of priority 0, in a rule
  area keeping out fills, in a hatched zone, in a zone whose fill does not reach them; tracks on inner layers to pads,
  a via in a pad, a blind via, pads over pads, two pads of a footprint over each other, tracks of another net past
  holes where they are not flashed), saved filled and then filled again as above:
  `Tests/KiCadRouterTests/Fixtures/flashing/flashing`, with its `.drc` and `board-scene.py`'s `.json`.
- `teardrops.py`: KiCad's teardrops of boards (`teardrops.py [--random SEED] BOARD.kicad_pcb...`): each board copied to
  a folder of its own and run through kicad-cli's design rules check with its zones refilled and the board saved
  (`kicad-cli pcb drc --refill-zones --save-board`: `ZONE_FILLER_TOOL::FillAllZones`, which has
  `TEARDROP_MANAGER::UpdateTeardrops` make all the board's teardrops again before it fills the zones; KiCad's Python
  module does not reach the teardrop manager, and this is how KiCad makes teardrops without its editor), the board as
  saved read through KiCad's `pcbnew` module, and written next to the board as `BOARD.teardrops` (JSON): each
  teardrop's layer, net, type, priority, outline and fill, and the pads, vias and tracks of its connectivity cluster
  (KiCad writes teardrops without the uuids it orders them by), and every other zone's fill as kicad-cli filled it.
  With `--random SEED`, random teardrop settings set first, as KiCad's Set Teardrops dialog sets them with the default
  values for each shape (the board's settings for round shapes, other shapes and track ends, in its project, and
  which of vias, plated pads, surface pads and track ends they go on; each of those vias and pads given its shape's,
  teardrops on), and written with them. `TeardropTests` checks the port's (`Teardrops`) against it: the same
  teardrops, point for point (each of KiCad's found among the port's by its outline), with the same priorities and
  types, those narrowed to keep clear of other nets' copper and those not made for it among them; the board with the
  port's teardrops filled by `ZoneFiller` against kicad-cli's fills of its own and of the board's zones round them; and
  teardrops added and taken away in the PCB view as one change (`BoardEditing.addTeardrops`, `removeTeardrops`), as
  written and read again. With `--draw OUT.kicad_pcb`, a board of the teardrops random boards seldom make, written as
  with `--random` (the drawn board's settings): round, oval, rectangular, rounded and chamfered, trapezoid and custom
  pads, turned, with tracks into them straight, at angles, off their centres and across them; tracks too short that go
  on into the next, gently and round a bend too sharp; arcs; tracks on the back and inside; surface pads with settings
  of their own (curved and straight, narrower, longer, off, a filter too fine for the track); vias with tracks across
  them, ending inside them, of no net, and one with a mask opening of its own (its mask teardrop); other nets' pads
  of clearances of their own, vias, drawings and a text on copper close by; pads in a zone of their net; and track
  ends of two widths. With `--boards OUTDIR COUNT [SEED]`, random boards of teardrops, written as with `--random`:
  on a grid, pads of every shape, size and turn (plated, or on either side, some of these with random settings of
  their own) and vias, each with tracks into it at random angles and widths, off its centre, across it, too short and
  going on into a second at a random bend, or arcs, on any layer, now and then another net's track or via close by;
  track ends of two widths; now and then a zone of a net, filled. `KICAD_TEARDROP_REFERENCE` names a folder of them
  (it has none of the other references `KICAD_BOARD_REFERENCE`'s boards have). `Tests/KiCadRouterTests/Fixtures/
  teardrops` holds `drawn` (`--draw`, made with KiCad 10.0.7: 10.0.8's one change to teardrops changes none of its)
  and four boards of the CI's run 74, made with KiCad 10.0.8 (whose teardrops on a track across a pad or via off its
  centre follow the track's centreline, as 10.0.7's did not): `teardrops-74-0` (`--boards ... 10 74`) and
  `random-74-25`, `random-arcs-74-14` and `custom-74-18` (of `boards.py ... 74`, `--arcs` and `--custom-pads`, with
  `teardrops.py --random 74`), each `.teardrops` without the board pcbnew saved (its `board`).
- `thermals.py`: a board of thermal reliefs for `DRCTests`' starved thermals (`thermals.py OUT.kicad_pcb [SEED]`):
  pads of a zone's net in its fill (filled by KiCad's zone filler), their spokes cut off by tracks of other nets and
  the board's edge, the board asking three spokes of each; pads joined solidly or not at all by the pad or its
  footprint, pads with thermal gaps of their own, plated holes in a zone that relieves them only, spokes drawn by
  hand (a track, a copper drawing), a custom pad with spoke templates, pads with spokes into islands that touch
  nothing else, and pads at random places among random tracks; then `drc.py` on it.
  `Tests/KiCadRouterTests/Fixtures/thermals` holds `drawn` (`thermals.py ... 7`).
- `silk.py`: a board of silkscreen for `DRCTests`' silkscreen checks (`silk.py OUT.kicad_pcb [--clearance MM] [--web MM]
  [--random SEED]`): silkscreen of every kind (drawings of each shape, filled or not, curves, board texts, footprints'
  fields shown and hidden and their texts, a zone, pads on the silkscreen) over pads, vias tented and not, tracks and
  an arc with solder mask of their own, drawings, a text and a zone on the mask layers and unplated holes; against
  itself (drawings of one footprint, and the board's own, which KiCad leaves out); outside the board, across its
  sides, a rounded corner, a cut-out and a margin, and across them without touching them (a text of strokes either
  side, which KiCad finds crossing; at a corner two drawings meet at, KiCad names whichever its set of them holds
  first in memory). `--clearance` gives the silkscreen a clearance, `--web` the solder mask a minimum web width (KiCad
  then tests silkscreen against the whole mask), `--random` adds random footprints, silkscreen, vias and tracks; then
  `drc.py` on it. `Tests/KiCadRouterTests/Fixtures/silk` holds `drawn`, `clearance` (`--clearance 0.15`) and `web`
  (`--web 0.2`); `Fixtures/texts` has `drawn`'s report too.
- `texts.py`: KiCad's texts of boards (`texts.py BOARD.kicad_pcb...`): each board text's, footprint field's and
  footprint text's shape as KiCad's DRC takes it (`PCB_TEXT::GetEffectiveShape`, through KiCad's `pcbnew` module: the
  KiCad font's strokes, each a segment of the text's pen width), its pen width, text box (`EDA_TEXT::GetTextBox`) and
  bounding box (`PCB_TEXT::GetBoundingBox`), the text it shows and whether it is shown, next to the board as
  `BOARD.texts` (JSON), by uuid. `TextTests` checks the port's (`BoardWorld.textStrokes`) against it, segment for
  segment. With `--draw OUT.kicad_pcb`, a board of texts made to take KiCad's text drawing down the ways random boards
  do not (every justification, mirrored or not, at angles on and off the axes; several lines and their spacing; bold,
  italic, pen widths worked out or clamped; overbars, subscripts, superscripts, links, tabs, escapes, characters the
  font does not have, empty and blank texts; footprints turned and flipped, their texts kept upright or not, showing
  `${REFERENCE}` and the like, some hidden; a knockout text and one in another font, which the port does not make).
  `Tests/KiCadRouterTests/Fixtures/texts` holds `drawn` (`--draw`).
- `footprints.py`: KiCad's footprint editor's saving, checks and updates, for `FootprintEditorTests` (the port's
  `FootprintFormat.swift`, `FootprintEditor.swift`, `FootprintChecks.swift`, `FootprintExchange.swift`), on
  `Tests/KiCadRouterTests/Fixtures/footprints`. `roundtrip`: footprints of KiCad's libraries (two of each kind of item,
  pad and property the footprints of KiCad 10's libraries have, and thirty at random; not those with dimensions,
  whose texts KiCad works out again as it reads them) read and saved again by KiCad's own plugin
  (`PCB_IO_KICAD_SEXPR::FootprintLoad` keeping their ids, `FootprintSave`), which the port must write the same, byte
  for byte, the ids KiCad makes anew aside (the mandatory fields', which `FOOTPRINT`'s copy gives ids of their own,
  and those of items their files give none); `all` saves every footprint of KiCad's libraries so, for
  `KICAD_FOOTPRINT_ROUNDTRIP` (all 15468 of KiCad 10.0.8's but `Symbol:Smolhaj_Scale_0.1`, the one with a
  dimension, come out the same). `edits`: footprints edited through KiCad's own model as the footprint editor's
  tools edit them (items moved, turned and deleted; pads placed from the master pad and numbered by
  `GetNextPadNumber`; pads' size, shape and hole; shapes and texts drawn; the description, keywords, value,
  attributes, net tie pad groups; Save As's name) and saved, which the port's editor must make the same with its
  own (FootprintEditor's, and BoardEditing's pad and footprint properties). `boardsave`: the footprints of two of the
  fixtures' boards saved into a library as `FootprintSave` saves a board's (turned to 0°, onto the front, on no
  net), the same; one footprint of one of them keeps an angle KiCad's arithmetic leaves 2.8e-14° off 0° (180° less
  180.00000000000003°), which the port, keeping angles to a millionth of a degree, writes 0. `readback OURS KICAD`
  reads each of the port's footprints (written with `KICAD_FOOTPRINT_DUMP`) and KiCad's with `FootprintLoad` and
  compares them field by field (properties, fields, pads, drawings, texts, zones, models), and has KiCad save the
  port's again: of the roundtrip's 83, the edits' 6 and the boardsave's 28, none differs but by that angle.
  `checks`: footprints made faulty (pads without holes or outer copper, holes outside or larger than their pads, SMD
  pads on both sides, masks on the other side, negative margins, the wrong attributes, overlapping and co-located
  pads, net tie groups naming unknown or repeated pads, open and missing courtyards, an unplated fiducial), each on a
  board of its own, and kicad-cli's DRC of each, its footprint checks made errors: the footprint checker's markers
  where the DRC's footprint checks make the same checks (`CheckFootprintAttributes`, `CheckPads`,
  `CheckNetTiePadGroups`, a net tie's `CheckNetTies`, the courtyards': the checker reports a malformed courtyard both
  malformed and missing, the DRC malformed only); `CheckShortingPads`, which only the checker runs, and the rest of
  what the checker reports, are `footprint-checker.py`'s. `update`: a board of footprints of KiCad's libraries (turned, on the back, locked, on nets, their
  texts moved and restyled, fields and texts added, attributes and clearances overridden) and changed copies of their
  libraries in its project's fp-lib-table, and KiCad's own PCB editor under Xvfb (an action plugin of its own, as
  `editing.py`'s) running Tools ▸ Update Footprints from Library... with its own options, with every text kept but
  clearances and models, and with every reset on: the port's `FootprintExchange.updateFromLibrary` of the same board
  from the same libraries leaves it the same, byte for byte, the ids each makes anew aside, and reports what the dialog
  reported, line for line (its "no changes" the port's where the exchange changed nothing, a stand-in for KiCad's
  `FootprintNeedsUpdate`, which the port does not weigh as KiCad does). `editboard`: the same
  board's footprints each opened in KiCad's footprint editor from the board (clicked, Ctrl+E) and saved straight back
  onto it (File ▸ Save), which the port's `FootprintEditor(board:footprint:)` and `saveToBoard` must leave the same
  (R2, small and on the back, which the plugin's click does not select, is left out).
- `footprint-checker.py`: KiCad's footprint checker and pad numbering, for `FootprintCheckerTests` (the port's
  `FootprintChecks.swift` and `FootprintEditor.swift`), on `Tests/KiCadRouterTests/Fixtures/footprints/checker`.
  `checks OUTDIR [COUNT [SEED]]`: footprints made to fail the checks (hand-made ones for `CheckShortingPads`' corners:
  pads over each other and touching of different numbers, of one number, of no number, of one net tie group, on
  other sides and inner layers, every shape, custom ones, holes at one place, touching and near, unplated ones,
  apertures and unplated holes given numbers; net ties bridged by copper; open, crossing and lone courtyards; silk
  over pads and mask drawings; `footprints.py`'s faulty footprints; COUNT random ones, pads of every kind crowded
  together with drawings and texts on the silk, mask and copper layers, courtyards closed, open and none, net tie
  groups; forty of KiCad's libraries as they are), each `checks.pretty/CASE.kicad_mod`, and what KiCad's checker finds
  of each, read with `FootprintLoad` onto a board of its own: `DIALOG_FOOTPRINT_CHECKER::runChecks`' calls one by one
  (`BuildCourtyardCaches` and a missing courtyard, `CheckFootprintAttributes`, `CheckPads`, `CheckShortingPads`, a net
  tie's `CheckNetTiePadGroups` and `CheckNetTies`, `CheckClippedSilk`), through KiCad's Python module. Those take a
  `std::function`, which the module's SWIG wrappers take only as a pointer of a SWIG type of its own and make none
  of: `callbacks.cpp` (built with g++ as the script starts) makes them, calling a ctypes callback with what KiCad
  gives (items as their addresses, positions, messages as UTF-8, a `wxString` read as the `std::wstring` it holds
  first), and the script hands each to KiCad in a SWIG object of the type's name. `checks.json` holds each marker
  as the dialog adds it: its check (the settings key), the severity the footprint editor's design settings give it
  (`BOARD_DESIGN_SETTINGS`' defaults), its detail, its items' ids (the footprint's, new each load, `footprint`) and
  its position. A footprint where `CheckShortingPads` asks the shape of a plated pad not flashed on F.Cu (not on it,
  or its unconnected layers removed) of another whose box meets it is left out: `GetEffectiveShape` hands that hole
  back in a compound only the temporary `shared_ptr` it returns holds, which `CheckShortingPads` keeps only the raw
  pointer of, so KiCad reads freed memory there (and now and then crashes); the port takes the hole, as KiCad means
  to. `checks.json` of the fixture is `checks OUTDIR 400` (498 footprints after those left out). `numbers OUTDIR
  [COUNT [SEED]]`: `FOOTPRINT::GetNextPadNumber` of footprints of random pad numbers after random last numbers
  (prefixes, question marks, leading zeros, numbers too long for an int, which KiCad's `GetTrailingInt` wraps
  round, characters not ASCII), `numbers.json`. `renumber OUTDIR`: KiCad's footprint editor itself (the PCB editor
  under Xvfb with an action plugin of its own, as `footprints.py editboard`'s, the board's footprint clicked and opened
  with Ctrl+E) running Renumber Pads from its Edit menu for each of `RENUMBER_CASES`: the dialog's start, step and
  prefix set (its ranges written down), then the pointer moved, pressed, dragged and clicked as each case says on a
  footprint of two rows of pads, an unplated hole and an aperture among them, two pads over each other (one on
  F.SilkS, the editor's active layer, which the collector takes first) and a through-hole pad; the run ended with a
  double click on nothing and the footprint saved back onto the board (File ▸ Save): `renumber-N.kicad_pcb`,
  `edited-N.kicad_pcb` and `renumber.json` (each run's settings, the pointer's events in the editor's coordinates as
  the view's scale read from the status bar makes them, that scale, and KiCad's pad numbers by the pads' places:
  saving onto the board gives each pad the board's id of its number, so ids do not follow a pad renumbered). Each run
  takes a display of its own picked at random (`xvfb-run -a` gives runs started together one display, where each
  one's pointer moves the other's windows), and the plugin starts one timer however many times KiCad imports it.
- `newstroke.py`: writes `Sources/KiCadRouter/StrokeFontData.swift`, the KiCad font's glyphs, from KiCad's
  `common/newstroke_font.cpp` (`newstroke.py KICAD/common/newstroke_font.cpp OUT.swift`).
- `scenes.py`: random boards for `router.cpp` (two and four layers, sparse and crowded; rectangular, round, oval and
  turned pads, surface mount and through-hole, unplated holes; tracks already there) with random routes on them
  (now and then one starting on an unplated hole), and KiCad's answers: `scenes.py KICAD_ROUTER OUT.json [COUNT [SEED]]`. The router tests' fixture is
  `scenes.py ... ../../Tests/KiCadRouterTests/Fixtures/kicad-routes.json 60`. With `--boards`, random routes on real
  boards (`board-scene.py`'s scenes): `scenes.py --boards KICAD_ROUTER OUT.json ROUTES_PER_BOARD SEED SCENE.json...`;
  `kicad-board-routes.json` is `scenes.py --boards ... 2 20261016 ../../Tests/KiCadRouterTests/Fixtures/boards/*.json`.
  With `--mode shove`, routes that shove (most of them; some walk round or mark) on boards with more to shove:
  tracks of a few segments at 45 and 90 degrees, some from pads, some through vias, some locked, and vias of their
  own; with `--mode mix`, the three modes evenly; `--shoving` keeps only boards on which something was shoved. Both
  take `--boards` too. `kicad-shove-routes.json` is
  `scenes.py --mode shove --shoving ... ../../Tests/KiCadRouterTests/Fixtures/kicad-shove-routes.json 35 20261016`.
  With `--mode drag`, drags instead, on boards like the shove mode's with more tracks on them: of a track's segment
  (grabbed along it), its corner (within half its width of its end, or on it) or a via, now and then at free angles,
  walking round what is in their way, shoving it or marking it; the pointer taken mostly to another net's track or via
  near by (into it, or a little past it), now and then near a corner of the dragged net's own, where the drag snaps to
  it, and back, now and then resting, and clicked to keep the drag (now and then with Ctrl, to keep it whatever it
  collides with); each drag chosen on the board as the drags before it left it (KiCad's router run on those first), so
  that a track dragged can be dragged again. `--shoving` keeps the boards on which a drag shoved another net's track
  or via aside; `--boards` drags tracks and vias of real boards.
  `kicad-drag-routes.json` is
  `scenes.py --mode drag --shoving ... ../../Tests/KiCadRouterTests/Fixtures/kicad-drag-routes.json 40 20261026`,
  and `kicad-board-drag-routes.json`
  `scenes.py --mode drag --boards ... 2 20261026 ../../Tests/KiCadRouterTests/Fixtures/boards/*.json`.
  With `--mode diffpair`, differential pairs instead, on boards with pairs' nets (USB_D+ and USB_D-, LVDS0_P and
  LVDS0_N, CLK_P1 and CLK_N1...) and others (one named as a pair's, its partner missing): a pad of each of a pair's
  nets side by side, the same shape, at each end of where the pair goes (two ends or three; every kind of pad, surface
  mount and through-hole), some with a pair of tracks out of them that end short, now and then a pair of its vias;
  tracks of other nets across the way, and pads, tracks and vias as the shove mode's. Each pair starts on a pad, via
  or track end of a pair's net (now and then of another net, or on nothing, which KiCad refuses), walks round, shoves
  or marks, at a random width and gap (now and then a board minimum clearance over the gap, which KiCad refuses too);
  the pointer goes to another pair of its pads, or its tracks' ends (its last move with the pad under it), or
  anywhere, with vias placed (now and then the sizes given again with them), parts fixed, undo, posture flips and
  layer switches on the way; each chosen on the board as the pairs before it left it (KiCad's router run on those
  first), so that a pair fixed short is gone on from. `--shoving` keeps the boards on which a pair shoved another
  net's track or via aside; `--boards` routes pairs on real boards. `kicad-diffpair-routes.json` is
  `scenes.py --mode diffpair --shoving ... ../../Tests/KiCadRouterTests/Fixtures/kicad-diffpair-routes.json 30 20261027`,
  and `kicad-board-diffpair-routes.json`
  `scenes.py --mode diffpair --boards ... 2 20261030 ../../Tests/KiCadRouterTests/Fixtures/pairboards/*.json`.
  With `--arcs`, boards with arc tracks too (on their own or out of a pad, of an eighth of a turn to three; the shove
  and drag modes' tracks with some of their turns rounded by arcs), routes that start on an arc (at an end, or on its
  middle) or go to one of their net, and drags that grab an arc by its middle
  (KiCad drags the arc itself, keeping it tangent to the tracks either side, a stub put at a free end) and pull it
  out or push it in; with `--rounded`, each route in a corner mode of its own, rounded ones twice as often as mitred.
  Both go with every mode and with `--boards`. `kicad-arc-routes.json` is
  `scenes.py --arcs --rounded --mode mix ... ../../Tests/KiCadRouterTests/Fixtures/kicad-arc-routes.json 30 20261101`,
  `kicad-arc-drag-routes.json`
  `scenes.py --arcs --mode drag --shoving ... ../../Tests/KiCadRouterTests/Fixtures/kicad-arc-drag-routes.json 25 20261101`,
  and on boards with arc tracks `kicad-board-arc-routes.json`
  `scenes.py --arcs --rounded --mode mix --boards ... 2 20261103 ../../Tests/KiCadRouterTests/Fixtures/arcboards/*.json`
  with one case of the CI's run 83 after them, `random-arcs-83-7-mix-83-0` (of `scenes.py --arcs --rounded --mode mix
  --boards ... 2 83` on that run's `boards.py --arcs ... 20 83`: a via placed where a walk round ends, the walk's line
  cut inside a nearly straight arc on the way and measured in an int, as KiCad measures it), and
  `kicad-board-arc-drag-routes.json`
  `scenes.py --arcs --mode drag --boards ... 2 20261103 ../../Tests/KiCadRouterTests/Fixtures/arcboards/*.json`.
  With `--mode meander`, length tunings, each chosen on the board as the tunings before it left it (KiCad's router
  run on those first), so that a track tuned can be tuned again: on boards with tracks to tune (lines of a few long
  segments at 45 and 90 degrees from a pad of their net to another, some through a via to another layer and on, now
  and then through a pad in line, or from or to nowhere; with `--arcs`, some of their turns arcs) and pads, tracks and
  vias of other nets about them, the board's thickness between its layers at random (now and then none); each started
  on a track or arc, mostly a long one (now and then on a via, a pad or nothing, which KiCad refuses), from a point
  along it, and the pointer taken along its line (to points of its net's tracks on its layer, a little to one side or
  the other, now and then past them, or back to where it started, where the placer does nothing), the amplitude or
  spacing stepped on the way now and then, most kept; each with settings of its own (amplitudes, spacing, step,
  corners, sides), its target from KiCad's own measure of the path (from a tuning that goes nowhere, run first):
  shorter than the path (too long already), about it, longer by a little or by more than the meanders can make, or
  none. With `--mode dpmeander`, differential pairs' tunings instead: on boards with pairs of coupled tracks of
  pairs' nets (the negative line the pair's gap from the positive, its corners where the two lines' offsets meet,
  now and then from and to pads of their nets; with `--arcs`, now and then a right-angled corner of the pair rounded,
  each line's arc about one centre) and pads, tracks and vias of other nets about them; each pair's length tuned, or
  its skew (from its own measure), or now and then one line's length alone. Both take `--boards`, tuning the tracks of
  real boards. `kicad-meander-routes.json` is
  `scenes.py --arcs --mode meander ... ../../Tests/KiCadRouterTests/Fixtures/kicad-meander-routes.json 30 20261108`,
  `kicad-board-meander-routes.json`
  `scenes.py --mode meander --boards ... 2 20261108 ../../Tests/KiCadRouterTests/Fixtures/boards/*.json`, and
  `kicad-dpmeander-routes.json`
  `scenes.py --arcs --mode dpmeander ... ../../Tests/KiCadRouterTests/Fixtures/kicad-dpmeander-routes.json 30 20261108`.
  With `--mode cdrag`, footprints dragged with the tracks on their pads, on boards with footprints of a few pads of
  one shape in a row or two (surface mount on either side or through-hole; now and then a hole with no plating among
  them, now and then a drawing on copper of one of their nets), tracks on their pads (out of a pad, of a few segments,
  half of the boards with arcs among them; from one of a footprint's pads to another of its own of the same net, which
  the drag moves whole; from a pad of one footprint to one of another's; some ending inside a pad off its centre),
  other nets' tracks, vias and pads about them: each drag of one footprint (its pads, then its drawings), from its
  first pad (as the move warps the pointer to the footprint's anchor) or a point by one of them, walking round,
  shoving or marking (which changes only whether violations are allowed), the pointer taken away by a way of its own,
  mostly into another net's track, via or pad near by, now and then back or resting, and clicked to keep the drag (now
  and then with Ctrl); each on the board as the drags before it left it, the footprints moved. With `--boards`, the
  footprints of real boards (their pads by the `"footprint"` board-scene.py gives them, and the keepout zones in
  them). With `--mode mdrag`, several tracks dragged together, on boards like the drag mode's with buses on them
  (two to five lines of different nets side by side, a straight run and now and then a turn of 45 or 90 degrees
  after it, some ending free, some on a via or a pad of their net): a segment of each of a bus's lines (the pointer on
  one, or near), or their last segments (the pointer at one's end, or near), or segments near each other anywhere,
  dragged across mostly, now and then into another net's track or via, walking round, shoving or marking, and
  clicked to keep the drag (now and then with Ctrl); each on the board as the drags before it left it. With
  `--boards`, segments near each other on real boards. `kicad-mdrag-routes.json` is
  `scenes.py --mode mdrag ... ../../Tests/KiCadRouterTests/Fixtures/kicad-mdrag-routes.json 25 20261105`, and
  `kicad-board-mdrag-routes.json`
  `scenes.py --mode mdrag --boards ... 1 20261105 ../../Tests/KiCadRouterTests/Fixtures/boards/*.json ../../Tests/KiCadRouterTests/Fixtures/arcboards/*.json`.
  `kicad-cdrag-routes.json` is
  `scenes.py --mode cdrag ... ../../Tests/KiCadRouterTests/Fixtures/kicad-cdrag-routes.json 25 20261104`, and
  `kicad-board-cdrag-routes.json`
  `scenes.py --mode cdrag --boards ... 1 20261104 ../../Tests/KiCadRouterTests/Fixtures/boards/*.json ../../Tests/KiCadRouterTests/Fixtures/arcboards/*.json`.
  `KICAD_ROUTER_REFERENCE` names others (separated by colons).
- `clipper.cpp`: the polygon clipper KiCad ships (`thirdparty/clipper2`, Clipper2, compiled as KiCad compiles it: its
  points carry a z value) on random cases, with its answers: boolean operations (union, intersection, difference,
  exclusive or, under every fill rule; open paths too; collinear points kept or not, solutions reversed or not) on
  polygons chosen to reach the corners (on small grids, so that points repeat and edges touch, overlap and cross;
  holes; rings of many points; combs; long flat edges; the clip the subject moved a little), and offsets (every join
  and end type, out and in, miter limits and arc tolerances, and KiCad's simplification after), as paths and as trees
  of outlines and holes, with the z callback KiCad follows its arcs with; and the helpers (areas, point in polygon,
  simplification) and the order `std::sort` leaves equal elements in (Clipper2 sorts each scanbeam's crossings with
  it). After the random boolean operations come a few found to take Clipper2 down its rarest ways, two of which it
  goes round for ever (KiCad's copy crashes on them: each case runs in a child process, and those are marked as such).
  `ClipperTests.swift` checks the port gives the same, point for point and z value for z value, and finishes where
  KiCad's copy crashes. `kicad-clipper COUNT SEED` makes other random cases than `build.sh`'s.
- `transline.cpp`: KiCad's transmission line calculations, run by KiCad's own code, for `TranslineTests` (the
  port's `Transline.swift` and `TrackImpedance.swift`): `kicad-transline COUNT [SEED]` makes COUNT random lines of
  each kind (microstrip, coupled microstrips, stripline, coupled striplines, coplanar waveguide with and without a
  ground plane), analysed or synthesised as KiCad's PCB Calculator runs them: its Transmission Lines page's own classes
  (`MICROSTRIP_UI`, `C_MICROSTRIP`, `STRIPLINE_UI`, `C_STRIPLINE`, `COPLANAR`, `GROUNDEDCOPLANAR`), with this program
  as their dialog (the fields they read, the fields and result lines they write, the fields they mark with a warning
  or an error); and COUNT random tracks and differential pairs of each kind worked out as the Board Setup's Tuning
  Profiles page works them out (a track's width for an impedance, a pair's width at a gap or gap at a width, their
  delay: `MICROSTRIP`, `STRIPLINE`, `COUPLED_MICROSTRIP` and `COUPLED_STRIPLINE` given their parameters as
  `panel_setup_tuning_profile_info.cpp` gives them; the page itself needs KiCad's windows). Every number is written
  as the bits of its double, and the port must give the same bits: where KiCad's compiler makes a product of
  `pow( x, 2.0 )` the port writes the product (glibc's `pow` is now and then a bit off it), and `acosh` and `atanh`
  are the math library's, as in KiCad's own builds (its precompiled headers bring `config.h`'s `HAVE_CMATH_ACOSH`
  and `HAVE_CMATH_ATANH` into these files, and KiCad 10.0.8's `_pcb_calculator.kiface` calls the library's; `build.sh`
  defines them for the same reason). A calculation that does not end (`COUPLED_MICROSTRIP::synth_width`'s Newton's
  method has no limit to its rounds) is stopped after two seconds and written as `"hang"`. The router tests'
  fixture, `kicad-transline.json`, is `kicad-transline 60`.
- `fablimits.py`: KiCad's own reading of boards whose rules are a board house's limits (KiCadKit's
  `FabricationLimits`, applied to a project's constraints and its rules file), for `FabricationLimitsTests`:
  `fablimits.py check BOARD.kicad_pcb...` gives each board's Board Setup constraints as KiCad's `pcbnew` reads them
  from its project (`board.GetDesignSettings()`, in nanometres) and its copper layers, as JSON, and writes kicad-cli's
  design rules check of it beside it (`BOARD.drc`, as `drc.py` does). kicad-cli says nothing of a rules file it
  cannot read, so that it took a board's rules is known by what it finds: the tests' boards have something to break
  each rule.
- `patch.py`: the changes `build.sh` makes to KiCad's router before building it, so it answers the same each
  run and runs on items with no board item behind them: obstacles met at the same place are ordered by when their
  items were made rather than by their addresses in memory; a node's items go into a branch, and a branch's changes
  are taken, in that order too, rather than in the order of a hash set of pointers; virtual vias are made for joints
  in the order of their places rather than of a hash map's; the coupled net's items a differential pair could start
  or end on are taken in the order they were made, so that of two the same distance away the first is the one the pair
  goes from, rather than in a set of pointers' order, and so are the coupled net's tracks a pair's length or skew
  tuning could take for its other line (the port does all five in the same order); a start
  pad's board item is asked its type only when it has one; a length tuning's net class is none when the track it
  starts on has no board item; and why a route cannot start on a non-routable item (a
  hole with no plating, a rule area, a text), which KiCad asks the item's board item, is asked of `router.cpp` when
  there is none. Where the line placer reads an arc as a segment, which is undefined, it says so, and the program
  stops (exit status 3). The dot product `DRAGGER::startDragArc` takes to choose which way the stub it puts at an
  arc's free end goes overflows its ints for an arc of more than some 46 µm radius, which is undefined too, but
  KiCad's builds wrap it round in 32 bits, the same every time, and nearly every drag of an arc at a line's end comes
  to it: it is made to wrap round in unsigned ints, which C++ defines, as the port wraps it. A footprint's drag takes
  the pads it drags and the tracks it moves whole in the order they were made, rather than in sets of pointers', and
  the joints of tracks ending in a pad's hull in the order of their places rather than a hash map's; and a copy keeps
  its original's serial number, which `router.cpp`'s rules take a moved pad's rules by. And the PCB Calculator's
  transmission lines do not ask the desktop for its window colour (`TRANSLINE::Init`), which `kicad-transline` has
  none to give: which field they mark how is told by which of a line's own colours they hand over.
- `stubs.cpp`: what the router and KiCad's settings call from the rest of KiCad, as these programs need it (no
  program object, no settings folder, no boards), the hook `router.cpp` answers that last question through, and the
  stop where KiCad's router would do what is undefined (`kicadReferenceUndefined`).

With `KICAD_ROUTER_DEBUG` set, `router.cpp` writes KiCad's router debug messages to standard error, and the router
tests write the port's in the same form, to compare the two where a route differs.

`BoardRoutingTests.swift` goes one step further, with KiCad's own design rules check as the judge: it routes pads of
the same net on real boards with `BoardRouter` (the port, on the board's world, writing what it places into the
board file), and runs `kicad-cli pcb drc` on the result; no clearance, crossing, short or size violation may
involve a track or via the router placed. `BoardEditingTests.swift` does the same with tracks and vias dragged on
the fixture boards (`BoardEditing`'s drag), walking round and shoving: no clearance, crossing or short with them; and
with differential pairs routed on the pair boards (`BoardEditing`'s `startPair`, as the router tool's Route
Differential Pair starts one, at the net class's diff pair width and gap), walking round through vias and shoving.
`BoardFootprintDragTests.swift` drags footprints with the tracks on their pads on the fixture boards (`BoardEditing`'s
`startFootprintDrag`, `dragFootprint`, `fixFootprintDrag`, as the router tool's drag of a footprint drags it), each
a little way that the dragger finds clear (a way it does not is dropped, a click there keeping nothing), walking round
and shoving: the footprint moved in the board file by the offset, its pads with it, the tracks on its pads taken away
and tracks ending on them where they are now; and KiCad's DRC finds no clearance, crossing or short that it did not
find before the drags, and no more left unconnected. (Footprints with a track ending inside a pad off its centre, or
a via on a pad, which KiCad's drag leaves where they are, are not dragged there.) `BoardMultiDragTests.swift` drags
segments of different nets near each other, running the same way, together (`BoardEditing`'s `startMultiDrag`,
`multiDrag`, `fixMultiDrag`), walking round and shoving: what the drags keep goes into the board file, and KiCad's DRC
of the boards they leave is reported rather than judged, since KiCad's multi dragger itself does not keep what it
leaves clear (on one of the fixture boards KiCad's DRC then reports a short it reported otherwise before, and KiCad's
own router, run on that board and drag, makes the same tracks).
`BoardTuningTests.swift` tunes tracks' lengths on the fixture boards, and the pairs it routes on the pair boards their
lengths and skews (`BoardEditing`'s `startTuning`, `moveTuning`, `fixTuning`, as KiCad's tuning patterns drive the
meander placers): the length each tuning reports is the length its tracks then have on the board (KiCad's measure of
them: more, where its meanders went into the copper of a pad the line ends in, which the measure cuts away), and
KiCad's DRC finds no clearance, crossing or short with the meanders that it did not find on the board before them.
Each tuning kept is a tuning pattern in the board as KiCad keeps one (`TuningPatternTests`, `tuning.py` above).
`BoardRoutingTests` routes the arc boards too (`Fixtures/arcboards`), each route in a corner mode of its own,
rounded ones among them: the arcs the port puts on go into the board file as KiCad writes arc tracks (start, mid,
end, width, layer, net, uuid), and KiCad's DRC reads them and finds nothing wrong with them.

- `symbols.py`: KiCad's own reading of its symbol libraries, for `KiCadKit`'s symbols (`Symbol.swift`, `SymbolFormat.swift`,
  `SymbolGraphics.swift`, `SymbolLibrary.swift`). `symbols.py svg LIBRARY.kicad_sym` has `kicad-cli sym export svg` draw
  every unit and body style of every symbol and prints what each drawing holds: its lines, circles and arcs with their
  points, and its texts with where KiCad anchors them (the strokes of KiCad's stroke font are left out).
  `symbols.py resave` has KiCad read a library and save it (`kicad-cli sym upgrade --force`). `SymbolLibraryTests`
  (`KiCadKitTests`) checks, for each library, that the port's symbols written back are KiCad's re-saved file byte for
  byte, and that the port draws each unit as KiCad does: the same lines (the body's, the pins' and their decorations'),
  circles and arcs at the same points, each pin's name and number and each text of the body where KiCad anchors it.
  (KiCad's SVG leaves out rectangles of no width or height, draws an arc from a centre and angles of its own working
  out, so that its ends are the file's only to some microns, and sets a stacked pin's numbers one to a line between
  braces, where the port writes the number as the symbol has it: those are compared as far as they go.) It checks a
  few libraries by default; `JSPICE_SYMBOL_LIBRARIES=all` (or a list of names) checks every one installed. Its fixture,
  `Tests/KiCadKitTests/Fixtures/symbols.kicad_sym` with KiCad's drawings in `symbols.json`, is a few stock symbols
  saved and drawn by KiCad, for the same checks where KiCad is not installed.
- `parts.py`: KiCad's own reading of a board and a schematic of parts without simulation models, for
  `GenericPartKiCadTests` (`CircuitKitTests`). `parts.py pads BOARD.kicad_pcb` prints each footprint's reference,
  value, footprint and path and each pad's net as KiCad's pcbnew reads the board; the test makes a board from a
  schematic of KiCad symbols (connectors, a dual op-amp placed unit by unit, QFNs with exposed pads and stacked pins,
  a chip with a pin number given twice, one with pins not to be connected, a part of the user's own with a hidden
  power pin) and checks that every pad is on its pin's net, then has `kicad-cli pcb drc` check the board.
  `parts.py netlist SCHEMATIC.kicad_sch` has `kicad-cli sch export netlist` export a schematic's netlist; the test
  writes the same schematic as a KiCad schematic (its symbols embedded, a label or wire where JSpice has one, a
  no-connect flag on each pin JSpice leaves free) and checks JSpice's netlist against KiCad's: the same parts, the
  same pads together on each net under the same name, the same pin functions and types.

CI (`.github/workflows/kicad.yml`) builds them and checks the port against 2000 geometry cases of each kind (with
arcs too), 2000 clipper cases of each kind, 1000 random router boards, 400 random boards with routes that shove, 400
random boards with tracks and vias dragged, 100 random boards with differential pairs, 200 random boards with arc
tracks and routes in every corner mode, 150 with arc tracks and drags, 300 random boards with tracks tuned and 200
with differential pairs' lengths and skews tuned (arc tracks among them), 300 random boards with footprints dragged,
300 with several tracks dragged together,
40 boards of random stackups, 60 real boards made by `boards.py` (their
worlds, routes on them that walk round, mark and shove, drags, footprints and tracks dragged together and length tunings on them, and
KiCad's DRC on the port's routes), 10 with pairs (`boards.py --pairs`, pairs routed on them) and 20 with arc tracks (`boards.py --arcs`:
their worlds, routes in every corner mode and drags on them); two in three of the 100 boards get random rules
(`rules.py`) before KiCad checks and fills them, which `DRCTests`, `FillTests` and `BoardRoutingTests` then check the
port by, and kicad-cli makes the 100 boards' fabrication files and drawings (`fabrication.py`), which
`FabricationTests` checks the port's by; each run has a new seed, the run number, which the names a failure reports carry.
