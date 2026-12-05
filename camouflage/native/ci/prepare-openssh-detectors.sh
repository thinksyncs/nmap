#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || $(uname -sm) != 'Linux x86_64' ]]; then
    echo 'Usage on Linux amd64: bash prepare-openssh-detectors.sh NEW_DIRECTORY' >&2
    exit 2
fi
dest=$(realpath -m -- "$1")
if [[ -e $dest || -L $dest ]]; then
    echo "Choose a new tools directory: $dest" >&2
    exit 2
fi
parent=$(dirname -- "$dest")
mkdir -p -- "$parent"
work=$(mktemp -d -- "$parent/.openssh-observers.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

# Vintage used for the reference measurements. The public upstream tree includes
# both the version engine and its complete default data and script distributions.
revision=e8f62f2d0d392eec60c107dd46a5a37691560512
curl --fail --silent --show-error --location --retry 3 \
    "https://codeload.github.com/nmap/nmap/tar.gz/$revision" -o "$work/nmap.tar.gz"
if ! curl --fail --silent --show-error --location --retry 3 \
    -H 'Accept: application/octet-stream' \
    'https://api.github.com/repos/runZeroInc/sshamble/releases/assets/714867844' -o "$work/sshamble.tar.gz"; then
    curl --fail --silent --show-error --location --retry 3 \
        'https://github.com/runZeroInc/sshamble/releases/download/v0.5.1/sshamble-v0.5.1-linux-amd64.tar.gz' \
        -o "$work/sshamble.tar.gz"
fi
cd "$work"
sha256sum --check <<'CHECKSUMS'
1df0dec59cfbed59144e92f26c78febc9dc30884dfcd17f34026fd6cd759f7c1  nmap.tar.gz
38ba26a606ca51c3a974b91dd599717c3e21ac6720dc9bc4f4598d014793410e  sshamble.tar.gz
CHECKSUMS
tar -xzf nmap.tar.gz
cd "nmap-$revision"
./configure --prefix="$dest" --without-zenmap --without-ndiff --without-ncat \
    --without-nping --without-openssl --without-libssh2 --with-libpcap=included \
    --with-libpcre=included --with-libz=included --with-liblua=included \
    --with-libdnet=included --with-liblinear=included CC=gcc CXX=g++
make -j4
make install DESTDIR="$work/stage"
cd "$work/stage$dest"
tar -xzOf "$work/sshamble.tar.gz" sshamble/sshamble > bin/sshamble
sha256sum --check <<'CHECKSUMS'
34cf88c1cc261f1cfdcd6d6b63a4d92ba3a859fdedbd4fcc0dd6a68c7e76ad21  bin/sshamble
57cc029b3610a55124e35bf1cb4830010ecf19d678298bafbee2ed8482bb4239  share/nmap/nmap-service-probes
6a7436ab3613d493900e6bc22d64f12a8c4decb829627f288623b8bc0e82d4c2  share/nmap/scripts/script.db
CHECKSUMS
chmod 755 bin/sshamble
sha256sum bin/nmap bin/sshamble share/nmap/nmap-service-probes share/nmap/scripts/script.db > SHA256SUMS
mv -T -- "$work/stage$dest" "$dest"
printf 'Prepared Nmap %s and SSHamble v0.5.1 in %s\n' "$revision" "$dest"
