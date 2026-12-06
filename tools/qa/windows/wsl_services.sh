#!/bin/bash
# Run as root only inside a newly imported, disposable Debian 13 WSL guest.
set -euo pipefail
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
stage=${1:-}
inputs=${2:-}
site=/tmp/qa-wsl-services
notice() {
    local label=$1 message=$2
    message=${message//'%'/'%25'}
    message=${message//$'\r'/}
    message=${message//$'\n'/'%0A'}
    printf '::notice title=%s::%s\n' "$label" "$message"
}
trap 'rc=$?; notice "Debian WSL failure" "stage=$stage, line=$LINENO, exit=$rc"; exit "$rc"' ERR
if [[ $# != 2 || ! -d $inputs || $EUID != 0 || ( $stage != deps && $stage != ftp ) ]]; then
    echo 'Usage in disposable Debian WSL as root: wsl_services.sh {deps|ftp} INPUT_DIRECTORY' >&2
    exit 2
fi
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == amd64 ]]
notice 'Debian WSL stage' "$stage; $PRETTY_NAME; $(uname -r); amd64"

if [[ $stage == deps ]]; then
    install -d -m 755 "$site"
    (
        cd "$inputs"
        sha256sum --check --quiet <<'SUMS'
12bcdc4be26b0020ef7893826ab9221434086281e50f3abfcf3ce69987593164  package.deb
1fd607e8e5e75c5e8560e96d8d2da01a790a9c8640e04c66f140a375517f256e  ftp-reload.sh
ef5070aeabab2704fe3030487915ce1afbe84bf7f06dd6b2bd42d759f6d6b195  proftpd-fixture.sh
SUMS
    )
    install -m 644 "$inputs/package.deb" "$inputs/ftp-reload.sh" "$inputs/proftpd-fixture.sh" "$site/"
    cd "$site"
    # Keep all OS changes in the disposable guest. No installed daemon is started.
    printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
    chmod 755 /usr/sbin/policy-rc.d
    export DEBIAN_FRONTEND=noninteractive DEBIAN_PRIORITY=critical NEEDRESTART_MODE=l
    apt_options=(-o Acquire::ForceIPv4=true -o Acquire::Retries=0 -o Acquire::http::Timeout=10
                 -o Acquire::https::Timeout=10 -o Dpkg::Use-Pty=0
                 -o DPkg::Lock::Timeout=10 -o APT::Update::Error-Mode=any)
    # The upstream signed archive is the authority. Prefer authenticated TLS when
    # the imported Debian image already has a CA store; preserve default signing.
    if [[ -s /etc/ssl/certs/ca-certificates.crt && -f /etc/apt/sources.list.d/debian.sources ]]; then
        sed -i 's|http://deb.debian.org/|https://deb.debian.org/|g' /etc/apt/sources.list.d/debian.sources
    fi
    mirrors=$(awk '/^URIs:/{print $2}' /etc/apt/sources.list.d/debian.sources | paste -sd, -)
    notice 'Debian APT sources' "$mirrors; archive signatures required"
    if address=$(timeout -k 1s 8s getent ahostsv4 deb.debian.org | awk 'NR==1 {print $1}'); then
        notice 'Debian mirror DNS' "${address:-no IPv4 entry}"
    else notice 'Debian mirror DNS' 'Resolution failed or timed out'; fi
    status=0
    reply=$(timeout -k 1s 10s bash -c 'exec 3<>/dev/tcp/deb.debian.org/80; printf "HEAD /debian/dists/trixie/InRelease HTTP/1.1\r\nHost: deb.debian.org\r\nConnection: close\r\n\r\n" >&3; IFS= read -r first <&3; printf "%s" "$first"') || status=$?
    notice 'Debian mirror route' "port 80 reachability: exit=$status, response=${reply:-none}; signed APT check follows"
    apt_step() {
        local name=$1 limit=$2 rc=0
        shift 2
        notice "Debian $name" "Starting, deadline ${limit}s"
        timeout -k 3s "${limit}s" apt-get "${apt_options[@]}" "$@" >"$site/$name.log" 2>&1 || rc=$?
        if (( rc )); then
            notice "Debian $name" "FAILED exit=$rc; $(tail -10 "$site/$name.log")"
            return "$rc"
        fi
        notice "Debian $name" "PASS; $(tail -2 "$site/$name.log")"
    }
    apt_step signed-index 80 update
    ftp_rc=0; zip_rc=0
    apt_step ftp-install 150 -y --no-install-recommends install ./package.deb perl openssl || ftp_rc=$?
    apt_step zip-tools 180 -y --no-install-recommends install python3 python3-venv gcc make libc6-dev unzip curl ca-certificates haproxy openssl || zip_rc=$?
    notice 'Debian package prerequisites' "FTP install exit=$ftp_rc; public ZIP prerequisites exit=$zip_rc"
    (( ftp_rc == 0 && zip_rc == 0 ))
    exit
fi

if ! version=$(dpkg-query -W -f='${Status} ${Version}' service-camouflage 2>/dev/null) || [[ $version != 'install ok installed 1.6.0' ]]; then
    notice 'WSL FTP' 'NOT RUN: service-camouflage 1.6.0 is not installed in this guest'; exit 1
fi
notice 'WSL FTP' "Starting authenticated loopback regression; $version; $(proftpd -v)"
install -d -m 700 -o nobody -g nogroup "$site/ftp-output"
out="$site/ftp-output/measured"
rc=0
timeout -k 3s 65s runuser -u nobody -- /bin/bash "$site/ftp-reload.sh" /usr "$out" >"$site/ftp-test.log" 2>&1 || rc=$?
if (( rc )); then notice 'WSL FTP' "FAILED exit=$rc; $(tail -15 "$site/ftp-test.log")"; exit "$rc"; fi
expected=(normal active nepenthes restored)
i=0
while IFS=$'\t' read -r phase port pid selected old greeting deny size sha held; do
    if [[ $phase == phase ]]; then continue; fi
    [[ $i -lt 4 && $phase == "${expected[$i]}" && $deny == 530 && $sha =~ ^[0-9a-f]{64}$ ]]
    notice "WSL FTP $phase" "port=$port; greeting=$greeting; rejected wrong password=$deny; bytes=$size; sha256=$sha; original client port=$held"
    i=$((i+1))
done <"$out/observations.tsv"
[[ $i == 4 ]]
notice 'WSL FTP' 'PASS: normal, active, nepenthes, restored, repeated binary PUT/GET and original authenticated control session verified'
