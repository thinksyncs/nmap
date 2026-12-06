#!/bin/bash
# Usage: bash smoke.sh NEW_RESULTS.json (Bash 3.2+, Python 3.10+ with venv).
set -eu -o pipefail
umask 077
[ "$#" -eq 1 ] || { echo 'Usage: bash smoke.sh NEW_RESULTS.json' >&2; exit 2; }
result=$(cd "$(dirname "$1")" && pwd -P)/$(basename "$1")
[ ! -e "$result" ] && [ ! -L "$result" ] || { echo "Result already exists: $result" >&2; exit 2; }

revision=d56847387682fdf250f397caf9f34843cf462ae6
release=https://raw.githubusercontent.com/thinksyncs/nmap/$revision/camouflage/downloads
scratch=$(mktemp -d "${TMPDIR:-/tmp}/honeypot-readme.XXXXXXXX")
scratch=$(cd "$scratch" && pwd -P)
downloads="$scratch/downloads"
demo="$scratch/honeypot-demo"
export TMPDIR="$scratch/tmp" NETRC=/dev/null
mkdir -p "$downloads" "$TMPDIR"
export PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1
export PIP_CONFIG_FILE=/dev/null PIP_CACHE_DIR="$scratch/pip" PIP_NO_INPUT=1
export PIP_INDEX_URL=https://pypi.org/simple PIP_ONLY_BINARY=:all: PIP_KEYRING_PROVIDER=disabled
unset SSH_AUTH_SOCK SSH_AGENT_PID GIT_ASKPASS SSH_ASKPASS PYTHONPATH PYTHONHOME BASH_ENV \
  SSLKEYLOGFILE PIP_EXTRA_INDEX_URL PIP_FIND_LINKS PIP_TRUSTED_HOST PIP_TARGET PIP_USER
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost
app_pid= adapter_pid= ssh_pid= diagnostic_pid=
checks="$scratch/checks.tsv"
touch "$checks"
step=prerequisites
record() { printf '%s\t%s\n' "$1" "$2" >> "$checks"; }
finish() {
  rc=$?
  trap - EXIT HUP INT TERM
  for pid in "$ssh_pid" "$adapter_pid" "$app_pid" "$diagnostic_pid"; do
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
  done
  cd "$scratch"
  if ! python3 - "$rc" "$step" "$revision" "$checks" "$result" <<'PY'
import json
import platform
import sys
from pathlib import Path

rc, step, revision, checks, target = sys.argv[1:]
values = dict(line.split("\t", 1) for line in Path(checks).read_text().splitlines())
record = {"outcome": "pass" if rc == "0" else "fail", "last_step": step,
          "revision": revision, "platform": platform.system(), "kernel": platform.release(),
          "macos": platform.mac_ver()[0] or None, "architecture": platform.machine(),
          "python": platform.python_version(), "checks": values}
if rc != "0":
    record["diagnostics"] = {}
    for filename in ("app.log", "adapter.log", "ssh.log", "health.headers", "health.body", "unit.log"):
        path = Path(filename)
        if path.is_file():
            record["diagnostics"][filename] = path.read_bytes()[-600:].decode("utf-8", "replace")
diagnostic = Path("http-start-diagnostic.log")
if diagnostic.is_file():
    record["http_start_diagnostic"] = diagnostic.read_bytes()[-1000:].decode("utf-8", "replace")
with open(target, "x", encoding="utf-8") as stream:
    json.dump(record, stream, ensure_ascii=False, indent=2)
    stream.write("\n")
PY
  then rc=1; fi
  rm -rf "$scratch"
  exit "$rc"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
set -E
trap 'record failure_line "$LINENO"' ERR

wait_for_log() {
  local pid=$1 log=$2 phrase=$3 start now
  start=$(date +%s)
  while kill -0 "$pid" 2>/dev/null; do
    now=$(date +%s)
    if grep -Fq -- "$phrase" "$log"; then
      record "${step}_seconds" "$((now - start))"
      return 0
    fi
    if [ "$step" = http_app_start ] && [ -z "$diagnostic_pid" ] && [ "$((now - start))" -ge 12 ]; then
      # Use an ephemeral port to see where a second instance waits during startup.
      python3 -u - >"$scratch/http-start-diagnostic.log" 2>&1 <<'PY' &
import faulthandler
import time
faulthandler.dump_traceback_later(5, repeat=True)
start = time.monotonic()
from camouflage.reference_app import ReferenceServer
with ReferenceServer(0, "basehttp"):
    print("Constructed reference server in %.2f s" % (time.monotonic() - start))
faulthandler.cancel_dump_traceback_later()
PY
      diagnostic_pid=$!
    fi
    if [ "$((now - start))" -ge 120 ]; then
      record "${step}_timeout" "$((now - start))"
      ps -p "$pid" -o stat=,etime=,comm= >&2 || :
      return 1
    fi
    sleep 1
  done
  local status=0
  wait "$pid" || status=$?
  record "${step}_process_exit" "$status"
  cat "$log" >&2
  return 1
}
python3 -c 'import sys, venv; sys.exit(0 if sys.version_info >= (3, 10) else "Need Python 3.10+")'
for tool in curl make cc unzip shasum; do command -v "$tool" >/dev/null; done
if [ "$(uname -s)" = Darwin ]; then
  record macos_product_version "$(sw_vers -productVersion)"
  record hardware_model "$(sysctl -n hw.model)"
  record xcode_developer_directory "$(xcode-select -p | sed 's|.*/||')"
  xcrun --find clang >/dev/null
fi

step=download
cd "$downloads"
for file in install.sh basehttp-demo.zip README-ja.md; do
  curl -q -fsSL --proto '=https' --proto-redir '=https' --max-time 60 --retry 2 -O "$release/$file"
done
cat >"$scratch/downloads.sha256" <<'SUMS'
ac48154834b6539838b97ec827fba240a80745d30f4306acebbe8794834ba6a7  install.sh
0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb  basehttp-demo.zip
5c32c52a8266f0147d4028c139a72e0a4fa1de72e577a048f33865465a1be739  README-ja.md
SUMS
shasum -a 256 -c "$scratch/downloads.sha256"
while read -r digest file; do record "$file.sha256" "$digest"; done < "$scratch/downloads.sha256"
# Use the two Python here-documents verbatim from the reviewed, content-pinned README.
python3 - "$scratch" <<'PY'
import re
import sys
from pathlib import Path

blocks = re.findall(r"`{3}sh\ncd \"\$HOME/honeypot-demo\" && \.ssh-venv/bin/python -B - <<'PY'\n(.*?)^PY\n`{3}",
                    Path("README-ja.md").read_text(encoding="utf-8"), re.MULTILINE | re.DOTALL)
if len(blocks) != 2:
    raise SystemExit("Expected exactly the documented key generation and login snippets")
for name, body in zip(("keys.py", "login.py"), blocks):
    (Path(sys.argv[1]) / name).write_text(body, encoding="utf-8")
PY
step=install
bash ./install.sh --with-ssh "$demo"
cd "$demo"
record lua "$(liblua/lua -v)"
record asyncssh "$(.ssh-venv/bin/python -c 'import asyncssh; print(asyncssh.__version__)')"
record cryptography "$(.ssh-venv/bin/python -c 'import cryptography; print(cryptography.__version__)')"

if [ "${README_DEMO_FOCUS:-both}" != ssh ]; then
step=http_app_start
python3 camouflage/reference_app.py --port 18081 --presentation basehttp >"$scratch/app.log" 2>&1 &
app_pid=$!
wait_for_log "$app_pid" "$scratch/app.log" '127.0.0.1:18081'
step=http_adapter_start
python3 camouflage/adapter.py --listen-port 18080 --backend-port 18081 \
  --mode dionaea-sip --lua "$PWD/liblua/lua" >"$scratch/adapter.log" 2>&1 &
adapter_pid=$!
wait_for_log "$adapter_pid" "$scratch/adapter.log" '"listen":'
local_curl() { curl -q -sS --noproxy '*' --max-time 10 "$@"; }
step=http_health_request
code=$(local_curl -D "$scratch/health.headers" -o "$scratch/health.body" -w '%{http_code}' http://127.0.0.1:18080/health)
record http_status "$code"
step=http_verify_response
[ "$code" = 200 ]
python3 - "$scratch/health.headers" "$scratch/health.body" <<'PY'
import sys
from pathlib import Path
headers, body = (Path(name).read_bytes() for name in sys.argv[1:])
if b"server: basehttp" not in headers.lower().splitlines() or body != b"ok\n":
    raise SystemExit("Unexpected HTTP response")
PY
record http_health '200; Server: BaseHTTP; body: ok followed by newline'
step=http_authenticated_echo
printf 'demo\000echo\377' >"$scratch/echo"
local_curl -f -o /dev/null -c "$scratch/cookies" -H 'Content-Type: application/json' \
  --data '{"username":"alice","password":"local-test-password"}' http://127.0.0.1:18080/login
code=$(local_curl -b "$scratch/cookies" --data-binary "@$scratch/echo" -o "$scratch/echo.out" -w '%{http_code}' http://127.0.0.1:18080/echo)
[ "$code" = 200 ] && cmp "$scratch/echo" "$scratch/echo.out" || exit 1
record http_post_echo '200; authenticated binary echo matched'
fi

step=packaged_unit_tests
.ssh-venv/bin/python -B -m unittest camouflage.tests.test_ssh_service >"$scratch/unit.log" 2>&1 || { cat "$scratch/unit.log" >&2; exit 1; }
grep -Eq '^Ran 6 tests? in ' "$scratch/unit.log"
record ssh_unit_tests '6 passed'
step=ssh_start
.ssh-venv/bin/python -B - <"$scratch/keys.py"
.ssh-venv/bin/python -B camouflage/ssh_service.py --port 2222 --mode active \
  --host-key ssh-demo/host --authorized-key ssh-demo/client.pub --directory ssh-demo/files >"$scratch/ssh.log" 2>&1 &
ssh_pid=$!
wait_for_log "$ssh_pid" "$scratch/ssh.log" 'SSH reference app (active) on 127.0.0.1:2222'
step=readme_ssh_login
# Bound the exact README asyncio.run(check()) program, preserving its connection settings.
.ssh-venv/bin/python -B - "$scratch/login.py" >"$scratch/login.out" <<'PY'
import runpy
import signal
import sys
signal.alarm(20)
runpy.run_path(sys.argv[1], run_name="__main__")
PY
printf 'ready\n' | cmp -s - "$scratch/login.out"
record ssh_status 'ready'
step=ssh_auth_and_sftp
.ssh-venv/bin/python -B - >> "$checks" <<'PY'
import asyncio
import hashlib
from pathlib import Path
import asyncssh

async def check():
    host = asyncssh.read_public_key("ssh-demo/host.pub")
    client = asyncssh.read_private_key("ssh-demo/client")
    def connect(key):
        return asyncssh.connect("127.0.0.1", port=2222, username="demo", config=None,
                                known_hosts=([host], [], []), client_keys=[key], client_certs=[],
                                agent_path=None, x509_trusted_certs=None, x509_trusted_cert_paths=[],
                                gss_auth=False, gss_kex=False, preferred_auth="publickey")
    try:
        async with connect(asyncssh.generate_private_key("ssh-ed25519")):
            raise RuntimeError("Unauthorized key accepted")
    except asyncssh.PermissionDenied:
        print("ssh_unauthorized_key\tPermissionDenied")
    payload = bytes(range(256)) * 16
    async with connect(client) as conn:
        banner = conn.get_extra_info("server_version")
        if banner != "SSH-2.0-SSHTroll":
            raise ValueError(f"Unexpected server identification: {banner!r}")
        print("ssh_identification\t" + banner)
        async with conn.start_sftp_client() as sftp:
            async with sftp.open("/sample.bin", "wb") as stream:
                await stream.write(payload)
    async with connect(client) as conn:
        async with conn.start_sftp_client() as sftp:
            async with sftp.open("/sample.bin", "rb") as stream:
                received = await stream.read()
    if received != payload or Path("ssh-demo/files/sample.bin").read_bytes() != payload:
        raise ValueError("SFTP bytes did not match across connections and backing file")
    print(f"sftp_round_trip_bytes\t{len(received)}")
    print("sftp_sha256\t" + hashlib.sha256(received).hexdigest())

asyncio.run(asyncio.wait_for(check(), timeout=25))
PY
step=completed
