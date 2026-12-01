#!/bin/sh
# Build the native service package as an ordinary user on Debian 13.
set -eu
umask 022
src=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=$(realpath -m "${1:-.}")
if [ -n "${DROPBEAR_TARBALL:-}" ]; then DROPBEAR_TARBALL=$(realpath "$DROPBEAR_TARBALL"); fi
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
archive=dropbear_2026.94.orig.tar.bz2
if [ -n "${DROPBEAR_TARBALL:-}" ]; then
    cp "$DROPBEAR_TARBALL" "$archive"
else
    curl -q -fsSL --proto '=https' --proto-redir '=https' \
        "https://deb.debian.org/debian/pool/main/d/dropbear/$archive" -o "$archive"
fi
echo "e098034a843699200c8c977a991fff73159735bf795d5f72ef672c41a6b1ae81  $archive" | sha256sum -c -
tar -xf "$archive"
cd dropbear-2026.94
patch --batch --fuzz=0 -p1 < "$src/dropbear-ident.patch"
echo '#define SFTPSERVER_PATH "/usr/lib/openssh/sftp-server"' > localoptions.h
export CFLAGS="$(dpkg-buildflags --get CFLAGS) -ffile-prefix-map=$work=."
export CPPFLAGS="$(dpkg-buildflags --get CPPFLAGS)"
export LDFLAGS="$(dpkg-buildflags --get LDFLAGS)"
./configure --disable-zlib --disable-lastlog --disable-utmp --disable-wtmp
make -j"${JOBS:-4}" PROGRAMS="dropbear dropbearkey"
root="$work/pkg"
share="$root/usr/share/service-camouflage"
doc="$root/usr/share/doc/service-camouflage"
install -d "$root/DEBIAN" "$root/usr/bin" "$root/usr/lib/service-camouflage" "$share" "$doc"
install -s -m755 dropbear dropbearkey "$root/usr/lib/service-camouflage/"
install -m755 "$src/service-camouflage-ssh" "$src/service-camouflage-http" "$root/usr/bin/"
install -m644 "$src/haproxy.cfg" "$src/http.lua" "$src/proftpd.conf" "$src/../lua/dionaea_sip.lua" "$share/"
install -m644 "$src/README.md" "$doc/"
install -d "$doc/examples"
install -m644 "$src/examples/"* "$doc/examples/"
cat "$src/../LICENSE" LICENSE libtomcrypt/LICENSE libtommath/LICENSE > "$doc/copyright"
arch=$(dpkg --print-architecture)
cat > "$root/DEBIAN/control" <<EOF
Package: service-camouflage
Version: 1.0.0
Architecture: $arch
Maintainer: Service Camouflage contributors <maintainers@localhost>
Depends: libc6 (>= 2.38), libcrypt1, haproxy (>= 2.6), proftpd-core, openssh-sftp-server
Description: Linux server-side honeypot presentations for HTTP, SSH and FTP
 Presents working services through HAProxy, a private Dropbear SSH server
 and a ProFTPD greeting profile. Activation is explicit per listener.
EOF
dpkg-deb --root-owner-group --build "$root" "$out/service-camouflage_1.0.0_${arch}.deb"
