# erddap-publishing

Tools for publishing FMI glider data (OG1 NetCDF) on the FMI ERDDAP server
<https://ocean-erddap.fmi.fi/erddap>.

For each selected mission and processing level, the tools:

- check the file's metadata,
- generate the ERDDAP dataset XML from the file headers,
- upload the file over SSH,
- update only their own block in the server's `datasets.xml`,
- flag the dataset for reload and wait until ERDDAP serves it.

Missions or levels you deselect are removed from the server the same way.

```
~/data/glider/nc_og1/<MISSION>/<level dir>/*.nc     OG1 files (data_mode "P")
            │   publish.yaml / missions_L0.txt       what to publish
            ▼
glider_publish.sh update                             check, dry run, confirm, upload, reload, wait
            ▼
erddap-service:/home/erddap/erddap-gold-standard/
    datasets/gliderdata/og1/<datasetID>/<file>.nc
    erddap/content/datasets.xml                      (only the fmi-glider-og1 block)
```

## Setup

The tools live in the `fmi/` folder of a checkout of
[ioos/erddap-gold-standard](https://github.com/ioos/erddap-gold-standard), the docker setup
the server runs on. That checkout is also used for local testing.

```bash
git clone https://github.com/ioos/erddap-gold-standard ~/sw/erddap-gold-standard
git clone git@github.com:kimmotikka/erddap-publishing.git ~/sw/erddap-gold-standard/fmi
```

Requirements:

- Python with `netCDF4` and `PyYAML`. The default is `/opt/forge/mf3/envs/og1/bin/python`; set
  `PY=/path/to/python` to use another one.
- An SSH alias `erddap-service` for `erddap@ocean-erddap.fmi.fi` in `~/.ssh/config`. Test it
  with `ssh erddap-service true`.
- Optional: a local test ERDDAP. Start it with `docker compose up -d` in
  `~/sw/erddap-gold-standard`; it serves <http://localhost:8080/erddap>.

Paths to the data and the server are set in [publish.yaml](publish.yaml) (`source`, `targets`).

Run all commands from `~/sw/erddap-gold-standard`.

## Publish the L0 files: comment missions in a list

```bash
fmi/glider_publish_L0.sh list      # once: writes fmi/missions_L0.txt with every mission that has an L0 file
# edit fmi/missions_L0.txt: put # in front of missions you do not want
fmi/glider_publish_L0.sh           # publish exactly the uncommented missions as <MISSION>_L0
fmi/glider_publish_L0.sh delete    # remove all glider datasets and files from the server
```

- Each mission's L0 file is `nc_og1/<MISSION>/L0/unit_*_P_L0.nc`.
- The script rewrites the `missions:` block of `publish.yaml` and keeps the old copy as
  `publish.yaml.bak_<time>`. It then runs `glider_publish.sh update`.
- Anything on the server that is not in the list is removed.
- Add `local` to any of these commands to use the local docker ERDDAP.

## Publish any level: edit publish.yaml

```yaml
missions:
  BS20262:
    levels: [raw, L1]     # dataset IDs BS20262_raw, BS20262_L1
    primary: L1           # also publish L1 as plain "BS20262" (the mission web_link)
    hide: [raw]           # optional: keep defined but offline (active="false")
    file: "unit_*.nc"     # optional: pick one file if a level folder holds several
```

| level | folder under `nc_og1/<MISSION>/` | ERDDAP type |
|---|---|---|
| `raw` | `L0-raw` | Trajectory, full-resolution raw timeseries |
| `L0` | `L0-timeseries` or `L0` | Trajectory, automatic QC |
| `L1` | `L1-timeseries` or `L1` | Trajectory, QC flags |
| `profiles` | `L1-profiles` | TrajectoryProfile, binned profiles |
| `grid` | `L1-gridfiles` or `L1-grid` | gridded section |

```bash
fmi/glider_publish.sh status           # missions x levels: * published, h hidden, - available
fmi/glider_publish.sh update           # dry run, ask y/N, upload, wait until ERDDAP serves it
fmi/glider_publish.sh update local     # the same against the local docker ERDDAP
fmi/glider_publish.sh server           # datasets.xml entries, loaded datasets, files, free disk
fmi/glider_publish.sh check            # does the server serve exactly the selected files?
```

Every file must have the global attributes `deployment_id` (the mission code), `title` and
`data_mode = "P"`, and a `TIME` variable. The run stops before uploading if one is missing.

## Good to know

- **Read the dry run before you answer `y`.** It lists every server file that will be deleted
  and the upload size.
- **Keep the terminal open until the run finishes.** A large L0 upload takes 15+ minutes.
  If a second run starts while the first is still uploading, the two clash on the temporary
  `.part` file. If that happens, check with `server`, then run `update` again.
- Only changed files are uploaded, based on size and modification time. Uploads go to
  `<name>.part` and are renamed when complete, so ERDDAP never reads a half-copied file.
- Hand-made datasets in `datasets.xml` are never touched. On the server, `datasets.xml` is
  backed up as `datasets.xml.bak_<time>` before every change.
- From the FMI desktop the server is reached at `http://ocean-erddap.fmi.fi:8080`, because
  https times out there.

## Files

| file | what |
|---|---|
| [glider_publish.sh](glider_publish.sh) | main commands: `status`, `update`, `server`, `check` |
| [erddap_update_nc.sh](erddap_update_nc.sh) | replace only the NetCDF file of an existing dataset (after QC revisions); md5 + variable check, backup, `--rollback` |
| [glider_publish_L0.sh](glider_publish_L0.sh) | L0 publishing from a mission list, and `delete` |
| [erddap_publish.py](erddap_publish.py) | the implementation (XML generation, upload, checks) |
| [publish.yaml](publish.yaml) | data/server paths and the mission selection |
| [missions_L0.txt](missions_L0.txt) | mission list for `glider_publish_L0.sh` |
| [USER_GUIDE_glider.md](USER_GUIDE_glider.md) | full guide: reprocessed files, hiding/removing, troubleshooting, rollback |

Not in git: `.state_*.json` (what was last pushed, per machine), `datasets.d/` (generated
XML for review), `publish.yaml.bak_*`.
