#!/usr/bin/env bash
# Debian 13. Requires openssh-server, libnss-wrapper, libssh2-1-dev, cc, Perl and OpenSSL.
# TEST_NSS_WRAPPER can point to an extracted libnss_wrapper.so; SSHD_BIN selects the daemon.
set -euo pipefail
if (( $# != 2 || EUID == 0 )); then
    echo 'Usage: openssh-origin.sh PACKAGE_USR NEW_DIRECTORY (run as a regular user)' >&2
    exit 2
fi
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
helper=$(realpath -e -- "$1/bin/service-camouflage-sshd")
sshd=$(realpath -e -- "${SSHD_BIN:-/usr/sbin/sshd}")
nss=${TEST_NSS_WRAPPER:-$(cc -print-file-name=libnss_wrapper.so)}
[[ $nss == /* && -r $nss ]] || { echo 'Install libnss-wrapper or set TEST_NSS_WRAPPER' >&2; exit 1; }
umask 077
mkdir -- "$2"
out=$(realpath -- "$2")
work=$(mktemp -d)
server_pid= held_pid=
cleanup() {
    if [[ -n $held_pid ]]; then kill "$held_pid" 2>/dev/null || true; wait "$held_pid" || true; fi
    if [[ -n $server_pid ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" || true; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
mkdir "$work/account" "$work/conf.d"
user=fixture-user
getent passwd root sshd nobody > "$work/passwd"
printf '%s:public-key-only:%s:%s:SSH test:%s:/bin/sh\n' "$user" "$(id -u)" "$(id -g)" "$work/account" >> "$work/passwd"
getent group root nogroup > "$work/group"
printf 'fixture-group:x:%s:%s\n' "$(id -g)" "$user" >> "$work/group"
isolated=(env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C SSHD_BIN="$sshd"
    LD_PRELOAD="$nss" NSS_WRAPPER_PASSWD="$work/passwd" NSS_WRAPPER_GROUP="$work/group")
[[ $("${isolated[@]}" getent passwd "$(id -u)" | cut -d: -f6) == "$work/account" ]] ||
    { echo 'Isolated account lookup failed' >&2; exit 1; }
cc -Wall -Wextra -Werror -O2 "$tests/ssh-exec.c" -lssh2 -o "$work/client-tool"
for key in host client wrong; do
    "${isolated[@]}" ssh-keygen -q -t ecdsa -b 256 -N '' -f "$work/$key"
done
cp "$work/client.pub" "$work/account/authorized_keys"
for key in host wrong; do awk '{print $2}' "$work/$key.pub" | base64 -d > "$work/$key.blob"; done
pin=$(sha256sum "$work/host.blob")
port=$(perl -MIO::Socket::INET -e 'my $s=IO::Socket::INET->new(LocalAddr=>"127.0.0.1",Listen=>1) or die $!; print $s->sockport')
config="$work/sshd_config"
cat > "$config" <<EOF
Include "$work/conf.d/*.conf"
AddressFamily inet
ListenAddress 127.0.0.1
Port $port
HostKey "$work/host"
PidFile "$work/sshd.pid"
AllowUsers $user
AuthorizedKeysFile "$work/account/authorized_keys"
AuthorizedKeysCommand none
AuthorizedPrincipalsFile none
UsePAM no
HostbasedAuthentication no
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
PermitUserRC no
PermitUserEnvironment no
DisableForwarding yes
PermitTTY no
UseDNS no
Subsystem sftp internal-sftp
EOF
profile() { "${isolated[@]}" "$helper" "$1" "$config" "$work/conf.d"; }
client() {
    local key=$1 host=$2
    shift 2
    "${isolated[@]}" "$work/client-tool" "$port" "$user" "$work/$key.pub" "$work/$key" "$work/$host.blob" "$@"
}
wait_listening() {
    local start=$1
    for ((i=0; i<100; i++)); do
        if ! kill -0 "$server_pid" 2>/dev/null; then break; fi
        if tail -n "+$start" "$work/server.log" | grep -Fq "Server listening on 127.0.0.1 port $port."; then return; fi
        sleep 0.05
    done
    cat "$work/server.log" >&2
    return 1
}
"${isolated[@]}" "$sshd" -D -e -f "$config" 2> "$work/server.log" &
server_pid=$!
wait_listening 1
mkfifo "$work/continue"
exec {control}<>"$work/continue"
"${isolated[@]}" "$work/client-tool" "$port" "$user" "$work/client.pub" "$work/client" "$work/host.blob" \
    wait-exec < "$work/continue" > "$work/held" &
held_pid=$!
for ((i=0; i<100; i++)); do
    [[ -s $work/held ]] && break
    kill -0 "$held_pid"
    sleep 0.05
done
read -r stock < "$work/held"
[[ $stock == SSH-2.0-OpenSSH_* && $stock != *' honeypot' ]]
printf 'phase\tport\tlistener_pid\tidentification\thost_blob_sha256\texec\twrong_key_exit\twrong_pin_exit\tsftp_bytes\tsftp_sha256\n' > "$out/observations.tsv"
remote="$work/account/transfer.bin"
# Direct and normal are two observations of the original daemon; no relay is involved.
for phase in direct normal active restored; do
    state=inactive addendum=none
    case $phase in active) profile enable; state=active addendum=honeypot ;; restored) profile disable ;; esac
    profile status > "$out/$phase.status"
    for field in scope=on-disk "state=$state" "versionaddendum=$addendum"; do
        grep -Fxq "$field" "$out/$phase.status" || { echo "Missing $field in $phase status" >&2; exit 1; }
    done
    if [[ $phase == active || $phase == restored ]]; then
        next_line=$(( $(wc -l < "$work/server.log") + 1 ))
        kill -HUP "$server_pid"
        wait_listening "$next_line"
    fi
    receipt=$(client client host wait-exec <<< '')
    ident=${receipt%%$'\n'*}
    [[ $receipt == "$ident"$'\nready' ]] || { echo "Command failed in $phase" >&2; exit 1; }
    if [[ $phase == active ]]; then
        [[ $ident == "$stock honeypot" ]] || { echo "Unexpected active ID: $ident" >&2; exit 1; }
    else
        [[ $ident == "$stock" ]] || { echo "Unexpected $phase ID: $ident" >&2; exit 1; }
    fi
    denied=0; wrong_pin=0
    client wrong host || denied=$?
    client client wrong || wrong_pin=$?
    [[ $denied == 3 && $wrong_pin == 2 ]] || { echo "Unexpected authentication/host-pin result in $phase" >&2; exit 1; }
    if [[ $phase != direct ]]; then client client host read "$remote" "$work/payload"; fi
    case $phase in direct|active) bytes=65536 ;; *) bytes=37 ;; esac
    openssl rand "$bytes" > "$work/payload"
    client client host write "$remote" "$work/payload"
    client client host read "$remote" "$work/payload"
    cmp "$remote" "$work/payload"
    hash=$(sha256sum "$remote")
    printf '%s\t%s\t%s\t%s\t%s\tready\t%s\t%s\t%s\t%s\n' "$phase" "$port" "$server_pid" "$ident" \
        "${pin%% *}" "$denied" "$wrong_pin" "$bytes" "${hash%% *}" >> "$out/observations.tsv"
done
printf '\n' >&"$control"
wait "$held_pid"
held_pid=
[[ $(cat "$work/held") == "$stock"$'\nready' ]] || { echo 'Pre-reload channel failed' >&2; exit 1; }
printf 'Authenticated channel opened before enabling and used after restoring: ready\n' > "$out/continuity.txt"
cat "$out/observations.tsv" "$out/continuity.txt"
