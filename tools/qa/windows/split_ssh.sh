#!/bin/bash
# Guest-side Debian 13 amd64. Run the three stages in order as one account.
# Usage: bash split_ssh.sh venv|install|ssh /mounted/inputs
set -euo pipefail
umask 077
[[ $# == 2 ]] || { echo "usage: $0 venv|install|ssh INPUTS" >&2; exit 2; }
inputs=$(realpath -e -- "$2")
base=${SSH_SPLIT_DIR:-/tmp/split}
[[ $base == /* && -d $base/demo/camouflage ]] || { echo "Missing extracted release in $base/demo" >&2; exit 2; }
state="$base/ssh-state"
venv="$base/venv"
py="$venv/bin/python"
mkdir -p "$state"
export PIP_CONFIG_FILE=/dev/null PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_INPUT=1 PIP_KEYRING_PROVIDER=disabled
export NETRC=/dev/null PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1
unset PYTHONPATH PYTHONHOME SSH_ASKPASS SSH_AUTH_SOCK SSH_AGENT_PID SSLKEYLOGFILE TEST_NMAP TEST_NMAP_DATADIR
unset PIP_INDEX_URL PIP_EXTRA_INDEX_URL PIP_FIND_LINKS PIP_TARGET PIP_USER PIP_TRUSTED_HOST
stage=$1
note() {
    printf '%s %s %s\n' "$(date -u +%T)" "$stage" "$*" | tee -a "$state/checkpoints.log"
}
trap 'rc=$?; note "exit=$rc"; exit "$rc"' EXIT
note starting
printf '%s  %s\n' \
    42d3426fbce19e18703263eb1df6948b018efa72cc114ef56ff21197511802fc "$base/demo/camouflage/ssh_service.py" \
    fcd77b280bef1c920c04e64f306f03fcf3728a9c56601f1a555c70ece8828e63 "$base/demo/camouflage/requirements-ssh.txt" | sha256sum -c --status

case $stage in
venv)
    note 'create native Linux venv; no ensurepip or dependency download'
    timeout -k 3 25 python3 -I -B -m venv --without-pip --symlinks "$venv"
    timeout -k 3 8 "$py" -I -B - "$venv" <<'PY'
import platform, sys
from pathlib import Path
assert Path(sys.prefix).resolve() == Path(sys.argv[1]).resolve() and sys.prefix != sys.base_prefix
assert platform.system() == "Linux" and platform.machine() == "x86_64" and sys.version_info[:2] == (3, 13)
print("guest", platform.release(), platform.machine(), sys.version, flush=True)
PY
    ;;
install)
    mkdir -p "$state/wheels"
    wheels="$state/wheels"
    shopt -s nullglob
    supplied=("$inputs"/wheels/*.whl)
    if (( ${#supplied[@]} )); then
        note 'stage input wheels on Linux filesystem'
        cp -- "${supplied[@]}" "$wheels/"
    else
        manifest="$inputs/split_ssh_wheels.tsv"
        [[ -r $manifest ]] || { note 'wheelhouse absent and no pinned URL manifest'; exit 2; }
        note 'no input wheelhouse; fetch only the six pinned wheels from their direct HTTPS URLs'
        while IFS=$'\t' read -r checksum filename url; do
            [[ $checksum =~ ^[a-f0-9]{64}$ && $filename =~ ^[a-zA-Z0-9_.-]+\.whl$ && $url == https://files.pythonhosted.org/*/"$filename" ]]
            if ! (cd "$wheels" && printf '%s  %s\n' "$checksum" "$filename" | sha256sum -c --status); then
                curl -q --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 4 --max-time 15 -o "$wheels/$filename.part" "$url"
                printf '%s  %s\n' "$checksum" "$wheels/$filename.part" | sha256sum -c --status
                mv -- "$wheels/$filename.part" "$wheels/$filename"
            fi
        done < "$manifest"
    fi
    (cd "$wheels" && sha256sum -- *.whl) >"$state/wheels.sha256"
    pip_wheels=("$wheels"/pip-*.whl)
    [[ ${#pip_wheels[@]} == 1 ]] || { note 'expected one pip bootstrap wheel'; exit 2; }
    # Execute the standard pip module directly from its wheel; no venv
    # bootstrapping, on-disk bytecode generation, source builds or index use.
    wheel_pip() {
        timeout -k 3 50 "$py" -I -B -c \
          'import runpy,sys; sys.path.insert(0,sys.argv.pop(1)); runpy.run_module("pip",run_name="__main__",alter_sys=True)' \
          "${pip_wheels[0]}" --isolated --disable-pip-version-check --no-cache-dir "$@"
    }
    note 'install exact release requirement from local wheelhouse'
    wheel_pip install --no-index --find-links "$wheels" --only-binary=:all: --no-compile \
        --progress-bar off -r "$base/demo/camouflage/requirements-ssh.txt"
    wheel_pip check
    note 'Ed25519 generation and sign/verify using installed cryptography'
    timeout -k 3 18 "$py" -I -B -X faulthandler - <<'PY'
import faulthandler
faulthandler.dump_traceback_later(10)
import asyncssh, cryptography
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
key = Ed25519PrivateKey.generate()
key.public_key().verify(key.sign(b'WSL local test'), b'WSL local test')
assert asyncssh.__version__ == '2.24.2'
print('AsyncSSH', asyncssh.__version__, 'cryptography', cryptography.__version__, 'Ed25519 verified', flush=True)
PY
    ;;
ssh)
    out="$state/results"
    if [[ -e $out ]]; then mv -- "$out" "$(mktemp -d "$state/prior.XXXXXXXX")/results"; fi
    mkdir "$out"
    [[ -r $inputs/ssh_probe.py ]] || { note 'missing ssh_probe.py'; exit 2; }
    printf '%s  %s\n' 44745d3dd347930f0794c993dd62239adf502d29caa3afe27b128ed92d436fc6 "$inputs/ssh_probe.py" | sha256sum -c --status
    cat >"$state/event_loop.py" <<'PY'
import asyncio, selectors
def configure(backend):
    if backend == "select":
        class SelectPolicy(asyncio.DefaultEventLoopPolicy):
            def new_event_loop(self):
                return asyncio.SelectorEventLoop(selectors.SelectSelector())
        asyncio.set_event_loop_policy(SelectPolicy())
async def self_test():
    async def reply(reader, writer):
        if await reader.readexactly(1) == b'q':
            writer.write(b'a')
            await writer.drain()
        writer.close()
        await writer.wait_closed()
    async with await asyncio.start_server(reply, '127.0.0.1', 0) as listener:
        port = listener.sockets[0].getsockname()[1]
        reader, writer = await asyncio.open_connection('127.0.0.1', port)
        writer.write(b'q')
        await writer.drain()
        assert await reader.readexactly(1) == b'a'
        writer.close()
        await writer.wait_closed()
PY
    selector=default
    trial='import sys; exec(compile(open(sys.argv[1]).read(),sys.argv[1],"exec")); configure(sys.argv[2]); asyncio.run(asyncio.wait_for(self_test(),5))'
    note 'check readiness of native asyncio loop with one ordinary loopback exchange'
    if ! timeout -k 2 9 "$py" -I -B -c "$trial" "$state/event_loop.py" "$selector"; then
        note 'default selector failed its loopback test; checking portable select() on exactly the same fixture'
        selector=select
        timeout -k 2 9 "$py" -I -B -c "$trial" "$state/event_loop.py" "$selector"
    fi
    note "selector=$selector; starting ZIP service, pinned authentication and SFTP trials"
    timeout -k 3 100 "$py" -I -B -u -X faulthandler - "$state/event_loop.py" "$selector" "$inputs/ssh_probe.py" "$base/demo" "$out" 2>&1 <<'PY' | tee "$out/observations.log"
import faulthandler, runpy, sys
faulthandler.dump_traceback_later(25, repeat=True)
_, setup, selector, probe, release, output = sys.argv
hooks = runpy.run_path(setup)
hooks['configure'](selector)
sys.argv = [probe, release, output]
runpy.run_path(probe, run_name='__main__')
PY
    note "results=$out/summary.json"
    ;;
*) echo 'unknown SSH stage' >&2; exit 2;;
esac
