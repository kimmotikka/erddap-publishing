#!/bin/bash
# Publish glider OG1 files listed in fmi/publish.yaml on ERDDAP.  See fmi/USER_GUIDE_glider.md.
#
#   fmi/glider_publish.sh status            # missions x levels on disk and selected
#   fmi/glider_publish.sh server            # what ocean-erddap.fmi.fi has now
#   fmi/glider_publish.sh update            # preview, ask, upload, wait until ERDDAP serves it
#   fmi/glider_publish.sh update local      # same against the local docker ERDDAP
#   fmi/glider_publish.sh check             # does the server serve the selected files?
set -euo pipefail

PY=${PY:-/opt/forge/mf3/envs/og1/bin/python}    # needs netCDF4 + PyYAML
TOOL="$(cd "$(dirname "$0")" && pwd)/erddap_publish.py"
cmd=${1:-help}
target=${2:-remote}

case "$cmd" in
  status)
    "$PY" "$TOOL" status ;;
  server|check)
    "$PY" "$TOOL" "$cmd" --target "$target" ;;
  update)
    rc=0; "$PY" "$TOOL" push --target "$target" --dry-run || rc=$?
    [[ $rc == 3 ]] && exit 0           # already up to date
    [[ $rc == 0 ]] || exit $rc
    read -r -p "Apply these changes to $target? [y/N] " ok
    [[ "$ok" == [yY]* ]] || { echo "nothing changed"; exit 0; }
    "$PY" "$TOOL" push --target "$target"
    echo "waiting for ERDDAP to reload (up to 10 min) ..."
    "$PY" "$TOOL" check --target "$target" --wait 600 ;;
  *)
    sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
