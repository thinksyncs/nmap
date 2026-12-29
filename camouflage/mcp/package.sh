#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
# Build a self-contained Debian package from this module, without root.
set -euo pipefail
umask 022
if [[ $# != 1 ]]; then
    echo "Usage: bash package.sh OUTPUT_DIRECTORY" >&2
    exit 2
fi
module=$(cd -- "$(dirname -- "$0")" && pwd -P)
mkdir -p -- "$1"
out=$(cd -- "$1" && pwd -P)
name=service-camouflage-mcp
version=0.2.0-1
deb=${name}_${version}_amd64.deb
work=$(mktemp -d -- "$out/.build-XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
stage=$work/package
mkdir -p "$stage/DEBIAN" "$stage/usr/bin" "$stage/usr/share/doc/$name"

cd "$module"
export GOENV=off GOTOOLCHAIN=local GOWORK=off GOPROXY=off GOSUMDB=off
export GOOS=linux GOARCH=amd64 GOAMD64=v1 CGO_ENABLED=0
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1798502400}
go build -buildvcs=false -mod=readonly -trimpath -ldflags='-s -w -buildid=' -o "$stage/usr/bin/$name" .
chmod 0755 "$stage/usr/bin/$name"
cat > "$stage/DEBIAN/control" <<EOF
Package: $name
Version: $version
Architecture: amd64
Section: admin
Priority: optional
Homepage: https://github.com/thinksyncs/nmap
Bugs: https://github.com/thinksyncs/nmap/commit/0f945cadd2b5ee9792a096f2b3b297a5abc035d3#comments
Maintainer: Service Camouflage contributors <maintainers@localhost>
Description: Read-only Service Camouflage MCP tools over standard input and output
 Query service status and inspect published verification evidence as an
 ordinary user. Launch from a local MCP client or check the installed
 managed SSH client with --check-ssh-client before scheduled jobs.
EOF
doc=$stage/usr/share/doc/$name/copyright
cat ../LICENSE > "$doc"
printf '\nGo runtime and standard library:\n\n' >> "$doc"
cat "$(go env GOROOT)/LICENSE" >> "$doc"
install -m 0644 README.md README-ja.md "$stage/usr/share/doc/$name/"
# A minimal Debian system can exclude most of /usr/share/doc at unpack time.
install -Dm 0644 observe-ssh "$stage/usr/share/$name/examples/observe-ssh"
# dpkg-deb only clamps newer mtimes; explicitly stamp older build hosts too.
find "$stage" -exec touch -h -d "@$SOURCE_DATE_EPOCH" -- {} +
dpkg-deb --root-owner-group --build "$stage" "$work/$deb"
# Publish the complete file without overwriting another build.
ln -- "$work/$deb" "$out/$deb"
printf '%s\n' "$out/$deb"
