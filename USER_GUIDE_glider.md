# Publishing glider data on ERDDAP: user guide

This guide covers putting **glider OG1 NetCDF files** on the FMI ERDDAP server
(<https://ocean-erddap.fmi.fi/erddap>). Buoy data will get its own section later.

```
~/data/glider/nc_og1/<MISSION>/<level dir>/*.nc     your OG1 files (data_mode "P")
            │
            │  fmi/publish.yaml      which missions and levels to publish
            ▼
fmi/glider_publish.sh update         checks files, previews, uploads, reloads, waits
            │
            ▼
erddap-service:/home/erddap/erddap-gold-standard/
    datasets/gliderdata/og1/<datasetID>/<file>.nc        (seen in the container as /datasets/...)
    erddap/content/datasets.xml                          (only the fmi-glider-og1 block is written)
    erddap/data/flag/<datasetID>                         (tells ERDDAP to reload just that dataset)
```

## 1. One-time setup

| What | How to check |
|---|---|
| Python with netCDF4 and PyYAML | `/opt/forge/mf3/envs/og1/bin/python -c "import netCDF4, yaml"` (other env: `export PY=/path/to/python`) |
| SSH alias `erddap-service` → `erddap@ocean-erddap.fmi.fi` in `~/.ssh/config` | `ssh erddap-service true` |
| Optional local test ERDDAP | `cd ~/sw/erddap-gold-standard && docker compose up -d` → <http://localhost:8080/erddap> |

All commands below are run from `~/sw/erddap-gold-standard`.

## 2. Publish a new mission

1. **Make the OG1 files.** Put one `.nc` file per level under `~/data/glider/nc_og1/<MISSION>/`:

   | level in publish.yaml | directory | ERDDAP type |
   |---|---|---|
   | `raw` | `L0-raw` | Trajectory, full-resolution raw timeseries |
   | `L0` | `L0-timeseries` or `L0` | Trajectory, automatic QC |
   | `L1` | `L1-timeseries` or `L1` | Trajectory, QC flags (+ corrections) |
   | `profiles` | `L1-profiles` | TrajectoryProfile, binned profiles |
   | `grid` | `L1-gridfiles` or `L1-grid` | gridded section |

   Each file needs the global attributes `deployment_id` (= mission code, e.g. `BS20262`),
   `title`, and `data_mode = "P"`, plus a `TIME` variable. The script checks these before
   it uploads anything.

2. **See what is available:**

   ```bash
   fmi/glider_publish.sh status
   ```

   `*` = published, `h` = hidden, `-` = file exists but not selected.

3. **Select it** in [publish.yaml](publish.yaml):

   ```yaml
   missions:
     BS20262:
       levels: [raw, L1]     # dataset IDs BS20262_raw, BS20262_L1
       primary: L1           # also publish L1 as plain "BS20262"
   ```

   `primary` matters because the mission's `web_link` in the mission database points at
   `https://ocean-erddap.fmi.fi/erddap/tabledap/<MISSION>.html`. On the server the primary
   dataset is a hard link to the level file, so it takes no extra disk space.

   If a level directory holds several `.nc` files, choose one with `file: "<glob>"`.

4. **(Optional) try it locally first:**

   ```bash
   fmi/glider_publish.sh update local
   ```

5. **Publish on the server:**

   ```bash
   fmi/glider_publish.sh update
   ```

   This runs in three steps:
   - a **dry run** lists what would be added, changed or removed, the upload size and the free
     disk space on the server. Nothing has changed yet.
   - you answer `y` to go ahead (anything else stops with nothing changed).
   - it uploads, updates `datasets.xml`, flags the changed datasets and waits (up to 10 min)
     until ERDDAP serves the new file for each one. It ends with `OK <url>` per dataset.

## 3. Replace a file with a reprocessed version

Overwrite the file in `nc_og1/<MISSION>/<level dir>/` (same or new name, one file per
directory), then run `fmi/glider_publish.sh update`. Files whose size or modification time
changed are uploaded again. Uploads go to `<name>.part` and are then renamed, so ERDDAP never
reads a half-copied file. Unchanged datasets are not reloaded.

**Data-only replacement, same variables:** `fmi/erddap_update_nc.sh MISSION ...` swaps just
the NetCDF file of an existing `<MISSION>_L0` dataset and leaves `datasets.xml` alone. It
checks the name against `fileNameRegex`, compares the variable list with the served file
(a missing variable stops it, a new one only warns), skips files whose md5 is unchanged,
keeps the old file in `~/erddap_backups/<datasetID>/` on the server, flags the dataset and
waits until ERDDAP serves the new file. `-n` is a dry run; `--rollback MISSION` restores the
last backup. A new variable (warning) needs `glider_publish.sh update` to reach the XML.

## 4. Take a dataset offline or remove it

| Goal | Edit publish.yaml | Effect after `update` |
|---|---|---|
| Hide temporarily | `hide: [L1]` under the mission | entry stays with `active="false"`, file stays, ERDDAP drops it |
| Remove a level | delete it from `levels:` | entry and server file are deleted |
| Remove a mission | delete the mission block | all its entries and files are deleted |

The dry run lists every server file that would be deleted. Read that list before you answer `y`.
Removed datasets should disappear from ERDDAP at its next full reload (~15 min). Confirm with
`fmi/glider_publish.sh server`. If one is still listed under "loaded in ERDDAP", the safe way is
two steps: hide it first (`hide:`, `update`, wait until gone), then delete it from `levels:` and
`update` again.

## 5. Check the server

```bash
fmi/glider_publish.sh server     # datasets.xml entries, loaded datasets, files + free disk
fmi/glider_publish.sh check      # does ERDDAP serve exactly the selected files?
```

`check` result per dataset:
- `OK`: ERDDAP serves the same file name and size as your local file.
- `OLD FILE ... reload pending`: ERDDAP has not reloaded yet. Wait a minute and check again.
- `NOT LOADED`: ERDDAP rejected the dataset. Look up the reason in the server log:

  ```bash
  ssh erddap-service "docker exec erddap grep -n -A30 'constructing EDDTableFromFiles BS20262_L1' /erddapData/logs/log.txt | tail -60"

  The error usually comes a few lines after the `constructing` line (`ERROR`, `Exception`).
  ```

  Also see <https://ocean-erddap.fmi.fi/erddap/status.html> (the "Failed to load" list).
  Fix the file or its metadata, then run `update` again.

## 6. What the tool does and does not touch

- It writes only the block between `<!-- BEGIN fmi-glider-og1 ... -->` and
  `<!-- END fmi-glider-og1 -->` in `datasets.xml`, and only files under
  `datasets/gliderdata/og1/`. Hand-made datasets (buoys later) are left alone. If a
  hand-made entry already uses a dataset ID the tool wants, the run stops before uploading.
- Before every change it backs up `datasets.xml` on the server as
  `erddap/content/datasets.xml.bak_<time>`. To roll back:

  ```bash
  ssh erddap-service "docker exec erddap cp -p /usr/local/tomcat/content/erddap/datasets.xml.bak_<time> /usr/local/tomcat/content/erddap/datasets.xml"
  ```

- The XML it generates for each dataset is also saved locally in `fmi/datasets.d/` so you
  can review it.
- `fmi/.state_remote.json` / `.state_local.json` remember what was last pushed, so that
  only changed datasets are flagged for reload. If you delete them, the next `update` simply
  reloads everything.

## Command reference

`fmi/glider_publish.sh` is a thin wrapper around `fmi/erddap_publish.py`:

```
erddap_publish.py status                                   missions x levels
erddap_publish.py build                                    write fmi/datasets.d/*.xml only
erddap_publish.py push   --target local|remote [--dry-run] stage + datasets.xml + reload flags
erddap_publish.py check  --target local|remote [--wait S]  compare served files with local ones
erddap_publish.py server --target local|remote             what the server has
```

`ocean-erddap.fmi.fi` is reached over `http://...:8080` from the FMI desktop, because
https times out there. Public users use the https address.
