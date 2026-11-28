#!/bin/bash
# Publish L0 files of the missions listed in fmi/missions_L0.txt on ERDDAP, or delete them all.
#
#   fmi/glider_publish_L0.sh list      # write fmi/missions_L0.txt (all missions with an L0 file)
#   # edit fmi/missions_L0.txt: put # in front of missions you do not want
#   fmi/glider_publish_L0.sh           # publish exactly the uncommented missions
#   fmi/glider_publish_L0.sh delete    # remove all glider datasets + files from the server
#   add `local` to use the local docker ERDDAP instead of ocean-erddap.fmi.fi
#
# Publishing rewrites the missions: block of fmi/publish.yaml (old copy kept as
# publish.yaml.bak_<time>) and runs `glider_publish.sh update`: dry run, ask, then remove the
# datasets/files no longer listed, upload the new ones, wait until ERDDAP serves them.
# The file used is nc_og1/<MISSION>/L0/unit_*_P_L0.nc (older L0-timeseries/ folders are skipped).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CFG="$HERE/publish.yaml"
LIST="$HERE/missions_L0.txt"
PATTERN='unit_*_P_L0.nc'
source=$(sed -n 's/^source: *//p' "$CFG")
cmd=publish
target=remote
for a in "$@"; do
  case "$a" in
    list|delete|publish) cmd=$a ;;
    remote|local) target=$a ;;
    *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
  esac
done

l0_file() { find "$source/$1/L0" -maxdepth 1 -name "$PATTERN" 2>/dev/null; }

# replace the missions: block of publish.yaml with the given missions (none = delete all)
write_cfg() {
  cp -p "$CFG" "$CFG.bak_$(date +%Y%m%dT%H%M%S)"
  {
    sed '/^missions:/,$d' "$CFG"
    if (($#)); then
      echo 'missions:'
      for m; do printf '  %s:\n    levels: [L0]\n    file: "%s"\n' "$m" "$PATTERN"; done
    else
      echo 'missions: {}'
    fi
  } > "$CFG.new"
  mv "$CFG.new" "$CFG"
}

case "$cmd" in
  list)
    if [[ -f "$LIST" ]]; then
      echo "$LIST exists; delete it first to regenerate"; exit 1
    fi
    {
      echo "# Missions to publish as <MISSION>_L0 with fmi/glider_publish_L0.sh"
      echo "# Comment out (#) the ones you do not want."
      for d in "$source"/*/; do
        m=$(basename "$d")
        if [[ $(l0_file "$m" | wc -l) -eq 1 ]]; then echo "$m"; fi
      done
    } > "$LIST"
    echo "wrote $LIST:"; grep -v '^#' "$LIST" | paste -sd' ' - ;;

  publish)
    [[ -f "$LIST" ]] || { echo "no $LIST; run: $0 list" >&2; exit 1; }
    missions=()
    while read -r m _; do [[ -z "$m" || "$m" == \#* ]] || missions+=("$m"); done < "$LIST"
    ((${#missions[@]})) || { echo "no missions uncommented in $LIST (use '$0 delete' to remove all)" >&2; exit 1; }
    for m in "${missions[@]}"; do
      n=$(l0_file "$m" | wc -l | tr -d ' ')
      [[ $n == 1 ]] || { echo "$m: expected 1 $PATTERN in $source/$m/L0, found $n" >&2; exit 1; }
    done
    write_cfg "${missions[@]}"
    echo "publish.yaml: ${#missions[@]} missions, level L0: ${missions[*]}"
    exec "$HERE/glider_publish.sh" update "$target" ;;

  delete)
    write_cfg
    echo "publish.yaml: no missions -> every glider dataset is removed from $target"
    exec "$HERE/glider_publish.sh" update "$target" ;;
esac
