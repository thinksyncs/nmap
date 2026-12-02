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
    "$switch" "$mode" "$dir"
    [ "$(stat -c %i -- "$link")" = "$inode" ]
done
rm -- "$link"
echo 'custom site' > "$link"
if "$switch" active "$dir" 2>/dev/null; then exit 1; fi
[ "$(cat -- "$link")" = 'custom site' ]
rm -- "$link"
ln -s -- "$work/absent" "$link"
if "$switch" normal "$dir" 2>/dev/null; then exit 1; fi
[ "$(readlink -- "$link")" = "$work/absent" ]
rm -- "$link"
chmod 777 "$dir"
if "$switch" active "$dir" 2>/dev/null; then exit 1; fi
[ ! -L "$link" ]
echo 'FTP profile switching checks passed'
