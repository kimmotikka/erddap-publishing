# Publishing glider OG1 NetCDF on ERDDAP

See [USER_GUIDE_glider.md](USER_GUIDE_glider.md). Short version:

```
fmi/glider_publish.sh status     # what exists / what is selected in fmi/publish.yaml
# edit fmi/publish.yaml
fmi/glider_publish.sh update     # dry run, confirm, upload, wait until ERDDAP serves it
fmi/glider_publish.sh server     # what ocean-erddap.fmi.fi has now
```
