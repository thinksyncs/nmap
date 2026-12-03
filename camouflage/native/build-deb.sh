#!/bin/sh
# Build the native service package as an ordinary user on Debian 13.
set -eu
umask 022
src=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
version=1.6.0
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
cat > localoptions.h <<'OPTIONS'
#define SFTPSERVER_PATH "/usr/lib/openssh/sftp-server"
#define DROPBEAR_SVR_PASSWORD_AUTH 0
#define DROPBEAR_SVR_PAM_AUTH 0
#define DROPBEAR_SVR_AGENTFWD 0
OPTIONS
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
for binary in dropbear dropbearkey; do
    if readelf -d "$root/usr/lib/service-camouflage/$binary" | grep -q 'libcrypt'; then
        echo "$binary unexpectedly needs libcrypt" >&2
        exit 1
    fi
done
install -m755 "$src/service-camouflage-ssh" "$src/service-camouflage-sshd" "$src/service-camouflage-http" "$src/service-camouflage-ftp" "$root/usr/bin/"
install -m755 "$src/service-camouflage-http-profile" "$root/usr/bin/"
install -D -m644 "$src/service-camouflage-http@.service" "$root/usr/lib/systemd/user/service-camouflage-http@.service"
install -m644 "$src/haproxy.cfg" "$src/http.lua" "$src/proftpd.conf" "$src/proftpd-normal.conf" "$src/proftpd-nepenthes.conf" "$src/../lua/dionaea_sip.lua" "$share/"
(cd "$share" && sha256sum -- proftpd-normal.conf proftpd.conf proftpd-nepenthes.conf > ftp-profiles.sha256)
install -m644 "$src/express-robots.txt" "$share/"
install -d "$share/origins"
install -m644 "$src/origins/server-software.txt" "$src/origins/webrick-honeyd.rb" "$src/origins/openssh-honeypot.conf" "$share/origins/"
IFS= read -r server_software < "$share/origins/server-software.txt"
printf 'server.tag := "%s"\n' "$server_software" > "$share/origins/lighttpd-honeyd.conf"
install -m644 "$src/../../scripts/service-camouflage-check.nse" "$share/"
install -m644 "$src/README.md" "$doc/"
install -d "$doc/examples"
install -m644 "$src/examples/"* "$doc/examples/"
cat "$src/../LICENSE" LICENSE libtomcrypt/LICENSE libtommath/LICENSE > "$doc/copyright"
printf '\nexpress-robots.txt (express-honeypot)\n' >> "$doc/copyright"
cat "$src/express-robots.LICENSE" >> "$doc/copyright"
arch=$(dpkg --print-architecture)
cat > "$root/DEBIAN/control" <<EOF
Package: service-camouflage
Version: $version
Architecture: $arch
Maintainer: Service Camouflage contributors <maintainers@localhost>
Depends: libc6 (>= 2.38), haproxy (>= 2.6), proftpd-core, openssh-sftp-server
Suggests: openssh-server
Description: Linux server-side honeypot presentations for HTTP, SSH and FTP
 Presents working services through HAProxy, a private Dropbear SSH server
 and a ProFTPD greeting profile. Activation is explicit per listener.
EOF
dpkg-deb --root-owner-group --build "$root" "$out/service-camouflage_${version}_${arch}.deb"
