#!/usr/bin/env bash
#
# build.sh -- this demo's entry point. The implementation is shared:
#   ../../tools/build-demo.sh
#
#   ./build.sh              # AOT (default): .as -> C -> native executable
#   ./build.sh aot          # same, spelled out
#   ./build.sh air          # .as -> .swf via mxmlc, run with `adl`
#   ./build.sh aot --run    # build, then launch the native executable
#   ./build.sh air --run    # build, then launch under adl (blocks)
#
# This demo REQUIRES a `features` file (`native-shader`): every material --
# lit AND unlit -- is drawn through author-written GLSL ES 3.00 on the native
# channel (src/city/CityNative.as, CityShadow.as, CityReflection.as). There is
# NO AGAL fallback: without the feature, RendererFactory.hasNativeChannel() is
# false and NycM36 THROWS at startup ("the city has no AGAL fallback"). The
# AIR arm therefore no longer runs this demo -- build_air never reads
# `features`, so adl gets a channel-less build by design. The historical
# "delete the file for an AGAL A/B" recipe is retired (see README).
#
# Works from any cwd: both backends run with the repo root as their working
# directory, because the demos load assets by app:/ path.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$HERE/../../tools/build-demo.sh" "$HERE" "$@"