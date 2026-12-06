#!/bin/bash
# Run in a disposable Debian WSL guest after the verified native package install.
set -euo pipefail
umask 077
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
unset SSH_AUTH_SOCK SSH_AGENT_PID BASH_ENV ENV
[[ $# == 1 && ($1 == web || $1 == ssh) && $EUID == 0 ]] || { echo "Usage: userspace root in disposable Debian: $0 web|ssh" >&2; exit 2; }
mode=$1
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == amd64 ]]
version=$(dpkg-query -W -f='${Status} ${Version}' service-camouflage)
[[ $version == 'install ok installed 1.6.0' ]]
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
work=$(mktemp -d)
user_added=
pids=()
cleanup() {
    local p
    for p in "${pids[@]}"; do kill "$p" 2>/dev/null || :; done
    for p in "${pids[@]}"; do wait "$p" 2>/dev/null || :; done
    if [[ -n $user_added ]]; then userdel "$user_added" >/dev/null; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'echo "FAIL native $mode at line $LINENO" >&2' ERR
trap 'exit 1' HUP INT TERM
cd "$work"
ports() {
    perl -MIO::Socket::INET -e '
        for (1 .. shift) {
            push @sockets, IO::Socket::INET->new(LocalAddr=>"127.0.0.1",LocalPort=>0,Listen=>1,Proto=>"tcp") or die $!;
        }
        print join(" ", map { $_->sockport } @sockets), "\n";
    ' "$1"
}
printf 'Debian native package; %s; kernel %s; stage %s\n' "$version" "$(uname -r)" "$mode"

if [[ $mode == web ]]; then
    read -r upstream public tls_port < <(ports 3)
    printf 'native-origin-%s' "$public" >expected
    cat > origin.cfg <<CFG
defaults
    mode http
    timeout connect 3s
    timeout client 5s
    timeout server 5s
frontend origin
    bind 127.0.0.1:$upstream
    http-request return status 200 content-type text/plain string native-origin-$public if { path /health }
    http-request return status 404
CFG
    haproxy -db -f origin.cfg >origin.log 2>&1 & pids+=("$!")
    service-camouflage-http honeyd "127.0.0.1:$public" "127.0.0.1:$upstream" >http.log 2>&1 & pids+=("$!")
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=native.wsl.test' \
        -addext 'subjectAltName=DNS:native.wsl.test' -keyout tls.key -out tls.crt >/dev/null 2>&1
    cat tls.crt tls.key >tls.pem
    cat > tls.cfg <<CFG
defaults
    mode tcp
    timeout connect 3s
    timeout client 5s
    timeout server 5s
frontend tls
    bind 127.0.0.1:$tls_port ssl crt $work/tls.pem
    default_backend packaged_http
backend packaged_http
    server relay 127.0.0.1:$public
CFG
    haproxy -db -f tls.cfg >tls.log 2>&1 & pids+=("$!")
    http_curl() { curl -q --silent --show-error --noproxy '*' --max-time 4 "$@"; }
    check_web() {
        local label=$1 base=$2 code
        shift 2
        code=$(http_curl --retry 4 --retry-connrefused --retry-delay 1 "$@" \
            -D headers -o body -w '%{http_code}' "$base/health")
        [[ $code == 200 ]]
        cmp expected body
        tr -d '\r' <headers | grep -Fxi "Server: $(cat /usr/share/service-camouflage/origins/server-software.txt)" >/dev/null
        code=$(http_curl "$@" -o /dev/null -w '%{http_code}' "$base/absent")
        [[ $code == 404 ]]
        printf 'PASS native %s application: /health 200, packaged Server header, exact origin bytes, /absent 404\n' "$label"
    }
    check_web HTTP "http://127.0.0.1:$public"
    check_web HTTPS "https://native.wsl.test:$tls_port" --cacert "$work/tls.crt" --resolve "native.wsl.test:$tls_port:127.0.0.1"
    rc=0
    http_curl --cacert "$work/tls.crt" --resolve "wrong.wsl.test:$tls_port:127.0.0.1" \
        -o /dev/null "https://wrong.wsl.test:$tls_port/health" 2>/dev/null || rc=$?
    [[ $rc == 60 ]]
    echo 'PASS external HAProxy TLS termination: trusted certificate and hostname accepted, incorrect hostname rejected'
    exit 0
fi

# This unchanged public libssh2 client uses only the supplied public/private key
# files and raw host pin. It does not consult the OpenSSH configuration or agent.
printf '%s  %s\n' 442aeb28dbf04de28d6c0390a156352ee7ffed3cca101f60d38381fac2b1ce59 "$here/split_ssh_exec.c" | sha256sum --check --status
cc -O2 -Wall -Wextra -Werror "$here/split_ssh_exec.c" -lssh2 -o ssh-exec
port=$(ports 1)
name="qawsl${port}x$$"
account="$work/account"
chmod 0711 "$work"
# No known password is retained. Dropbear is configured by the package for public keys only.
shadow=$(openssl rand -hex 32 | openssl passwd -6 -stdin)
useradd -M -U -l -d "$account" -s /bin/sh -p "$shadow" "$name"
user_added=$name
install -d -m 0700 -o "$name" -g "$name" "$account"
for key in client wrong; do
    openssl ecparam -name prime256v1 -genkey -noout -out "$key"
    ssh-keygen -y -P '' -f "$work/$key" > "$key.pub"
done
install -m 0600 -o "$name" -g "$name" client.pub "$account/authorized.pub"
as_site=(setpriv --reuid="$name" --regid="$name" --clear-groups -- env "SERVICE_CAMOUFLAGE_KEYS=$account/identity")
"${as_site[@]}" service-camouflage-ssh init "$account/authorized.pub" > init.log
/usr/lib/service-camouflage/dropbearkey -y -f "$account/identity/hostkey" | awk '$1=="ssh-ed25519" {print $2}' | base64 -d > host.blob
[[ -s host.blob ]]
openssl rand 64 >wrong.blob
"${as_site[@]}" service-camouflage-ssh active "127.0.0.1:$port" >server.log 2>&1 & server_pid=$!
pids+=("$server_pid")
client() { timeout -k 1s 8s ./ssh-exec "$port" "$name" "$work/$1.pub" "$work/$1" "$work/$2.blob" "${@:3}"; }
ready=
for ((try=0; try<30; try++)); do
    if ready=$(client client host); then break; fi
    kill -0 "$server_pid" || exit 1
    sleep .1
done
[[ $ready == ready ]]
rc=0; client client wrong >/dev/null || rc=$?; [[ $rc == 2 ]]
rc=0; client wrong host >/dev/null || rc=$?; [[ $rc == 3 ]]
openssl rand 4096 > payload
client client host write "$account/object.bin" "$work/payload"
client client host read "$account/object.bin" "$work/payload"
cmp payload "$account/object.bin"
printf 'PASS native Dropbear SSH application: pinned key, command ready, wrong host pin rejected, unauthorized key denied, 4096 byte SFTP write/read verified, SHA256=%s\n' "$(sha256sum payload | cut -d' ' -f1)"
