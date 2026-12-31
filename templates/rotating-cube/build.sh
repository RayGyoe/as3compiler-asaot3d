#!/usr/bin/env bash
# build.sh -- AOT by default; pass `air` for mxmlc/adl. Delegates to the shared script.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$HERE/../../tools/build-demo.sh" "$HERE" "$@"
