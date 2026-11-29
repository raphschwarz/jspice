#!/bin/sh
# Builds this folder's programs against KiCad's own code: KiCad 10.0.8's sources (libs/kimath, the PCB editor's
# router in pcbnew/router, the parts of common/ they use, and the transmission line calculations of common/ and of
# the PCB Calculator) fetched from KiCad's GitLab and compiled as they are.
# Needs a C++20 compiler, wxWidgets 3.2's headers and libraries, and Boost's and GLM's headers (on Ubuntu: g++,
# libwxgtk3.2-dev, libboost-dev, libglm-dev). KICAD_REFERENCE_BUILD is where the sources and objects go.
#
#   build.sh            builds kicad-geometry, kicad-router, kicad-clipper and kicad-transline, and writes
#                       Tests/KiCadRouterTests/Fixtures/kicad-geometry.json, kicad-clipper.json, kicad-arc-geometry.json
#                       and kicad-transline.json
#   build.sh 2000       ... with that many cases of each kind (75, 25, 25 and 60 for the fixtures; more to check more)
#
# KICAD_REFERENCE_ONLY=transline builds kicad-transline alone (and writes its cases alone), without the router's
# sources compiled.
#
# kicad-router reads a board and the routes to make on it, as JSON, and writes what KiCad's router does with them
# (scenes.py makes the boards the router tests use).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
version=10.0.8
work=${KICAD_REFERENCE_BUILD:-${TMPDIR:-/tmp}/kicad-reference}
src="$work/kicad-$version"
obj="$work/obj"
only=${KICAD_REFERENCE_ONLY:-}
mkdir -p "$src" "$obj"

for part in include libs/core libs/kimath libs/kiplatform common pcbnew thirdparty pcb_calculator; do
    name=$(echo "$part" | tr / -)
    if [ ! -e "$work/.have-$version-$name" ]; then
        echo "fetching KiCad $version's $part"
        curl -sSfL "https://gitlab.com/kicad/code/kicad/-/archive/$version/kicad-$version.tar.gz?path=$part" | tar xz -C "$work"
        cp -R "$work/kicad-$version-$name/." "$src/"
        rm -rf "$work/kicad-$version-$name"
        touch "$work/.have-$version-$name"
    fi
done

# config.h is made by KiCad's CMake; nothing here needs what it says
mkdir -p "$work/generated"
[ -e "$work/generated/config.h" ] || echo "#pragma once" > "$work/generated/config.h"

CXX=${CXX:-g++}
# (NDEBUG, as KiCad's release builds have it: its plain assertions compiled out, as in the KiCad its users run, which
# goes on where a debug build would stop, as when the shove drags a via's arc track)
flags="-std=c++20 -O1 -DNDEBUG -DUSINGZ -DFMT_HEADER_ONLY -I$work/generated -I$src/libs/kimath/include -I$src/libs/core/include
    -I$src/libs/kiplatform/include -I$src/include -I$src/common -I$src/pcbnew -I$src/pcbnew/router
    -I$src/thirdparty/clipper2/Clipper2Lib/include -I$src/thirdparty/rtree -I$src/thirdparty/nlohmann_json
    -I$src/thirdparty/dynamic_bitset -I$src/thirdparty/magic_enum -I$src/thirdparty/fmt/include
    -I$src/thirdparty/expected/include -I$src/thirdparty/thread-pool -I$src/thirdparty/delaunator $(wx-config --cxxflags)"

# Changes made to KiCad's sources here (patch.py says what and why): ties between obstacles broken by the order
# the items were made in, not their addresses, and a node's items as a branch copies them and the joints virtual
# vias are made for in an order of their own; a missing BOARD_ITEM asked nothing, or asked of router.cpp; KiCad's
# undefined behaviour reported. Those made before .patched-1 changed headers, so everything was compiled again after
# them; those since change a .cpp only, which is then newer than its object. (.patched-2 came with NDEBUG, which
# everything was compiled again for too, and .patched-3 with a copy's original's serial number, in pns_item.h.)
python3 "$here/patch.py" "$src"
[ -e "$work/.patched-2" ] || touch "$work/.patched-2"
[ -e "$work/.patched-3" ] || touch "$work/.patched-3"

# KiCad's geometry, its polygon clipper, its router (all but its glue to the PCB editor), and what they call of
# common/: advanced settings (their defaults), the router's settings, colours for its debug drawing, ids, units
sources=$(
    ls "$src"/libs/kimath/src/*.cpp "$src"/libs/kimath/src/geometry/*.cpp "$src"/libs/kimath/src/math/*.cpp
    ls "$src"/thirdparty/clipper2/Clipper2Lib/src/*.cpp
    ls "$src"/thirdparty/delaunator/delaunator.cpp
    ls "$src"/pcbnew/router/pns_*.cpp "$src"/pcbnew/router/time_limit.cpp | grep -v "pns_kicad_iface\|pns_tool_base"
    for f in advanced_config gal/color4d kiid eda_units origin_transforms thread_pool json_conversions locale_io \
             config_params trace_helpers settings/json_settings settings/nested_settings settings/parameters \
             settings/aui_settings settings/grid_settings settings/bom_settings; do
        echo "$src/common/$f.cpp"
    done
    echo "$here/stubs.cpp"
)

export CXX flags obj work
if [ "$only" != transline ]; then
echo "compiling $(echo "$sources" | wc -l) files"
echo "$sources" | xargs -P "$(nproc 2>/dev/null || sysctl -n hw.ncpu)" -I{} sh -c '
    o="$obj/$(echo "{}" | cksum | cut -d" " -f1)-$(basename "{}" .cpp).o"
    { [ "$o" -nt "{}" ] && [ "$o" -nt "$work/.patched-2" ] && [ "$o" -nt "$work/.patched-3" ]; } || $CXX $flags -c "{}" -o "$o"'
objects=$(echo "$sources" | while read -r f; do echo "$obj/$(echo "$f" | cksum | cut -d" " -f1)-$(basename "$f" .cpp).o"; done)

for program in geometry router clipper; do
    $CXX $flags -c "$here/$program.cpp" -o "$work/$program.o"
    # shellcheck disable=SC2086
    $CXX -o "$work/kicad-$program" "$work/$program.o" $objects $(wx-config --libs core,base,aui)
done
fi

# KiCad's transmission line calculations (common/transline_calculations) and its PCB Calculator's lines over them
# (pcb_calculator/transline: the base of them all, and the microstrip, the stripline, their coupled pairs and the
# coplanar waveguides), with transline.cpp as the dialog they read and write: a program of its own, as nothing else
# here has a dialog for them to call. HAVE_CMATH_ASINH, _ACOSH and _ATANH are what KiCad's own build finds and its
# precompiled headers bring into these files (KiCad's pcb_calculator calls the math library's acosh and atanh), so
# that these are the math library's here too, not the ones the files otherwise make for themselves.
tl_flags="$flags -I$src/pcb_calculator -DHAVE_CMATH_ASINH -DHAVE_CMATH_ACOSH -DHAVE_CMATH_ATANH"
tl_sources=$(
    ls "$src"/common/transline_calculations/*.cpp
    for f in transline microstrip c_microstrip stripline c_stripline coplanar; do
        echo "$src/pcb_calculator/transline/$f.cpp"
    done
)
tl_objects=$(echo "$tl_sources" | while read -r f; do
    o="$obj/transline-$(echo "$f" | cksum | cut -d" " -f1)-$(basename "$f" .cpp).o"
    # shellcheck disable=SC2086
    [ "$o" -nt "$f" ] || $CXX $tl_flags -c "$f" -o "$o"
    echo "$o"
done)
# shellcheck disable=SC2086
$CXX $tl_flags -c "$here/transline.cpp" -o "$work/transline.o"
# shellcheck disable=SC2086
$CXX -o "$work/kicad-transline" "$work/transline.o" $tl_objects $(wx-config --libs base)

fixtures="$here/../../Tests/KiCadRouterTests/Fixtures"
if [ $# -gt 0 ]; then
    # (KICAD_TRANSLINE_SEED: other lines than the fixture's, the same for the same seed)
    "$work/kicad-transline" "$1" ${KICAD_TRANSLINE_SEED:-} > "$work/kicad-transline-$1.json"
    echo "$work/kicad-transline-$1.json: run the tests with KICAD_TRANSLINE_REFERENCE set to it"
    [ "$only" != transline ] || exit 0
    "$work/kicad-geometry" "$1" > "$work/kicad-geometry-$1.json"
    echo "$work/kicad-geometry-$1.json: run the tests with KICAD_GEOMETRY_REFERENCE set to it"
    "$work/kicad-clipper" "$1" > "$work/kicad-clipper-$1.json"
    echo "$work/kicad-clipper-$1.json: run the tests with KICAD_CLIPPER_REFERENCE set to it"
    # (KiCad's own complaints about the indices its chains with arcs are asked for, which it answers, left out)
    "$work/kicad-geometry" --arcs "$1" > "$work/kicad-arc-geometry-$1.json" 2> /dev/null
    echo "$work/kicad-arc-geometry-$1.json: run the tests with KICAD_ARC_GEOMETRY_REFERENCE set to it"
else
    "$work/kicad-transline" 60 > "$fixtures/kicad-transline.json"
    echo "$fixtures/kicad-transline.json: $(wc -c < "$fixtures/kicad-transline.json") bytes"
    [ "$only" != transline ] || exit 0
    "$work/kicad-geometry" 75 > "$fixtures/kicad-geometry.json"
    "$work/kicad-clipper" 25 > "$fixtures/kicad-clipper.json"
    "$work/kicad-geometry" --arcs 25 > "$fixtures/kicad-arc-geometry.json" 2> /dev/null
    for fixture in kicad-geometry kicad-clipper kicad-arc-geometry; do
        echo "$fixtures/$fixture.json: $(wc -c < "$fixtures/$fixture.json") bytes"
    done
fi
