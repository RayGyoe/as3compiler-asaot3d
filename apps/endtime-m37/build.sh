#!/usr/bin/env bash
#
# build.sh -- this demo's entry point. The implementation is shared:
#   ../../tools/build-demo.sh
#
#   ./build.sh              # AOT (default): .as -> C -> native executable
#   ./build.sh aot --run    # build, then launch the native executable
#
# This demo REQUIRES `features` (native-shader): every material -- the black
# hole, accretion disk, photon ring, jets, the 30k Keplerian sand billboards,
# the gold clock relics and the whole HDR bloom chain -- is author-written
# GLSL ES 3.00 on the native channel (src/EndShaders.as). There is NO AGAL
# fallback: without the feature RendererFactory.hasNativeChannel() is false
# and EndTimeM37 THROWS at startup. The AIR arm does not run this demo
# (build_air never reads `features`).

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$HERE/../../tools/build-demo.sh" "$HERE" "$@"