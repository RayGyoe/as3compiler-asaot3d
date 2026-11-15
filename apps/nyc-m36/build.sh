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
# This demo DOES ship a `features` file (`native-shader`): the city's lit
# materials are mirrored to author-written GLSL ES 3.00 (src/city/CityNative.as)
# and drawn through NativeShaderRenderer on the native channel; traffic, crowd,
# sky and billboards stay on AGAL. Deleting the file is the A/B -- the demo still
# builds and runs, CityNative.install() is simply never reached because
# RendererFactory.hasNativeChannel() is false, and the AGAL standard program
# draws everything (see README "原生通道" / native channel).
#
# Works from any cwd: both backends run with the repo root as their working
# directory, because the demos load assets by app:/ path.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$HERE/../../tools/build-demo.sh" "$HERE" "$@"