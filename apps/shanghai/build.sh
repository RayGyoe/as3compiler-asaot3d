#!/usr/bin/env bash
# build.sh -- Shanghai city demo (native AOT primary, web kept compatible).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"

# On Windows Git Bash without native-symlink privilege, `ln -sfn` deep-copies into an
# existing real directory ($SELF_DIR/assets/assets) and exits 1. Keep $HERE/assets as a
# clean NTFS directory junction to repo assets/ (junction rmdir never deletes target).
drop_assets() {
  if [ -e "$HERE/assets" ]; then
    cmd //c rmdir "$(cygpath -w "$HERE/assets")" >/dev/null 2>&1 || true
    if [ -e "$HERE/assets" ]; then rm -rf "$HERE/assets"; fi
  fi
}

drop_assets
set +e
"$HERE/../../tools/build-demo.sh" "$HERE" "$@"
RC=$?
set -e
drop_assets
cmd //c mklink //J "$(cygpath -w "$HERE/assets")" "$(cygpath -w "$REPO_ROOT/assets")" >/dev/null 2>&1 || true
exit $RC
