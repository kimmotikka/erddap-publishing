#!/usr/bin/env bash
# Replace the NetCDF file of an existing ERDDAP dataset (after QC revisions) without touching
# datasets.xml, then flag the dataset for reload and wait until ERDDAP serves the new file.
#
# glider_publish.sh update does the same for changed files and also regenerates the XML.
# Use this script when only the data changed and you want an md5 check, a variable check
# against the served file, a per-file backup and --rollback, without touching datasets.xml
# or publish.yaml. Uploads keep the local mtime, so a later glider_publish.sh update sees
# the file as unchanged.
#
#   erddap_update_nc.sh [options] MISSION|FILE.nc [MISSION|FILE.nc ...]
#
#   MISSION    e.g. BS20251 -> local  $NC_ROOT/BS20251/L0/*_L0.nc
#                              ERDDAP datasetID BS20251_L0
#   FILE.nc    a file under <MISSION>/<LEVEL>/ (mission and level are taken from its path)
#
# Options
#   -n, --dry-run     run all checks, show what would happen, change nothing
#   -l, --level LVL   product level / datasetID suffix (default L0)
#   -r, --root DIR    local OG1 root (default /Users/tikkak/data/glider/nc_og1)
#   -f, --force       upload even if the variable list differs from the served file
#       --no-wait     do not wait for ERDDAP to reload
#       --timeout S   seconds to wait for the reload (default 600)
#       --keep N      backups kept per dataset on the server (default 3)
#       --rollback    put the newest server-side backup back in place (and flag)
#   -h, --help
#
# What it does, per dataset
#   1. reads <fileDir> and <fileNameRegex> of the dataset from datasets.xml on the server;
#      the local file name must match the regex (so the XML need not change)
#   2. compares variable declarations (ncdump -h) of the local and the served file:
#      a variable missing locally aborts (ERDDAP would fail to load); extra ones only warn
#   3. skips the dataset if the checksums are equal
#   4. uploads to a hidden temp name in the same folder, checks the md5 on the server,
#      hard-links the old file into ~/erddap_backups/<datasetID>/ and renames the new one
#      into place (atomic: ERDDAP never sees a half-written file)
#   5. touches erddap/data/flag/<datasetID> and polls the server's local ERDDAP
#      (/files/<datasetID>/.csv) until the new size/time shows, then prints
#      date_modified and time_coverage_end from the dataset info
set -euo pipefail

HOST=${ERDDAP_SSH_HOST:-erddap-service}
REMOTE_BASE=${ERDDAP_REMOTE_BASE:-/home/erddap/erddap-gold-standard}  # holds docker-compose.yml
CONTAINER_DATASETS=/datasets           # docker-compose: ./datasets:/datasets
LOCAL_ERDDAP=http://127.0.0.1:8080/erddap
BACKUP_DIR='$HOME/erddap_backups'      # expanded on the server

NC_ROOT=/Users/tikkak/data/glider/nc_og1
LEVEL=L0
DRY=0 FORCE=0 WAIT=1 TIMEOUT=600 KEEP=3 ROLLBACK=0
ARGS=()

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit "${1:-0}"; }

while [[ $# -gt 0 ]]; do
  case $1 in
    -n|--dry-run) DRY=1 ;;
    -l|--level) LEVEL=$2; shift ;;
    -r|--root) NC_ROOT=$2; shift ;;
    -f|--force) FORCE=1 ;;
    --no-wait) WAIT=0 ;;
    --timeout) TIMEOUT=$2; shift ;;
    --keep) KEEP=$2; shift ;;
    --rollback) ROLLBACK=1 ;;
    -h|--help) usage 0 ;;
    -*) echo "unknown option $1" >&2; usage 2 ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done
[[ ${#ARGS[@]} -gt 0 ]] || usage 2

# one SSH connection for all steps
CTL=$(mktemp -u "${TMPDIR:-/tmp}/erddap_ssh.XXXXXX")
SSH_OPTS=(-o BatchMode=yes -o LogLevel=ERROR -o ControlMaster=auto -o "ControlPath=$CTL" -o ControlPersist=120)
trap 'ssh "${SSH_OPTS[@]}" -O exit "$HOST" 2>/dev/null || true' EXIT
rsh() { ssh "${SSH_OPTS[@]}" "$HOST" "$@" 2>&1 | grep -v -E '^\*\* ' || return "${PIPESTATUS[0]}"; }

say()  { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; return 1; }
md5_local() { if command -v md5 >/dev/null; then md5 -q "$1"; else md5sum "$1" | cut -d' ' -f1; fi; }
# "type NAME(dims) ;" lines of an ncdump -h header (no lengths, so a longer record is fine)
vardecls() { awk '/^variables:/{v=1; next} /^\/\/ global|^data:/{v=0}
  v && /^[[:space:]]+[a-z0-9]+ [A-Za-z_][A-Za-z0-9_]* ?(\(|;)/ {sub(/^[[:space:]]+/, ""); print}' | sort; }

# fileDir and fileNameRegex of a dataset from datasets.xml on the server
dataset_conf() {
  rsh "awk -v id='$1' '
    index(\$0, \"datasetID=\\\"\" id \"\\\"\") {on=1}
    on && /<fileDir>/       {gsub(/.*<fileDir>|<\\/fileDir>.*/, \"\"); print \"DIR \" \$0}
    on && /<fileNameRegex>/ {gsub(/.*<fileNameRegex>|<\\/fileNameRegex>.*/, \"\"); print \"RE \" \$0}
    on && /<\\/dataset>/ {exit}' '$REMOTE_BASE/erddap/content/datasets.xml'"
}

wait_reload() {  # id name expected_size
  local id=$1 name=$2 size=$3 t0=$SECONDS line
  say "  waiting for ERDDAP to reload $id (up to ${TIMEOUT}s) ..."
  while (( SECONDS - t0 < TIMEOUT )); do
    line=$(rsh "curl -s -m 20 '$LOCAL_ERDDAP/files/$id/.csv'" | grep -F "$name," || true)
    if [[ $(cut -d, -f3 <<<"$line") == "$size" ]] && ! rsh "test -e '$REMOTE_BASE/erddap/data/flag/$id'"; then
      say "  reloaded after $((SECONDS - t0))s"
      rsh "curl -s -m 20 '$LOCAL_ERDDAP/info/$id/index.csv'" \
        | grep -E 'NC_GLOBAL,(date_modified|time_coverage_start|time_coverage_end),' \
        | awk -F, '{printf "    %-20s %s\n", $3, $5}'
      return 0
    fi
    sleep 10
  done
  warn "$id: ERDDAP has not shown the new file after ${TIMEOUT}s; check $REMOTE_BASE/erddap/data/logs/log.txt"
  return 1
}

update_one() {
  local arg=$1 mission level=$LEVEL local_nc
  if [[ $arg == *.nc ]]; then
    [[ -f $arg ]] || { die "no such file: $arg"; return 1; }
    local_nc=$(cd "$(dirname "$arg")" && pwd)/$(basename "$arg")
    level=$(basename "$(dirname "$local_nc")")
    mission=$(basename "$(dirname "$(dirname "$local_nc")")")
  else
    mission=$arg
    local files=("$NC_ROOT/$mission/$level"/*_"$level".nc)
    [[ -e ${files[0]} ]] || { die "$mission: no $NC_ROOT/$mission/$level/*_$level.nc"; return 1; }
    [[ ${#files[@]} -eq 1 ]] || { die "$mission: more than one *_$level.nc in $NC_ROOT/$mission/$level; give the file"; return 1; }
    local_nc=${files[0]}
  fi
  local id=${mission}_${level} name
  name=$(basename "$local_nc")
  say "== $id"

  local conf dir re
  conf=$(dataset_conf "$id")
  dir=$(sed -n 's/^DIR //p' <<<"$conf"); re=$(sed -n 's/^RE //p' <<<"$conf")
  [[ -n $dir ]] || { die "$id: not in datasets.xml (adding a dataset needs a datasets.xml change)"; return 1; }
  [[ $dir == "$CONTAINER_DATASETS"/* ]] || { die "$id: fileDir $dir is not under $CONTAINER_DATASETS"; return 1; }
  local rdir=$REMOTE_BASE/datasets${dir#"$CONTAINER_DATASETS"}
  rdir=${rdir%/}
  local rfile=$rdir/$name backup_root="$BACKUP_DIR/$id"

  if (( ROLLBACK )); then
    local last
    last=$(rsh "ls -1t $backup_root/${name}.* 2>/dev/null | head -1") || true
    [[ -n $last ]] || { die "$id: no backup in ~/erddap_backups/$id"; return 1; }
    say "  restore $last -> $rfile"
    (( DRY )) && { say "  (dry run)"; return 0; }
    rsh "set -e; cp -p '$last' '$rdir/.$name.uploading'; mv -f '$rdir/.$name.uploading' '$rfile'; touch '$REMOTE_BASE/erddap/data/flag/$id'"
    (( WAIT )) && wait_reload "$id" "$name" "$(rsh "stat -c %s '$rfile'")"
    return 0
  fi

  # 1. the file name must be the one datasets.xml expects
  python3 -c 'import re,sys; sys.exit(0 if re.fullmatch(sys.argv[1], sys.argv[2]) else 1)' "$re" "$name" \
    || { die "$id: $name does not match fileNameRegex '$re' (would need a datasets.xml change)"; return 1; }
  say "  local : $local_nc ($(du -h "$local_nc" | cut -f1))"
  say "  server: $HOST:$rfile"

  # 2. same variables as the served file
  local lvars rvars
  lvars=$(ncdump -h "$local_nc" | vardecls) || { die "$id: ncdump cannot read $local_nc"; return 1; }
  if rsh "test -f '$rfile'"; then
    rvars=$(rsh "ncdump -h '$rfile'" | vardecls)
    local missing extra
    missing=$(comm -13 <(echo "$lvars") <(echo "$rvars"))
    extra=$(comm -23 <(echo "$lvars") <(echo "$rvars"))
    if [[ -n $extra ]]; then
      warn "$id: variables new or changed in the local file (not served without a datasets.xml change):"
      sed 's/^/      /' <<<"$extra" >&2
    fi
    if [[ -n $missing ]]; then
      warn "$id: variables of the served file missing or changed in the local file:"
      sed 's/^/      /' <<<"$missing" >&2
      (( FORCE )) || { die "$id: not uploading (ERDDAP may fail to load it); use --force to override"; return 1; }
    fi
    [[ -z $missing && -z $extra ]] && say "  variables: same $(wc -l <<<"$lvars" | tr -d ' ') declarations"
  else
    warn "$id: $rfile does not exist yet on the server"
  fi

  # 3. anything to do?
  local lmd5 rmd5
  lmd5=$(md5_local "$local_nc")
  rmd5=$(rsh "md5sum '$rfile' 2>/dev/null | cut -d' ' -f1") || true
  if [[ $lmd5 == "$rmd5" ]]; then say "  unchanged (md5 $lmd5), skipping"; return 0; fi
  say "  md5 local $lmd5, server ${rmd5:-none}"
  say "  local date_modified: $(ncdump -h "$local_nc" | sed -n 's/.*:date_modified = "\(.*\)".*/\1/p')"

  if (( DRY )); then
    say "  (dry run) would upload, back up the old file to ~/erddap_backups/$id/, and flag $id"
    return 0
  fi

  # 4. upload, verify, swap
  local tmp=$rdir/.$name.uploading ts
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  say "  uploading ..."
  scp -q -p "${SSH_OPTS[@]}" "$local_nc" "$HOST:$tmp"   # -p keeps mtime: glider_publish.sh compares size+mtime
  rmd5=$(rsh "md5sum '$tmp' | cut -d' ' -f1")
  [[ $rmd5 == "$lmd5" ]] || { rsh "rm -f '$tmp'"; die "$id: md5 mismatch after upload ($rmd5), nothing replaced"; return 1; }
  rsh "set -e
    chmod 644 '$tmp'
    mkdir -p $backup_root
    if [ -f '$rfile' ]; then ln '$rfile' $backup_root/'$name.$ts' 2>/dev/null || cp -p '$rfile' $backup_root/'$name.$ts'; fi
    mv -f '$tmp' '$rfile'
    ls -1t $backup_root/'$name'.* 2>/dev/null | tail -n +$((KEEP + 1)) | xargs -r rm -f
    touch '$REMOTE_BASE/erddap/data/flag/$id'"
  say "  replaced; old file kept as ~/erddap_backups/$id/$name.$ts; flag set"

  # 5. wait for ERDDAP
  (( WAIT )) && wait_reload "$id" "$name" "$(stat -f %z "$local_nc" 2>/dev/null || stat -c %s "$local_nc")"
  return 0
}

rc=0
for a in "${ARGS[@]}"; do update_one "$a" || rc=1; done
exit $rc
