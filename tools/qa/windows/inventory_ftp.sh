#!/bin/bash
# Per-phase loopback FTP trial in one disposable Debian WSL1 guest.
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
if [[ $# != 2 || $EUID != 0 || ! -d $2 ]]; then
    echo 'Usage: inventory_ftp.sh normal|active|nepenthes|restored EXISTING_PHASE_DIRECTORY (guest root)' >&2
    exit 2
fi
phase=$1
markers=$(realpath -e -- "$2")
case "$phase" in
    normal|active|nepenthes) mode=$phase ;;
    restored) mode=normal ;;
    *) exit 2 ;;
esac
[[ ! -e $markers/ready && ! -e $markers/done && ! -e $markers/after.json ]] || { echo 'Use a fresh marker directory.' >&2; exit 2; }
[[ $(dpkg-query -W -f='${Version}' service-camouflage) == 1.6.0 ]]
state=/run/service-camouflage-ftp-inventory
if [[ ! -d $state ]]; then
    [[ $phase == normal ]]
    mkdir -m711 "$state"
fi
[[ ! -L $state && $(stat -c '%u:%a' "$state") == 0:711 ]]
exec 9>"$state/root.lock"
flock -n 9 || { echo 'Another FTP phase is active.' >&2; exit 1; }

# The flat FTP identity maps to nobody. No host or guest login account is changed.
site=$state/site
as_ftp=(setpriv --reuid=nobody --regid=nogroup --clear-groups)
if [[ ! -f $state/configured ]]; then
    [[ $phase == normal ]]
    install -d -m700 -o nobody -g nogroup "$site" "$site/files"
    openssl rand -hex 24 > "$state/password"
    hash=$(openssl passwd -6 -stdin < "$state/password")
    printf 'transfer:%s:%s:%s:FTP QA:%s:/bin/sh\n' "$hash" "$(id -u nobody)" "$(id -g nobody)" "$site/files" > "$site/users"
    printf 'nogroup:x:%s:transfer\n' "$(id -g nobody)" > "$site/groups"
    chown nobody:nogroup "$site/users" "$site/groups"
    cat > "$site/proftpd.conf" <<CONF
ModulePath /usr/lib/proftpd
LoadModule mod_xfer.c
ServerName LocalFTP
ServerType standalone
DefaultAddress 127.0.0.1
SocketBindTight on
UseIPv6 off
UseReverseDNS off
Port 38221
User nobody
Group nogroup
AuthOrder mod_auth_file.c
AuthUserFile "$site/users"
AuthGroupFile "$site/groups"
RequireValidShell off
UseFtpUsers off
AuthPAM off
WtmpLog off
TransferLog none
ControlsEngine off
CapabilitiesEngine off
SystemLog "$site/proftpd.log"
PidFile "$site/proftpd.pid"
ScoreboardFile "$site/scoreboard"
AllowOverwrite on
Include "$site/selection/presentation.conf"
ServerIdent on
CONF
    chown nobody:nogroup "$site/proftpd.conf"
    touch "$state/configured"
fi
"${as_ftp[@]}" /usr/bin/service-camouflage-ftp "$mode" "$site/selection"
"${as_ftp[@]}" /usr/sbin/proftpd -t -c "$site/proftpd.conf"
"${as_ftp[@]}" /usr/sbin/proftpd -n -c "$site/proftpd.conf" 9>&- > "$state/server.log" 2>&1 &
daemon=$!
stop() {
    local rc=$?
    if (( rc != 0 )); then tail -12 "$state/server.log" >&2 || :; fi
    kill "$daemon" 2>/dev/null || :
    wait "$daemon" 2>/dev/null || :
    return "$rc"
}
trap stop EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
python3 -I -B - "$phase" "$markers" "$state" "$daemon" <<'PY'
import ftplib
from hashlib import sha256
import io
import json
import os
from pathlib import Path
import secrets
import sys
import time

phase = sys.argv[1]
markers, state = map(Path, sys.argv[2:4])
pid = int(sys.argv[4])
password = (state / "password").read_text().strip()
port = 38221
normal = "220 ProFTPD Server (LocalFTP) [127.0.0.1]"
greeting = {"normal": normal, "active": "220 Welcome to the ftp service",
            "nepenthes": "220 ---freeFTPd 1.0---warFTPd 1.65---", "restored": normal}[phase]

def connect():
    ftp = ftplib.FTP()
    try:
        ftp.connect("127.0.0.1", port, timeout=5)
        ftp.set_pasv(True)
        if ftp.getwelcome() != greeting:
            raise RuntimeError(f"Unexpected server greeting {ftp.getwelcome()!r}")
        return ftp
    except BaseException:
        ftp.close()
        raise

def saved(ftp):
    out = io.BytesIO()
    ftp.retrbinary("RETR object.bin", out.write)
    return out.getvalue()

def publish(filename, result):
    text = json.dumps(result, separators=(",", ":"))
    tmp = markers / (filename + ".pending")
    with tmp.open("x", encoding="utf-8") as stream:
        stream.write(text + "\n")
    tmp.replace(markers / filename)
    print(f"::notice title=WSL FTP {phase} {filename}::{text}", flush=True)

deadline = time.monotonic() + 12
pid_file = state / "site/proftpd.pid"
while not pid_file.is_file() or pid_file.read_text().strip() != str(pid):
    os.kill(pid, 0)
    if time.monotonic() >= deadline:
        raise RuntimeError("ProFTPD did not publish its own PID")
    time.sleep(.05)

with connect() as denied:
    try:
        denied.login("transfer", "invalid")
    except ftplib.error_perm as error:
        if not str(error).startswith("530"):
            raise
    else:
        raise RuntimeError("Unexpected FTP authentication success")

with connect() as held:
    login = held.login("transfer", password)
    if not login.startswith("230"):
        raise RuntimeError("Expected an authenticated FTP session")
    last = state / "last.sha256"
    if phase != "normal":
        if sha256(saved(held)).hexdigest() != last.read_text().strip():
            raise RuntimeError("Previous phase stored content differs")
    data = secrets.token_bytes(65536)
    digest = sha256(data).hexdigest()
    held.storbinary("STOR object.bin", io.BytesIO(data))
    if saved(held) != data:
        raise RuntimeError("Passive data round trip differs")
    evidence = {"phase": phase, "port": port, "server_pid": pid, "greeting": greeting, "login": 230,
                "wrong_password": 530, "passive_bytes": len(data), "sha256": digest,
                "control_peer": held.sock.getsockname()[1]}
    publish("ready", evidence)
    deadline = time.monotonic() + 140
    while not (markers / "done").is_file():
        if time.monotonic() >= deadline:
            raise TimeoutError("No Windows observation acknowledgement within 140 seconds")
        os.kill(pid, 0)
        time.sleep(.15)
    if saved(held) != data:
        raise RuntimeError("Download on the original authenticated connection differs")
    with connect() as fresh:
        fresh.login("transfer", password)
        if saved(fresh) != data:
            raise RuntimeError("Download on a new authenticated connection differs")
    if (state / "site/files/object.bin").read_bytes() != data:
        raise RuntimeError("Server-side file differs")
    last.write_text(digest + "\n")
    publish("after.json", {**evidence, "original_control_retrieved": True, "new_control_retrieved": True})
PY
