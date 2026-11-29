#!/usr/bin/env python3
"""The changes build.sh makes to KiCad's sources before building them, so that KiCad's router answers the same way
each time it is run on the same board, and runs on items with no BOARD_ITEM behind them:

- Each router item gets a serial number when it is made (copies get their own, and keep their original's, which
  router.cpp's rules take a footprint's moved pad's from, as KiCad's take them from the BOARD_ITEM a copy keeps), and
  obstacles are ordered by their items' serial numbers. KiCad orders them by address (OBSTACLE::operator< compares pointers), so where two obstacles
  are met at the same place, which goes first depends on where the memory allocator put them: one run to the next,
  one machine to the next. The Swift port orders them by the order they were made in, as these serial numbers do.
- The line placer asks a start pad's BOARD_ITEM its type, for a posture it then leaves unused; it is asked only if
  there is one.
- The router asks the BOARD_ITEM of a non-routable item at a route's start why it cannot be routed from (a hole with
  no plating, a rule area, a text); with none behind the item, it asks kicadReferenceNonRoutableReason, which
  router.cpp answers from the board's JSON as the BOARD_ITEM would.
- A branch of the router's world copies its parent's items into its own index, and a branch's changes are taken
  (GetUpdatedItems, Commit), in the order of their serial numbers. KiCad keeps a node's items in a hash set of
  pointers and takes them in its order, which comes from where the allocator put them; the order they go into a
  branch's R-trees in decides which of two obstacles a search that stops at the first finds first (as when a via is
  pushed clear of what it collides with, one obstacle at a time). The shove makes branches of branches, and a
  via's hole and the via are a pair such a search meets together. The Swift port takes them in the same order.
- The virtual vias a node makes where tracks of different widths meet (FixupVirtualVias, for the shove) are made
  for its joints in the order of their places (then nets and layers), not in the order of KiCad's hash map of
  joints, which comes from the hashes of their places; they go into the node's index in that order, and a search
  that stops at the first can meet one before another. The Swift port makes them in the same order.
- The items of a differential pair's coupled net that the pair could start or end on (FindDpPrimitivePair) are
  taken in the order they were made, not in the order of KiCad's set of pointers: of two the same distance away,
  the first taken is the one the pair goes from. The Swift port takes them in the same order.
- NearestObstacle makes the segments of a line one at a time, each in the memory of the last, and the obstacles they
  meet go into one set with them as their heads: one head, as the set compares heads by address, whose obstacles it
  orders by item alone and keeps once each; the line's via comes after the segments, and its obstacles are compared
  with theirs by a head that is no longer there. Here the last segment is kept until the set is done with, so that
  the via's obstacles are compared with the last segment's serial number, and ordered by it before theirs. The Swift
  port does the same.
- Where KiCad's router reads an arc as a segment (LINE_PLACER::simplifyNewLine casts a track at a joint it cleans
  up to a SEGMENT whatever it is, and reads an arc's memory as a segment's), which is undefined, it reports it to
  kicadReferenceUndefined, which stops the program with exit status 3, as router.cpp stops where it sees KiCad's
  undefined behaviour coming: such a board is no reference.
- The dot product DRAGGER::startDragArc takes to choose which way the stub it puts at an arc's free end goes
  overflows its ints for any arc of more than some 46 µm radius, which is undefined too; but its builds wrap the
  products and their sum round in 32 bits, the same every time (the stub then often goes back along the arc), and
  nearly every drag of an arc at a track's end comes to it, so it is made to wrap round explicitly (in unsigned
  ints, which C++ defines), not reported. The Swift port wraps them round the same way.
- The coupled net's tracks a differential pair's length or skew tuning could take for the other line of the pair
  (TOPOLOGY::AssembleDiffPair), and the tracks at the ends of the one it starts on, which it tries when none of
  those runs alongside it, are taken in the order they were made, not in the order of KiCad's sets of pointers: of
  two the same distance from it, the first taken is the pair's. The Swift port takes them in the same order.
- A length tuning's placers (MEANDER_PLACER, DP_MEANDER_PLACER, MEANDER_SKEW_PLACER) take the net class of the
  track they start on from its BOARD_ITEM, for the time domain tuning, which these programs do not do; with none
  behind the track, they take none.
- A footprint's drag (COMPONENT_DRAGGER) keeps the pads it drags in a set of pointers, and the tracks it moves whole
  with them (those from one of its pads to another) in another, and makes each move's copies of them, and puts them
  in its branch, in the order of those sets, which comes from where the allocator put them: here in the order they
  were made. The tracks that end inside a pad's hull, off its centre, it finds among the world's joints
  (QueryJoints), in the order of KiCad's hash map of them, which comes from the hashes of their places and of nets'
  addresses: here in the order of their places (then nets and layers), as the virtual vias' joints above; of a line
  with an end in two pads' hulls, the first pad to find it drags it. (The order of the footprint's zones' triangles
  among what the router tool hands the dragger, which FindItemsByParent takes from a hash set, changes nothing the
  dragger does: they are not routable, and it only moves them.) The Swift port takes them all in the same orders.
- The PCB Calculator's transmission lines (pcb_calculator/transline/transline.cpp's TRANSLINE::Init) ask the
  desktop for its window colour, for the fields they mark; kicad-transline has no desktop, and they are left with
  the colour they start with (which field is marked how is told by which of a line's colours it is given, not by
  the colour).

patch.py changes only what it has not changed already, so it can be run on sources it has changed before.

    patch.py KICAD_SOURCE_DIR
"""

import sys


def patch(path, old, new):
    with open(path) as f:
        text = f.read()
    if new in text:
        return
    if text.count(old) != 1:
        sys.exit(f"{path}: the text to change is not there once")
    with open(path, "w") as f:
        f.write(text.replace(old, new))


def main():
    src = sys.argv[1]
    router = f"{src}/pcbnew/router"

    patch(f"{router}/pns_item.h",
          "    bool            m_isCompoundShapePrimitive;\n};",
          "    bool            m_isCompoundShapePrimitive;\n"
          "\n"
          "public:\n"
          "    /// The order items are made in (kicad-reference)\n"
          "    uint64_t Serial() const { return m_serial; }\n"
          "\n"
          "private:\n"
          "    static inline uint64_t s_nextSerial = 0;\n"
          "    uint64_t        m_serial = s_nextSerial++;\n"
          "};")

    # (a copy's original, by its serial number)
    patch(f"{router}/pns_item.h",
          "    bool            m_isFreePad;\n"
          "    bool            m_isCompoundShapePrimitive;\n",
          "    // (kicad-reference: the serial number of the item this is a copy of, plus one; 0 for none)\n"
          "    uint64_t        m_originPlusOne = 0;\n"
          "\n"
          "public:\n"
          "    /// The serial number of the item this is a copy of (a copy's original's), its own if none (kicad-reference)\n"
          "    uint64_t Origin() const { return m_originPlusOne ? m_originPlusOne - 1 : Serial(); }\n"
          "\n"
          "protected:\n"
          "    bool            m_isFreePad;\n"
          "    bool            m_isCompoundShapePrimitive;\n")

    patch(f"{router}/pns_item.h",
          "        m_isCompoundShapePrimitive = aOther.m_isCompoundShapePrimitive;\n"
          "    }\n"
          "\n"
          "    virtual ~ITEM();",
          "        m_isCompoundShapePrimitive = aOther.m_isCompoundShapePrimitive;\n"
          "        m_originPlusOne = aOther.Origin() + 1; // (kicad-reference)\n"
          "    }\n"
          "\n"
          "    virtual ~ITEM();")

    patch(f"{router}/pns_node.h",
          "        if( (uintptr_t)m_head < (uintptr_t)other.m_head )\n"
          "            return true;\n"
          "        else if ( m_head == other.m_head )\n"
          "            return (uintptr_t)m_item < (uintptr_t)other.m_item;\n"
          "        return false;",
          "        if( m_head->Serial() < other.m_head->Serial() )\n"
          "            return true;\n"
          "        else if ( m_head == other.m_head )\n"
          "            return m_item->Serial() < other.m_item->Serial();\n"
          "        return false;")

    patch(f"{router}/pns_line_placer.cpp",
          "static_cast<SOLID*>( aStartItem )->Parent()->Type() == PCB_PAD_T",
          "static_cast<SOLID*>( aStartItem )->Parent()\n"
          "             && static_cast<SOLID*>( aStartItem )->Parent()->Type() == PCB_PAD_T")

    patch(f"{router}/pns_router.cpp",
          "namespace PNS {",
          "/// Why a non-routable item with no BOARD_ITEM behind it cannot be routed from (kicad-reference)\n"
          "wxString kicadReferenceNonRoutableReason( const PNS::ITEM* aItem );\n"
          "\n"
          "namespace PNS {")

    patch(f"{router}/pns_router.cpp",
          "            BOARD_ITEM* parent = item->BoardItem();\n"
          "\n"
          "            switch( parent->Type() )",
          "            BOARD_ITEM* parent = item->BoardItem();\n"
          "\n"
          "            if( !parent )\n"
          "            {\n"
          "                wxString reason = kicadReferenceNonRoutableReason( item );\n"
          "\n"
          "                if( !reason.IsEmpty() )\n"
          "                    failureReason = reason;\n"
          "\n"
          "                continue;\n"
          "            }\n"
          "\n"
          "            switch( parent->Type() )")

    # a node's items, and its overrides, in the order they were made
    patch(f"{router}/pns_node.cpp",
          "NODE* NODE::Branch()\n{",
          "/// The items of a set in the order they were made (kicad-reference)\n"
          "template <class SET>\n"
          "static std::vector<ITEM*> bySerial( SET& aSet )\n"
          "{\n"
          "    std::vector<ITEM*> items( aSet.begin(), aSet.end() );\n"
          "    std::sort( items.begin(), items.end(),\n"
          "               []( const ITEM* a, const ITEM* b ) { return a->Serial() < b->Serial(); } );\n"
          "    return items;\n"
          "}\n"
          "\n"
          "\n"
          "NODE* NODE::Branch()\n{")

    patch(f"{router}/pns_node.cpp",
          "        for( ITEM* item : *m_index )\n"
          "            child->m_index->Add( item );",
          "        for( ITEM* item : bySerial( *m_index ) )\n"
          "            child->m_index->Add( item );")

    patch(f"{router}/pns_node.cpp",
          "    for( ITEM* item : m_override )\n"
          "        aRemoved.push_back( item );\n"
          "\n"
          "    for( ITEM* item : *m_index )\n"
          "        aAdded.push_back( item );",
          "    for( ITEM* item : bySerial( m_override ) )\n"
          "        aRemoved.push_back( item );\n"
          "\n"
          "    for( ITEM* item : bySerial( *m_index ) )\n"
          "        aAdded.push_back( item );")

    patch(f"{router}/pns_node.cpp",
          "    for( ITEM* item : aNode->m_override )\n"
          "        Remove( item );\n"
          "\n"
          "    for( ITEM* item : *aNode->m_index )\n"
          "    {",
          "    for( ITEM* item : bySerial( aNode->m_override ) )\n"
          "        Remove( item );\n"
          "\n"
          "    for( ITEM* item : bySerial( *aNode->m_index ) )\n"
          "    {")

    # the coupled net's items a differential pair could start from, in the order they were made
    patch(f"{router}/pns_diff_pair_placer.cpp",
          "    for( ITEM* item : coupledItems )\n"
          "    {\n"
          "        if( item->Kind() == aItem->Kind() )",
          "    std::vector<ITEM*> coupledBySerial( coupledItems.begin(), coupledItems.end() );\n"
          "    std::sort( coupledBySerial.begin(), coupledBySerial.end(),\n"
          "               []( const ITEM* a, const ITEM* b ) { return a->Serial() < b->Serial(); } );\n"
          "\n"
          "    for( ITEM* item : coupledBySerial )\n"
          "    {\n"
          "        if( item->Kind() == aItem->Kind() )")

    # an arc read as a segment, which is undefined: reported, so that router.cpp stops (exit status 3)
    patch(f"{router}/pns_line_placer.cpp",
          "namespace PNS {",
          "/// What KiCad's router does next is undefined: router.cpp stops (kicad-reference)\n"
          "void kicadReferenceUndefined( const char* aWhat );\n"
          "\n"
          "namespace PNS {")

    patch(f"{router}/pns_line_placer.cpp",
          "                    const SEG& testSeg = static_cast<const SEGMENT*>( neighbor )->Seg();",
          "                    if( neighbor->OfKind( ITEM::ARC_T ) )\n"
          "                        kicadReferenceUndefined( \"simplifyNewLine reads an arc as a segment\" );\n"
          "\n"
          "                    const SEG& testSeg = static_cast<const SEGMENT*>( neighbor )->Seg();")

    # the coupled net's tracks a pair's tuning could take for its other line, and the tracks at its start's ends, in
    # the order they were made
    patch(f"{router}/pns_topology.cpp",
          "    for( ITEM* item : coupledItems )\n"
          "    {\n"
          "        if( item->OfKind( ITEM::SEGMENT_T | ITEM::ARC_T ) && item->Layers() == startItem->Layers() )",
          "    std::vector<ITEM*> coupledBySerial( coupledItems.begin(), coupledItems.end() );\n"
          "    std::sort( coupledBySerial.begin(), coupledBySerial.end(),\n"
          "               []( const ITEM* a, const ITEM* b ) { return a->Serial() < b->Serial(); } );\n"
          "\n"
          "    for( ITEM* item : coupledBySerial ) // (kicad-reference)\n"
          "    {\n"
          "        if( item->OfKind( ITEM::SEGMENT_T | ITEM::ARC_T ) && item->Layers() == startItem->Layers() )")

    patch(f"{router}/pns_topology.cpp",
          "        for( ITEM* link : linksToTest )\n"
          "            findNItem( link );",
          "        std::vector<ITEM*> linksBySerial( linksToTest.begin(), linksToTest.end() );\n"
          "        std::sort( linksBySerial.begin(), linksBySerial.end(),\n"
          "                   []( const ITEM* a, const ITEM* b ) { return a->Serial() < b->Serial(); } );\n"
          "\n"
          "        for( ITEM* link : linksBySerial ) // (kicad-reference)\n"
          "            findNItem( link );")

    # a length tuning's net class, none if the track it starts on has no BOARD_ITEM behind it
    for placer in ("pns_meander_placer.cpp", "pns_dp_meander_placer.cpp", "pns_meander_skew_placer.cpp"):
        patch(f"{router}/{placer}",
              "    m_netClass = conItem->GetEffectiveNetClass();",
              "    m_netClass = conItem ? conItem->GetEffectiveNetClass() : nullptr; // (kicad-reference)")

    # the dot product of an arc drag's stub direction, which overflows its ints, wrapped round as KiCad's builds wrap it
    patch(f"{router}/pns_dragger.cpp",
          "            if( perp.x * toMid.x + perp.y * toMid.y > 0 )",
          "            if( (int) ( (unsigned) perp.x * (unsigned) toMid.x\n"
          "                        + (unsigned) perp.y * (unsigned) toMid.y ) > 0 )")

    # the world's joints, as virtual vias are made for them, in the order of their places (then nets and layers)
    patch(f"{router}/pns_node.cpp",
          "void NODE::FixupVirtualVias()\n{",
          "/// A node's joints by place, net and layer (kicad-reference)\n"
          "template <class MAP>\n"
          "static std::vector<const JOINT*> jointsByPlace( const MAP& aJoints )\n"
          "{\n"
          "    std::vector<const JOINT*> joints;\n"
          "\n"
          "    for( const auto& jointPair : aJoints )\n"
          "        joints.push_back( &jointPair.second );\n"
          "\n"
          "    std::sort( joints.begin(), joints.end(),\n"
          "               []( const JOINT* a, const JOINT* b )\n"
          "               {\n"
          "                   if( a->Pos().x != b->Pos().x )\n"
          "                       return a->Pos().x < b->Pos().x;\n"
          "\n"
          "                   if( a->Pos().y != b->Pos().y )\n"
          "                       return a->Pos().y < b->Pos().y;\n"
          "\n"
          "                   if( a->Net() != b->Net() )\n"
          "                       return std::less<NET_HANDLE>()( a->Net(), b->Net() );\n"
          "\n"
          "                   return a->Layers().Start() < b->Layers().Start();\n"
          "               } );\n"
          "\n"
          "    return joints;\n"
          "}\n"
          "\n"
          "\n"
          "void NODE::FixupVirtualVias()\n{")

    patch(f"{router}/pns_node.cpp",
          "    for( auto& jointPair : m_joints )\n"
          "    {\n"
          "        JOINT joint = jointPair.second;\n",
          "    for( const JOINT* placedJoint : jointsByPlace( m_joints ) )\n"
          "    {\n"
          "        JOINT joint = *placedJoint;\n")

    patch(f"{router}/pns_node.cpp",
          "        const SEGMENT s( *aLine, aLine->CLine().CSegment( i ) );\n"
          "        QueryColliding( &s, obstacleSet, aOpts );\n",
          "        s.emplace( *aLine, aLine->CLine().CSegment( i ) );\n"
          "        QueryColliding( &*s, obstacleSet, aOpts );\n")

    patch(f"{router}/pns_node.cpp",
          "    OBSTACLES                 obstacleSet;\n"
          "\n"
          "    for( int i = 0; i < aLine->CLine().SegmentCount(); i++ )\n",
          "    OBSTACLES                 obstacleSet;\n"
          "    std::optional<SEGMENT>    s; // (kicad-reference) each segment in the memory of the last, kept\n"
          "\n"
          "    for( int i = 0; i < aLine->CLine().SegmentCount(); i++ )\n")

    # a footprint's drag: its pads and the tracks it moves whole in the order they were made, the joints of the tracks
    # ending in a pad's hull in the order of their places (then nets and layers)
    patch(f"{router}/pns_component_dragger.cpp",
          "namespace PNS\n{",
          "namespace PNS\n{\n"
          "\n"
          "/// The items of a set in the order they were made (kicad-reference)\n"
          "template <class SET>\n"
          "static std::vector<typename SET::value_type> bySerial( const SET& aSet )\n"
          "{\n"
          "    std::vector<typename SET::value_type> items( aSet.begin(), aSet.end() );\n"
          "    std::sort( items.begin(), items.end(),\n"
          "               []( const ITEM* a, const ITEM* b ) { return a->Serial() < b->Serial(); } );\n"
          "    return items;\n"
          "}\n")

    patch(f"{router}/pns_component_dragger.cpp",
          "        m_world->QueryJoints( solid->Hull().BBox(), extraJoints, solid->Layers(),\n"
          "                              ITEM::SEGMENT_T | ITEM::ARC_T );\n",
          "        m_world->QueryJoints( solid->Hull().BBox(), extraJoints, solid->Layers(),\n"
          "                              ITEM::SEGMENT_T | ITEM::ARC_T );\n"
          "\n"
          "        // (kicad-reference: by place, net and layer, not in the order of the hash map of joints)\n"
          "        std::sort( extraJoints.begin(), extraJoints.end(),\n"
          "                   []( const JOINT* a, const JOINT* b )\n"
          "                   {\n"
          "                       if( a->Pos().x != b->Pos().x )\n"
          "                           return a->Pos().x < b->Pos().x;\n"
          "\n"
          "                       if( a->Pos().y != b->Pos().y )\n"
          "                           return a->Pos().y < b->Pos().y;\n"
          "\n"
          "                       if( a->Net() != b->Net() )\n"
          "                           return std::less<NET_HANDLE>()( a->Net(), b->Net() );\n"
          "\n"
          "                       return a->Layers().Start() < b->Layers().Start();\n"
          "                   } );\n")

    patch(f"{router}/pns_component_dragger.cpp",
          "    for( SOLID* s : m_solids )\n",
          "    for( SOLID* s : bySerial( m_solids ) ) // (kicad-reference)\n")

    patch(f"{router}/pns_component_dragger.cpp",
          "    for( ITEM* item : m_fixedItems )\n",
          "    for( ITEM* item : bySerial( m_fixedItems ) ) // (kicad-reference)\n")

    patch(f"{src}/pcb_calculator/transline/transline.cpp",
          "    wxColour wxcol = wxSystemSettings::GetColour( wxSYS_COLOUR_WINDOW );\n"
          "    okCol          = KIGFX::COLOR4D( wxcol );\n"
          "    okCol.r        = wxcol.Red() / 255.0;\n"
          "    okCol.g        = wxcol.Green() / 255.0;\n"
          "    okCol.b        = wxcol.Blue() / 255.0;\n",
          "    // (kicad-reference: no desktop to ask for its window colour)\n")


if __name__ == "__main__":
    main()
