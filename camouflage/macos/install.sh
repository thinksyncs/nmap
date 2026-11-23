#!/usr/bin/env bash
# Install the loopback BaseHTTP demo from its matching source archive.
set -euo pipefail

usage() {
    echo 'Usage: bash install.sh [new-install-directory]'
    echo 'Default: ~/basehttp-demo'
}
if [[ ${1:-} == -h || ${1:-} == --help ]]; then
    usage
    exit 0
fi
if (( $# > 1 )); then
    usage >&2
    exit 2
fi

expected=2cf04f905345a84cceb93d0cb7cbeed71f06b1ce97cfbba36fdb1f583885482a
url=https://raw.githubusercontent.com/thinksyncs/nmap/codex/cloud-netbus-dev/camouflage/macos/basehttp-demo.zip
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
parent=$(dirname "$target")
mkdir -p "$parent"
stage=$(mktemp -d "$parent/.basehttp-install.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT

archive="$archive_dir/basehttp-demo.zip"
if [[ ! -f "$archive" ]]; then
    archive="$stage/basehttp-demo.zip"
    curl -q -fL --proto '=https' --proto-redir '=https' --output "$archive" "$url"
fi
actual=$(shasum -a 256 < "$archive")
if [[ ${actual%% *} != "$expected" ]]; then
    echo 'The ZIP checksum does not match this installer. Download both files from the same revision.' >&2
    exit 1
fi

unzip -q "$archive" -d "$stage"
demo="$stage/basehttp-demo"
make -C "$demo/liblua" posix
"$demo/liblua/lua" -E "$demo/camouflage/tests/test_profile.lua"
# rename on the same filesystem, without nesting into an existing installation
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
printf 'Terminal 2: cd %q && python3 camouflage/adapter.py --listen-port 8081 --backend-port 18081 --mode dionaea-sip --lua "$PWD/liblua/lua"\n' "$target"
printf 'Health check: curl --noproxy "*" -i http://127.0.0.1:8081/health\n'
