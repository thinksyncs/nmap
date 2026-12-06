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
app_pid= proxy_pid= tls_job=
stage=inputs
http=not_run ssh=not_run https=not_run
finish() {
    rc=$?
    trap - EXIT INT HUP TERM
    if [[ -n $tls_job ]]; then kill "$tls_job" 2>/dev/null || :; wait "$tls_job" 2>/dev/null || :; fi
    if [[ -s "$scratch/tls/pid" ]]; then
        read -r tls_pid <"$scratch/tls/pid"
        kill "$tls_pid" 2>/dev/null || :
    fi
    for pid in "$proxy_pid" "$app_pid"; do
        if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
    done
    cd "$scratch"
    python3 - "$out" "$stage" "$http" "$ssh" "$https" "$rc" <<'PY'
import json, platform, sys
from pathlib import Path
out, stage, http, ssh, https, rc = sys.argv[1:]
full = Path("ssh/summary.json")
details = json.loads(full.read_text()) if full.is_file() else {}
result = {"outcome": "pass" if rc == "0" else "fail", "stage": stage,
          "kernel": platform.release(), "platform": platform.system(),
          "distro": platform.freedesktop_os_release().get("PRETTY_NAME"), "python": platform.python_version(),
          "public_zip_sha256": "0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb",
          "http": {"outcome": http}, "ssh": details or {"outcome": ssh}, "https": {"outcome": https}}
if http == "pass":
    result["http"].update(status=200, server="BaseHTTP", body_hex="6f6b0a", via="released active Lua adapter")
if Path("tls/stage").is_file():
    result["https"]["last_step"] = Path("tls/stage").read_text().strip()
if https == "pass":
    result["https"].update(via="local HAProxy TLS termination to the released Lua adapter",
                           certificate_chain_and_dns_name_verified=True, mismatched_hostname_curl_exit=60,
                           http_status=200, server="BaseHTTP", authenticated_echo="byte-identical",
                           echo_sha256=Path("tls/echo.sha256").read_text().strip(),
                           haproxy_version=Path("tls/haproxy.version").read_text().splitlines()[0])
with (Path(out) / "summary.json").open("x", encoding="utf-8") as f:
    json.dump(result, f, indent=2)
    f.write("\n")
print(f"Guest demo: {result['distro']}; HTTP={http}; HTTPS={https}; registered SSH, key/pin rejection and persistent SFTP={ssh}", flush=True)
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
check_tls() (
    set -eu -o pipefail
    cd "$scratch/tls"
    tls_pid=
    trap 'if [[ -n $tls_pid ]]; then kill "$tls_pid" 2>/dev/null || :; wait "$tls_pid" 2>/dev/null || :; fi; rm -f pid' EXIT
    trap 'exit 1' INT HUP TERM
    echo certificates >stage
    openssl req -x509 -newkey rsa:2048 -noenc -sha256 -days 1 -subj '/CN=WSL test CA' \
        -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign' \
        -keyout ca.key -out ca.crt
    openssl req -new -newkey rsa:2048 -noenc -subj '/CN=site.test' -keyout leaf.key -out leaf.csr
    printf '%s\n' 'subjectAltName=DNS:site.test' 'basicConstraints=critical,CA:FALSE' \
        'extendedKeyUsage=serverAuth' >extensions
    openssl x509 -req -in leaf.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -sha256 \
        -extfile extensions -out leaf.crt
    cat leaf.crt leaf.key >site.pem
    echo tls_listener >stage
    tls_port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
    cat >tls.cfg <<CONFIG
global
    nbthread 2
defaults
    mode tcp
    timeout connect 3s
    timeout client 15s
    timeout server 15s
frontend tls
    bind 127.0.0.1:$tls_port ssl crt $PWD/site.pem ssl-min-ver TLSv1.2
    default_backend app
backend app
    server adapter 127.0.0.1:$proxy_port
CONFIG
    "$haproxy" -v >haproxy.version
    "$haproxy" -c -f tls.cfg
    "$haproxy" -db -f tls.cfg >haproxy.log 2>&1 &
    tls_pid=$!
    printf '%s\n' "$tls_pid" >pid
    rc=7
    url="https://site.test:$tls_port"
    common=(--noproxy '*' --max-time 8 --cacert "$PWD/ca.crt" --resolve "site.test:$tls_port:127.0.0.1")
    echo verify_ca_and_hostname >stage
    for ((attempt=0; attempt<30; attempt++)); do
        kill -0 "$tls_pid" || { cat haproxy.log >&2; return 1; }
        rc=0
        response=$(curl -q -sS "${common[@]}" -D headers -o body -w '%{http_code} %{ssl_verify_result}' "$url/health") || rc=$?
        if [[ $rc == 0 ]]; then break; fi
        [[ $rc == 7 ]] || return "$rc"
        sleep .2
    done
    [[ $rc == 0 && $response == '200 0' ]]
    tr -d '\r' <headers | grep -Fxi 'Server: BaseHTTP' >/dev/null
    printf 'ok\n' | cmp -s - body
    echo reject_wrong_hostname >stage
    rc=0
    curl -q -sS --noproxy '*' --max-time 8 --cacert "$PWD/ca.crt" --resolve "wrong.test:$tls_port:127.0.0.1" \
        -o /dev/null "https://wrong.test:$tls_port/health" || rc=$?
    [[ $rc == 60 ]]
    echo authenticated_echo >stage
    status=$(curl -q -sS "${common[@]}" -o /dev/null -w '%{http_code}' -c cookies -H 'Content-Type: application/json' \
        --data '{"username":"alice","password":"local-test-password"}' "$url/login")
    [[ $status == 200 ]]
    printf 'wsl\000binary\377echo' >sent
    status=$(curl -q -sS "${common[@]}" -b cookies -o received -w '%{http_code}' --data-binary @sent "$url/echo")
    [[ $status == 200 ]]
    cmp sent received
    sha256sum received | cut -d' ' -f1 >echo.sha256
    echo completed >stage
)
haproxy=$(command -v haproxy || :)
if [[ ! -x $haproxy && -x /usr/sbin/haproxy ]]; then haproxy=/usr/sbin/haproxy; fi
if [[ -z $haproxy ]] || ! command -v openssl >/dev/null; then
    https=skipped_tools_unavailable
elif [[ $http != pass ]]; then
    https=skipped_http_unavailable
else
    mkdir "$scratch/tls"
    # A background job preserves errexit for each TLS assertion while the
    # parent always continues to the independent SSH tests.
    check_tls >"$scratch/tls/check.log" 2>&1 &
    tls_job=$!
    if wait "$tls_job"; then https=pass; else https=fail; fi
    tls_job=
fi
mkdir "$scratch/ssh"
if .ssh-venv/bin/python -I -B "$qa/ssh_probe.py" "$PWD" "$scratch/ssh" >"$scratch/ssh.log" 2>&1; then
    ssh=pass
else
    ssh=fail
    tail -4 "$scratch/ssh.log" >&2
fi
stage=completed
[[ $http == pass && $ssh == pass && $https != fail ]]
