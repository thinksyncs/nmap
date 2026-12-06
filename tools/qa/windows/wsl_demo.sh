#!/bin/bash
# Guest-side, unprivileged. Companion ssh_probe.py lives beside this script.
set -eu -o pipefail
umask 077
[[ $# == 3 ]] || { echo 'usage: wsl_demo.sh ZIP INSTALL_SH RESULTS_DIRECTORY' >&2; exit 2; }
zip=$(realpath -- "$1")
installer=$(realpath -- "$2")
qa=$(cd -- "$(dirname -- "$0")" && pwd -P)
mkdir -p -- "$3"
out=$(cd -- "$3" && pwd -P)
[[ ! -e "$out/summary.json" ]] || { echo 'summary already exists' >&2; exit 2; }
scratch=$(mktemp -d /tmp/wsl-readme-demo.XXXXXXXX)
app_pid= proxy_pid=
stage=inputs
http=not_run ssh=not_run
finish() {
    rc=$?
    trap - EXIT INT HUP TERM
    for pid in "$proxy_pid" "$app_pid"; do
        if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
    done
    cd "$scratch"
    python3 - "$out" "$stage" "$http" "$ssh" "$rc" <<'PY'
import json, platform, sys
from pathlib import Path
out, stage, http, ssh, rc = sys.argv[1:]
full = Path("ssh/summary.json")
details = json.loads(full.read_text()) if full.is_file() else {}
result = {"outcome": "pass" if rc == "0" else "fail", "stage": stage,
          "kernel": platform.release(), "platform": platform.system(),
          "distro": platform.freedesktop_os_release().get("PRETTY_NAME"), "python": platform.python_version(),
          "public_zip_sha256": "0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb",
          "http": {"outcome": http}, "ssh": details or {"outcome": ssh}}
if http == "pass":
    result["http"].update(status=200, server="BaseHTTP", body_hex="6f6b0a", via="released active Lua adapter")
with (Path(out) / "summary.json").open("x", encoding="utf-8") as f:
    json.dump(result, f, indent=2)
    f.write("\n")
print(f"Guest demo: {result['distro']}; HTTP={http}; registered SSH, key/pin rejection and persistent SFTP={ssh}", flush=True)
PY
    rm -rf -- "$scratch"
    exit "$rc"
}
trap finish EXIT
trap 'exit 1' INT HUP TERM
cd "$scratch"
cp -- "$zip" basehttp-demo.zip
cp -- "$installer" install.sh
printf '%s\n' \
    '0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb  basehttp-demo.zip' \
    'ac48154834b6539838b97ec827fba240a80745d30f4306acebbe8794834ba6a7  install.sh' | sha256sum -c -
export NETRC=/dev/null PIP_CONFIG_FILE=/dev/null PIP_CACHE_DIR="$scratch/pip-cache"
export PIP_INDEX_URL=https://pypi.org/simple PIP_ONLY_BINARY=:all: PIP_NO_INPUT=1 PIP_KEYRING_PROVIDER=disabled
export PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1
unset PYTHONPATH PYTHONHOME PIP_EXTRA_INDEX_URL PIP_FIND_LINKS PIP_TARGET PIP_USER SSH_AUTH_SOCK SSH_AGENT_PID SSH_ASKPASS SSLKEYLOGFILE TEST_NMAP TEST_NMAP_DATADIR
stage=install
bash ./install.sh --with-ssh "$scratch/demo" >install.log 2>&1 || { tail -12 install.log >&2; exit 1; }

stage=http_and_ssh
cd "$scratch/demo"
python3 -u camouflage/reference_app.py --port 0 --presentation basehttp >"$scratch/app.log" 2>&1 &
app_pid=$!
wait_for_line() {
    local pid=$1 log=$2 text=$3
    for ((i=0; i<600; i++)); do
        kill -0 "$pid" 2>/dev/null || { tail -8 "$log" >&2; return 1; }
        if grep -Fq "$text" "$log"; then return 0; fi
        sleep .1
    done
    echo "Timed out waiting for $text" >&2; return 1
}
http=fail
if wait_for_line "$app_pid" "$scratch/app.log" '127.0.0.1:'; then
    port=$(sed -nE 's/^Reference app \(basehttp\): 127\.0\.0\.1:([0-9]+)$/\1/p' "$scratch/app.log")
    python3 -u camouflage/adapter.py --listen-port 0 --backend-port "$port" --mode dionaea-sip --lua "$PWD/liblua/lua" >"$scratch/adapter.log" 2>&1 &
    proxy_pid=$!
    if wait_for_line "$proxy_pid" "$scratch/adapter.log" '"listen":'; then
        proxy_port=$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["listen"][1])' "$scratch/adapter.log")
        code=$(curl -q -sS --noproxy '*' --max-time 10 -D "$scratch/headers" -o "$scratch/body" -w '%{http_code}' "http://127.0.0.1:$proxy_port/health") || code=0
        if [[ $code == 200 ]] && tr -d '\r' <"$scratch/headers" | grep -Fxi 'Server: BaseHTTP' >/dev/null &&
            printf 'ok\n' | cmp -s - "$scratch/body"; then http=pass; fi
    fi
fi
mkdir "$scratch/ssh"
if .ssh-venv/bin/python -I -B "$qa/ssh_probe.py" "$PWD" "$scratch/ssh" >"$scratch/ssh.log" 2>&1; then
    ssh=pass
else
    ssh=fail
    tail -4 "$scratch/ssh.log" >&2
fi
stage=completed
[[ $http == pass && $ssh == pass ]]
