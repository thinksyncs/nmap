#!/bin/sh
# Run against a package's usr directory. No FTP daemon is required.
set -eu
[ "$#" -eq 1 ] || { echo 'Usage: ftp-profile.sh PACKAGE_USR' >&2; exit 2; }
prefix=$(CDPATH= cd -- "$1" && pwd -P)
switch="$prefix/bin/service-camouflage-ftp"
share="$prefix/share/service-camouflage"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
dir="$work/virtual host"
link="$dir/presentation.conf"
# Older packages are also exercised by the repeat driver.
has_status=false
if [ -f "$share/ftp-profiles.sha256" ]; then has_status=true; fi
check_status() {
    [ "$has_status" = true ] || return 0
    result=$("$switch" status "$dir")
    [ "$result" = "$(printf 'scope=on-disk\nstate=%s' "$1")" ] || {
        echo "Expected FTP state $1, got $result" >&2
        exit 1
    }
}
check_status unconfigured
[ ! -e "$dir" ]
mkdir -- "$dir"
check_status unconfigured
[ -z "$(ls -A -- "$dir")" ]
set -- normal active
if [ -f "$share/proftpd-nepenthes.conf" ]; then set -- "$@" nepenthes; fi
for mode in "$@" normal; do
    "$switch" "$mode" "$dir"
    case "$mode" in
        normal) expected="$share/proftpd-normal.conf" ;;
        active) expected="$share/proftpd.conf" ;;
        nepenthes) expected="$share/proftpd-nepenthes.conf" ;;
    esac
    [ "$(readlink -- "$link")" = "$expected" ]
    inode=$(stat -c %i -- "$link")
    check_status "$mode"
    "$switch" "$mode" "$dir"
    [ "$(stat -c %i -- "$link")" = "$inode" ]
done
rm -- "$link"
echo 'custom site' > "$link"
check_status conflict
if "$switch" active "$dir" 2>/dev/null; then exit 1; fi
[ "$(cat -- "$link")" = 'custom site' ]
rm -- "$link"
ln -s -- "$work/absent" "$link"
check_status conflict
if "$switch" normal "$dir" 2>/dev/null; then exit 1; fi
[ "$(readlink -- "$link")" = "$work/absent" ]
rm -- "$link"
chmod 777 "$dir"
if "$switch" active "$dir" 2>/dev/null; then exit 1; fi
[ ! -L "$link" ]

if [ "$has_status" = true ]; then
    if "$switch" status "$dir" >/dev/null 2>&1; then exit 1; fi
    # Edit only test copies to check damaged package targets and manifests.
    stage="$work/package"
    mkdir -p -- "$stage/bin" "$stage/share/service-camouflage"
    cp -- "$switch" "$stage/bin/"
    cp -- "$share"/proftpd*.conf "$share/ftp-profiles.sha256" "$stage/share/service-camouflage/"
    switch="$stage/bin/service-camouflage-ftp"
    share="$stage/share/service-camouflage"
    dir="$work/managed"
    "$switch" active "$dir"
    printf '# edited\n' >> "$share/proftpd.conf"
    check_status conflict
    if "$switch" active "$dir" 2>/dev/null; then exit 1; fi
    rm -- "$share/proftpd.conf"
    check_status conflict
    "$switch" normal "$dir"
    check_status normal
    # A foreign target which differs only by a newline must stay untouched.
    ln -sfT -- "$share/proftpd-normal.conf
" "$dir/presentation.conf"
    check_status conflict
    if "$switch" nepenthes "$dir" 2>/dev/null; then exit 1; fi
    rm -- "$dir/presentation.conf"
    "$switch" normal "$dir"
    : > "$share/ftp-profiles.sha256"
    check_status conflict
    rm -- "$share/ftp-profiles.sha256"
    check_status conflict
fi
echo 'FTP profile switching checks passed'
