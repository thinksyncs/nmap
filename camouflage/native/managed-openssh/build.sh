#!/usr/bin/env bash
# Build a matched pair using the generated configuration of Debian's openssh-server.
set -euo pipefail
umask 077
export LC_ALL=C
if [[ $# != 2 || $1 != /* || $2 != /* ]]; then
    echo "Usage: $0 ABSOLUTE_CONFIGURED_DEBIAN_SOURCE ABSOLUTE_NEW_OUTPUT" >&2
    exit 2
fi
patches=$(cd -- "$(dirname -- "$0")" && pwd -P)
build=$(realpath -e -- "$1")
if [[ -f $build/debian/build-deb/Makefile ]]; then
    build=$build/debian/build-deb
fi
for file in Makefile config.h openbsd-compat/Makefile; do
    [[ -f $build/$file ]] || { echo "Missing configured Debian build input: $build/$file" >&2; exit 1; }
done
srcdir=$(sed -n 's/^srcdir=//p' "$build/Makefile")
[[ -n $srcdir ]] || { echo 'Missing srcdir in the configured Makefile.' >&2; exit 1; }
source=$(cd -- "$build" && realpath -e -- "$srcdir")
# Canonicalize the parent without following a pre-existing destination symlink.
parent=$(realpath -e -- "$(dirname -- "$2")")
out=$parent/$(basename -- "$2")
if [[ -e $out || -L $out || $out/ == "$source/"* || $out/ == "$build/"* ]]; then
    echo "Choose a new output directory outside the input trees: $out" >&2
    exit 1
fi
tmp=$(mktemp -d -- "$parent/.managed-openssh.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$tmp/pristine" "$tmp/pair"
# This manifest covers all release files used by the two builds. Copy just those
# inputs, excluding generated objects, archives and binaries from previous builds.
version='1:10.0p1-7+deb13u4'
digest=98e31d9eec676cb3c3af98f58ab8602d90ec2ecfaad840f5b15c0db94ca2eb2c
(
    cd "$source"
    [[ ! -L openbsd-compat && ! -L debian ]] || { echo 'Unexpected source directory symlink.' >&2; exit 1; }
    files=(*.c)
    for header in *.h; do
        # An in-tree configure creates config.h; it belongs to the build inputs.
        [[ $header == config.h ]] || files+=("$header")
    done
    files+=(Makefile.in ssh_config.5 openbsd-compat/*.c openbsd-compat/*.h
        openbsd-compat/Makefile.in debian/changelog)
    for file in "${files[@]}"; do
        [[ -f $file && ! -L $file ]] || { echo "Expected a regular source file: $file" >&2; exit 1; }
    done
    cp --parents -- "${files[@]}" "$tmp/pristine"
    cd "$tmp/pristine"
    if [[ $(dpkg-parsechangelog -ldebian/changelog -SVersion) != "$version" ||
        $(sha256sum -- "${files[@]}" | sha256sum) != "$digest  -" ]]; then
        echo "Native source files do not match the reviewed Debian openssh $version." >&2
        exit 1
    fi
)
printf 'Verified Debian openssh %s, source manifest SHA-256 %s\n' "$version" "$digest"

# Generated makefiles and config.h retain Debian's platform features and link
# flags. For these private in-tree compiles the source directory is always '.'.
cp -- "$build/Makefile" "$build/config.h" "$tmp/pristine/"
cp -- "$build/openbsd-compat/Makefile" "$tmp/pristine/openbsd-compat/"
build_binary() {
    local target=$1 patch_name=$2
    local tree=$tmp/$target
    cp -R -- "$tmp/pristine" "$tree"
    patch --batch --forward --fuzz=0 -d "$tree" -p1 < "$patches/$patch_name"
    make --no-print-directory -j4 -C "$tree" srcdir=. top_srcdir=. VPATH=. "$target"
    readelf -dW "$tree/$target" > "$tmp/$target.dynamic"
    if grep -Eq '\((RPATH|RUNPATH)\)|\(NEEDED\).*\[[^]]*/' "$tmp/$target.dynamic"; then
        echo "Unexpected runtime library path in $target." >&2
        exit 1
    fi
    install -m 0755 -- "$tree/$target" "$tmp/pair/$target-managed"
}
build_binary ssh request-no-more-sessions.patch
build_binary sshd-session sshtroll-ident.patch
(cd "$tmp/pair" && sha256sum ssh-managed sshd-session-managed > SHA256SUMS)
mv -Tn -- "$tmp/pair" "$out"
[[ ! -e $tmp/pair ]] || { echo "Output already exists: $out" >&2; exit 1; }
