#!/usr/bin/env bash
# Exercise dpkg, signed APT updates and a running dedicated sshd in a disposable container.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
umask 077
if [[ ( $# != 1 && ( $# != 2 || $2 != --via-1.1.0 ) ) || $1 != /* || $EUID != 0 || ! -f /.dockerenv && ! -f /run/.containerenv ]]; then
    echo 'Usage inside a disposable Debian 13 amd64 container: test-installed-upgrade.sh ABSOLUTE_NEW_PACKAGE_DIR [--via-1.1.0]' >&2
    exit 2
fi
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == amd64 ]]
rc=0
/usr/sbin/policy-rc.d ssh start || rc=$?
[[ $rc == 101 ]] || { echo 'Disable package service starts in the test container.' >&2; exit 2; }
new_dir=$(realpath -e -- "$1")
legacy=$(realpath -e -- "$(dirname -- "$0")/../../downloads/managed-openssh-1.0.0")
(cd "$legacy" && sha256sum --check --status SHA256SUMS)
reviewed=$(dpkg-deb -f "$legacy"/*server*.deb Depends | sed -n 's/^openssh-server (= \([^)]*\)).*/\1/p')
[[ -n $reviewed ]]
stock=(openssh-client openssh-server openssh-sftp-server)
managed=(service-camouflage-openssh-client service-camouflage-openssh-server)
version() { dpkg-query -W -f='${db:Status-Status} ${Version}' "$1"; }
for package in "${stock[@]}"; do [[ $(version "$package") == "installed $reviewed" ]]; done
bp=$(apt-cache -t trixie-backports policy openssh-server | awk '$1 == "Candidate:" {print $2}')
[[ $bp == *'~bpo13+'* ]] && dpkg --compare-versions "$bp" gt "$reviewed" || { echo 'A newer signed trixie-backports OpenSSH is required.' >&2; exit 1; }
scratch=$(mktemp -d /var/tmp/managed-ssh-update.XXXXXXXX)
listener_pid=
session_pid=
cleanup() {
    local status=$?
    if ((status)); then
        if [[ -f $scratch/server.log ]]; then tail -40 "$scratch/server.log" >&2 || true; fi
        if [[ -f $scratch/reject.log ]]; then tail -5 "$scratch/reject.log" >&2 || true; fi
    fi
    if [[ -n $session_pid ]]; then kill "$session_pid" 2>/dev/null || true; wait "$session_pid" || true; fi
    if [[ -n $listener_pid ]]; then kill "$listener_pid" 2>/dev/null || true; wait "$listener_pid" || true; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
cd "$scratch"
chmod 0711 .
apt=(apt-get -y --no-remove --no-install-recommends -o Acquire::AllowInsecureRepositories=false -o APT::Get::AllowUnauthenticated=false)
apt-mark showhold > holds-before
"${apt[@]}" install "$legacy"/*.deb
old=()
new=()
for package in "${managed[@]}"; do
    old+=("$(dpkg-deb -f "$legacy"/"$package"_*.deb Version)")
    new+=("$(dpkg-deb -f "$new_dir"/"$package"_*.deb Version)")
    [[ $(version "$package") == "installed ${old[-1]}" ]]
    dpkg --compare-versions "${new[-1]}" gt "${old[-1]}"
done
# This narrowly scoped preference lets APT's normal upgrade resolver see a newer
# distribution build now, without waiting for the next stable security update.
printf 'Package: %s\nPin: version %s\nPin-Priority: 990\n' "${stock[*]}" "$bp" > backports.pref
backports=(-o "Dir::Etc::preferences=$scratch/backports.pref")
"${apt[@]}" -s "${backports[@]}" --with-new-pkgs upgrade > legacy-upgrade-plan
for package in "${stock[@]}"; do
    if grep -q "^Inst $package " legacy-upgrade-plan; then
        echo "Expected legacy dependencies to hold back $package." >&2
        exit 1
    fi
done
if "${apt[@]}" -s "${backports[@]}" install --only-upgrade "${stock[@]}" > legacy-plan 2>&1; then
    echo 'Legacy exact dependencies did not reproduce the update block.' >&2; exit 1
fi
printf 'Legacy managed %s reproduced the APT block for Debian %s -> %s.\n' "${old[0]}" "$reviewed" "$bp"

mkdir -p /run/sshd home
useradd -M -d "$scratch/home" -s /bin/sh -p 'not-a-password-hash' fixture-upgrade
chown fixture-upgrade home
for key in host client wrong; do ssh-keygen -q -t ed25519 -N '' -f "$scratch/$key"; done
install -o fixture-upgrade -m 0600 client.pub home/authorized_keys
for key in host wrong; do awk '{print "upgrade-fixture", $1, $2}' "$key.pub" > "$key.known"; done
port=$(perl -MIO::Socket::INET -e 'my $s=IO::Socket::INET->new(LocalAddr=>"127.0.0.1",Listen=>1) or die $!; print $s->sockport')
install -d -m 0755 /etc/service-camouflage
server_config=/etc/service-camouflage/upgrade-test-sshd.conf
pidfile=/run/managed-upgrade-test.pid
cat > "$server_config" <<CONF
ListenAddress 127.0.0.1
Port $port
PidFile $pidfile
HostKey $scratch/host
AuthorizedKeysFile $scratch/home/authorized_keys
SshdSessionPath /usr/lib/service-camouflage/openssh/sshd-session-managed
AllowUsers fixture-upgrade
PermitRootLogin no
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
PermitUserRC no
PermitUserEnvironment no
DisableForwarding yes
LogLevel DEBUG1
Subsystem sftp internal-sftp
CONF
cat > client.conf <<CONF
Host *
    HostName 127.0.0.1
    User fixture-upgrade
    Port $port
    BatchMode yes
    ConnectTimeout 5
    ConnectionAttempts 1
    IdentitiesOnly yes
    IdentityAgent none
    CertificateFile none
    HostKeyAlias upgrade-fixture
    GlobalKnownHostsFile /dev/null
    StrictHostKeyChecking yes
    UpdateHostKeys no
    ControlMaster no
    ControlPath none
CONF
/usr/sbin/sshd -t -f "$server_config"
/usr/sbin/sshd -D -e -f "$server_config" 2>server.log &
listener_pid=$!
for ((i=0; i<80; i++)); do [[ -s $pidfile ]] && break; kill -0 "$listener_pid"; sleep 0.05; done
[[ $(cat "$pidfile") == "$listener_pid" ]]
client_options=(-F "$scratch/client.conf" -i "$scratch/client" -o "UserKnownHostsFile=$scratch/host.known")
ssh_managed=(/usr/bin/ssh-managed -o RequestNoMoreSessions=yes)
head -c 16384 /dev/urandom > payload
probe() {
    local phase=$1 mode=$2 logstart ident client extra=() guard
    ident=$(perl -MIO::Socket::INET -e 'alarm 8; my $s=IO::Socket::INET->new(PeerAddr=>"127.0.0.1",PeerPort=>$ARGV[0]) or die $!; my $id=<$s> // die "Missing SSH identification"; $id =~ s/\r\n$// or die "Incomplete identification"; print $id' "$port")
    if [[ $mode == managed ]]; then
        [[ $ident == 'SSH-2.0-SSHTroll' ]] || { echo "Unexpected $phase identification: $ident" >&2; return 1; }
        client=/usr/bin/ssh-managed; extra=(-o RequestNoMoreSessions=yes)
    else
        [[ $ident == SSH-2.0-OpenSSH_* ]] || { echo "Unexpected $phase identification: $ident" >&2; return 1; }
        client=/usr/bin/ssh
        if "${ssh_managed[@]}" "${client_options[@]}" fixture true 2>unqualified.log; then return 1; else [[ $? == 255 ]]; fi
        grep -Fq 'no qualified managed client' unqualified.log
    fi
    logstart=$(( $(wc -l < server.log) + 1 ))
    [[ $("$client" "${extra[@]}" "${client_options[@]}" fixture 'printf authenticated') == authenticated ]]
    guard='server_input_global_request: rtype no-more-sessions@openssh.com'
    awk -v start="$logstart" -v guard="$guard" 'NR>=start && index($0,guard){ok=1} END{exit !ok}' server.log
    # Keep the originally uploaded bytes across all package upgrades, and check a new write too.
    if [[ $phase == legacy ]]; then echo 'put payload persisted' > batch; else : > batch; fi
    printf 'put payload current\nget current received\nget persisted original\n' >> batch
    sftp -q -b batch -S "$client" "${extra[@]}" "${client_options[@]}" fixture > /dev/null
    cmp payload received; cmp payload original
    if "$client" "${extra[@]}" -F "$scratch/client.conf" -i "$scratch/wrong" -o "UserKnownHostsFile=$scratch/host.known" fixture true 2>reject.log; then return 1; fi
    grep -Fq 'Permission denied (publickey' reject.log
    if "$client" "${extra[@]}" -F "$scratch/client.conf" -i "$scratch/client" -o "UserKnownHostsFile=$scratch/wrong.known" fixture true 2>reject.log; then return 1; fi
    grep -Fq 'Host key verification failed' reject.log
    printf '%s: port=%s Debian=%s identification="%s" SSH=ok session-guard=ok SFTP=16384 wrong-key=denied wrong-host=denied\n' "$phase" "$port" "$(version openssh-server)" "$ident"
}
probe legacy managed
enrollment=/etc/service-camouflage/managed-sshd-listeners
refresh=/usr/lib/service-camouflage/openssh/refresh-listeners
# Release tags also exercise the previous public selectors on the same port.
# Regular builds retain the direct upgrade from the bundled 1.0.0 packages.
if [[ ${2-} == --via-1.1.0 ]]; then
    for package in "${managed[@]}"; do
        deb=${package}_1.1.0-1_amd64.deb
        curl -fsSL --retry 3 "https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.0/$deb" -o "$deb"
    done
    sha256sum --check <<'SUMS'
b55ec75f7daade2c020a0a274178772f825996d0a2aa25597c81929e88cef911  service-camouflage-openssh-client_1.1.0-1_amd64.deb
07696e445d20b67ff28a9648ebd346d9be195b55477e322cf7cd0ade3647f212  service-camouflage-openssh-server_1.1.0-1_amd64.deb
SUMS
    "${apt[@]}" install ./service-camouflage-openssh-{client,server}_1.1.0-1_amd64.deb
    for package in "${managed[@]}"; do [[ $(version "$package") == 'installed 1.1.0-1' ]]; done
    printf '%s\n' "$server_config" > "$enrollment"
    "$refresh" --check
    probe previous-1.1.0 managed
    # Three rapid rounds of intentional rejections from the same loopback
    # client can trigger sshd's PerSourcePenalties. Let the first two rounds
    # expire before testing the upgraded pair. Keep the default policy intact.
    sleep 16
fi
"${apt[@]}" install "$new_dir"/service-camouflage-openssh-{client,server}_*.deb
for i in "${!managed[@]}"; do [[ $(version "${managed[i]}") == "installed ${new[i]}" ]]; done
probe migrated managed
# Enroll only the dedicated listener. Debian's default ssh.service is untouched.
if [[ ${2-} == --via-1.1.0 ]]; then
    cmp <(printf '%s\n' "$server_config") "$enrollment"
else
    printf '%s\n' "$server_config" > "$enrollment"
fi
"$refresh" --check
sleep 60 &
unrelated=$!
printf '%s\n' "$unrelated" > "$pidfile"
if "$refresh" --reload; then echo 'Accepted a PID pointing to an unrelated process.' >&2; exit 1; fi
kill -0 "$unrelated"
printf '%s\n' "$listener_pid" > "$pidfile"
kill "$unrelated"; wait "$unrelated" || true
"$refresh" --check
printf 'Unrelated PID rejected and left running.\n'
wait_for_listener_update() {
    for ((i=0; i<100; i++)); do
        if [[ /proc/$listener_pid/exe -ef /usr/sbin/sshd ]] &&
            perl -MIO::Socket::INET -e 'exit !IO::Socket::INET->new(PeerAddr=>"127.0.0.1",PeerPort=>$ARGV[0],Timeout=>1)' "$port"; then
            return
        fi
        kill -0 "$listener_pid" || return 1
        sleep 0.05
    done
    echo 'Enrolled listener did not switch to the installed sshd binary.' >&2
    return 1
}
# Staging an older signed release is only a lab setup for a second, forward update.
older=$(apt-cache madison openssh-server | awk -F'|' '$3 ~ /trixie-security/ {gsub(/ /,"",$2); print $2; exit}')
if [[ -n $older ]] && dpkg --compare-versions "$older" lt "$reviewed"; then
    versions=(); for package in "${stock[@]}"; do versions+=("$package=$older"); done
    "${apt[@]}" --allow-downgrades install "${versions[@]}"
    wait_for_listener_update
    probe older-fixture stock
    versions=(); for package in "${stock[@]}"; do versions+=("$package=$reviewed"); done
    "${apt[@]}" --only-upgrade install "${versions[@]}"
    wait_for_listener_update
    probe reviewed-again managed
    printf 'Signed forward upgrade %s -> %s restored the qualified managed pair.\n' "$older" "$reviewed"
else
    echo 'SKIP forward restoration: the signed security index has no build older than the reviewed version.'
fi

# Hold an authenticated session open across the real OS package update.
coproc HELD { exec "${ssh_managed[@]}" "${client_options[@]}" fixture cat; }
session_pid=$HELD_PID
held_echo() {
    local line
    printf '%s\n' "$1" >&"${HELD[1]}"
    IFS= read -r -t 10 line <&"${HELD[0]}" && [[ $line == "$1" ]]
}
held_echo before-upgrade
"${apt[@]}" -s "${backports[@]}" --with-new-pkgs upgrade > qualified-plan
for package in "${stock[@]}"; do grep -F "Inst $package [" qualified-plan | grep -Fq "($bp "; done
"${apt[@]}" "${backports[@]}" --with-new-pkgs upgrade
for package in "${stock[@]}"; do [[ $(version "$package") == "installed $bp" ]]; done
wait_for_listener_update
probe upgraded stock
held_echo after-upgrade
printf 'The established SSH connection survived the distribution upgrade.\n'
kill "$session_pid"; wait "$session_pid" || true; session_pid=
for i in "${!managed[@]}"; do [[ $(version "${managed[i]}") == "installed ${new[i]}" ]]; done
apt-mark showhold > holds-after
cmp holds-before holds-after
apt-get check
printf 'Managed packages stayed installed at %s; all required upgrade checks passed.\n' "${new[0]}"
