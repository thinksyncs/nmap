#!/usr/bin/env bash
# Install the loopback demos from their matching source archive.
set -euo pipefail

usage() {
    echo 'Usage: bash install.sh [--with-ssh] [new-install-directory]'
    echo 'Default: ~/basehttp-demo'
    echo 'The optional SSH demo requires Python 3.10+ and downloads Python packages.'
}
if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    usage
    exit 0
fi
with_ssh=false
if [[ ${1:-} == --with-ssh ]]; then
    with_ssh=true
    shift
fi
if (( $# > 1 )) || [[ ${1:-} == -* ]]; then
    usage >&2
    exit 2
fi

expected=0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb
url=https://raw.githubusercontent.com/thinksyncs/nmap/codex/cloud-netbus-dev/camouflage/downloads/basehttp-demo.zip
archive_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
target=${1:-"$HOME/basehttp-demo"}
if [[ -e "$target" || -L "$target" ]]; then
    echo "Install directory already exists: $target. Choose a new directory or use the existing installation." >&2
    exit 1
fi
case "$target" in
    /*) ;;
    *) target="$PWD/$target" ;;
esac
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3,9) else "Python 3.9+ is required")'
if [[ "$with_ssh" == true ]]; then
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3,10) else "The SSH demo requires Python 3.10+")'
fi
parent=$(dirname "$target")
mkdir -p "$parent"
stage=$(mktemp -d "$parent/.basehttp-install.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT

archive="$archive_dir/basehttp-demo.zip"
if [[ ! -f "$archive" ]]; then
    archive="$stage/basehttp-demo.zip"
    curl -q -fL --proto '=https' --proto-redir '=https' --output "$archive" "$url"
fi
actual=$(python3 - "$archive" <<'PYHASH'
import hashlib
import sys

with open(sys.argv[1], "rb") as archive:
    print(hashlib.sha256(archive.read()).hexdigest())
PYHASH
)
if [[ $actual != "$expected" ]]; then
    echo 'The ZIP checksum does not match this installer. Download both files from the same revision.' >&2
    exit 1
fi

unzip -q "$archive" -d "$stage"
demo="$stage/basehttp-demo"
make -C "$demo/liblua" posix
"$demo/liblua/lua" -E "$demo/camouflage/tests/test_profile.lua"
# Create the venv at its permanent path so its launchers survive installation.
if [[ "$with_ssh" == true ]]; then
    (umask 077; mkdir -- "$target")
    cleanup_ssh_install() {
        rm -rf -- "$target/.ssh-venv" "$stage"
        rmdir -- "$target" 2>/dev/null || true
    }
    trap cleanup_ssh_install EXIT
    python3 -m venv "$target/.ssh-venv"
    "$target/.ssh-venv/bin/python" -m pip --disable-pip-version-check install \
        -r "$demo/camouflage/requirements-ssh.txt"
    "$target/.ssh-venv/bin/python" -B "$demo/camouflage/ssh_service.py" --help >/dev/null
    # Publish with the rest of the staged archive once the new venv works.
    mv -- "$target/.ssh-venv" "$demo/.ssh-venv"
    rmdir -- "$target"
    trap 'rm -rf -- "$stage"' EXIT
fi
# Rename on the same filesystem, without nesting into an existing installation.
python3 - "$demo" "$target" <<'PY'
import os
import sys

source, target = sys.argv[1:]
if os.path.lexists(target):
    sys.exit(f"Install directory already exists: {target}")
os.rename(source, target)
PY
printf '\nInstalled in %s\n' "$target"
printf 'Terminal 1: cd %q && python3 camouflage/reference_app.py --port 18081 --presentation basehttp\n' "$target"
printf 'Terminal 2: cd %q && python3 camouflage/adapter.py --listen-port 18080 --backend-port 18081 --mode dionaea-sip --lua "$PWD/liblua/lua"\n' "$target"
printf 'Health check: curl --noproxy "*" -i http://127.0.0.1:18080/health\n'
if [[ "$with_ssh" == true ]]; then
    printf 'SSH demo: see %s/README-ja.md for dedicated keys and startup.\n' "$target"
fi
