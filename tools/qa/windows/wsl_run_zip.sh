#!/bin/bash
set -euo pipefail
src=$1
work=/tmp/published-wsl-zip-check
install -d -m755 "$work"
for f in wsl_demo.sh ssh_probe.py basehttp-demo.zip install.sh; do install -m644 "$src/$f" "$work/$f"; done
install -d -m700 -o nobody -g nogroup "$work/results"
rc=0
runuser -u nobody -- timeout -k 3s 200s bash "$work/wsl_demo.sh" "$work/basehttp-demo.zip" "$work/install.sh" "$work/results" >"$work/demo.log" 2>&1 || rc=$?
if [[ -f "$work/results/summary.json" ]]; then
    python3 - "$work/results/summary.json" <<'PRINT'
import json,sys
with open(sys.argv[1]) as f:
    data=json.load(f)
print('::notice title=Debian on Windows ZIP results::'+json.dumps(data,separators=(',',':')).replace('%','%25'))
PRINT
fi
if [[ $rc != 0 ]]; then tail -18 "$work/demo.log"; fi
exit "$rc"
