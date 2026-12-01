#!/usr/bin/env bash
# Exercise init with the package's real key generator and interrupt a key setup.
set -euo pipefail
if (( $# != 1 || EUID == 0 )); then
    echo 'Usage: bash ssh-init.sh PACKAGE_USR (run as a regular user)' >&2
    exit 2
fi
prefix=$(realpath "$1")
export TEST_DROPBEARKEY="$prefix/lib/service-camouflage/dropbearkey"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/bin" "$work/lib/service-camouflage"
wrapper="$work/bin/service-camouflage-ssh"
cp -- "$prefix/bin/service-camouflage-ssh" "$wrapper"
export SERVICE_CAMOUFLAGE_KEYS="$work/identity"
cat > "$work/lib/service-camouflage/dropbearkey" <<'SH'
#!/bin/sh
if [ -n "${TEST_INTERRUPT_PID:-}" ]; then
    kill -TERM "$TEST_INTERRUPT_PID"
    exit 1
fi
exec "$TEST_DROPBEARKEY" "$@"
SH
chmod +x "$work/lib/service-camouflage/dropbearkey"
for user in one two; do
    "$TEST_DROPBEARKEY" -t ed25519 -f "$work/$user" > "$work/$user.log"
done

if sh -c 'export TEST_INTERRUPT_PID=$$; exec "$@"' sh "$wrapper" init "$work/one.pub"; then
    echo 'Interrupted initialization unexpectedly succeeded' >&2
    exit 1
fi
if [[ -e $SERVICE_CAMOUFLAGE_KEYS ]]; then
    echo 'Interrupted initialization left an incomplete identity directory' >&2
    exit 1
fi

"$wrapper" init "$work/one.pub" > "$work/one.log" 2>&1 &
first=$!
"$wrapper" init "$work/two.pub" > "$work/two.log" 2>&1 &
second=$!
successes=0
if wait "$first"; then successes=$((successes+1)); winner=one; fi
if wait "$second"; then successes=$((successes+1)); winner=two; fi
[[ $successes == 1 ]]
cmp "$work/$winner.pub" "$SERVICE_CAMOUFLAGE_KEYS/authorized_keys"
"$TEST_DROPBEARKEY" -y -f "$SERVICE_CAMOUFLAGE_KEYS/hostkey" > "$work/host.pub"
[[ -s $work/host.pub ]]
echo 'pass: interrupted init is retryable and only one concurrent init succeeds'
