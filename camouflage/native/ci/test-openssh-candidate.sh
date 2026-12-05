#!/usr/bin/env bash
# Run in Debian's candidate-build environment with the selected SSH artifacts.
set -euo pipefail
umask 077
mode=${2-}
if [[ $# -lt 1 || $# -gt 2 || $1 != /* || ($# == 2 && $mode != --managed-pair) ]]; then
    echo "Usage: $0 ABSOLUTE_WORK_DIRECTORY [--managed-pair]" >&2
    exit 2
fi
work=$(realpath -e -- "$1")
ci=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
report=$work/report
mkdir -p -- "$report"
mkdir -- "$report/phases"

scratch=$(mktemp -d /tmp/openssh-candidate.XXXXXXXX)
listener_pid=
client_pid=
cleanup() {
    if [[ -n $client_pid ]]; then kill "$client_pid" 2>/dev/null || true; wait "$client_pid" || true; fi
    if [[ -n $listener_pid ]]; then kill "$listener_pid" 2>/dev/null || true; wait "$listener_pid" || true; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
cd "$scratch"
mkdir account
client=/usr/bin/ssh
phases=(baseline name_only notice_only combined)
if [[ $mode == --managed-pair ]]; then
    client=$scratch/ssh-managed
    active_session=$scratch/sshd-session-managed
    install -m 0755 -- "$work/pair/ssh-managed" "$client"
    install -m 0755 -- "$work/pair/sshd-session-managed" "$active_session"
else
    active_session=$scratch/sshd-session-sshtroll
    phases+=(sshesame_name_only sshesame_combined)
    for name in sshtroll sshesame; do
        install -m 0755 -- "$work/profiles/sshd-session-$name" "sshd-session-$name"
    done
fi
phases+=(restored)
# sshd executes stock sshd-auth. Only the session executable and PrintMotd vary.
stock=/usr/lib/openssh/sshd-session
listener=/usr/sbin/sshd
[[ -x $stock && -x /usr/lib/openssh/sshd-auth && -x $listener ]]
nss=${TEST_NSS_WRAPPER:-$(cc -print-file-name=libnss_wrapper.so)}
[[ $nss == /* && -r $nss ]] || { echo 'Install Debian libnss-wrapper.' >&2; exit 1; }
# The root container and an ordinary local developer both run the fixture as a
# nonroot account. Its identity, keys and home exist only in this scratch directory.
uid=$(id -u)
gid=$(id -g)
as_guest=()
if (( uid == 0 )); then
    uid=10001
    gid=10001
    as_guest=(setpriv --reuid="$uid" --regid="$gid" --clear-groups)
    chown "$uid:$gid" "$scratch" "$scratch/account"
fi
tty_gid=$("${as_guest[@]}" env -i PATH=/usr/bin:/bin SHELL=/bin/sh \
    script -qe -c 'stat -c %g "$(tty)"' /dev/null | tr -d '\r\n')
[[ $tty_gid =~ ^[0-9]+$ ]]
user=fixture-user
getent passwd root sshd nobody > passwd
printf '%s:public-key-only:%s:%s:SSH fixture:%s/account:/bin/sh\n' "$user" "$uid" "$gid" "$scratch" >> passwd
getent group root nogroup > group
printf 'fixture-group:x:%s:%s\ntty:x:%s:\n' "$gid" "$user" "$tty_gid" >> group
chmod 0644 passwd group
guest=("${as_guest[@]}" env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C TERM=xterm
    LD_PRELOAD="$nss" NSS_WRAPPER_PASSWD="$scratch/passwd" NSS_WRAPPER_GROUP="$scratch/group")
[[ $("${guest[@]}" getent passwd "$uid" | cut -d: -f6) == "$scratch/account" ]]
for key in host client wrong; do
    "${guest[@]}" ssh-keygen -q -t ecdsa -b 256 -N '' -f "$scratch/$key"
done
"${guest[@]}" cp client.pub account/authorized_keys
for key in host wrong; do
    awk '{print "candidate-fixture", $1, $2}' "$key.pub" > "$key.known"
    chmod 0644 "$key.known"
done
host_hash=$(awk '{print $2}' host.pub | base64 -d | sha256sum | cut -d' ' -f1)
port=$(perl -MIO::Socket::INET -e 'my $s=IO::Socket::INET->new(LocalAddr=>"127.0.0.1",Listen=>1) or die $!; print $s->sockport')
target=$user@127.0.0.1
options=(-F /dev/null -o "Port=$port" -o BatchMode=yes -o ConnectTimeout=5
    -o IdentitiesOnly=yes -o IdentityAgent=none -o CertificateFile=none
    -o HostKeyAlias=candidate-fixture -o GlobalKnownHostsFile=/dev/null
    -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o KnownHostsCommand=none
    -o CheckHostIP=no -o CanonicalizeHostname=no -o AddKeysToAgent=no
    -o PreferredAuthentications=publickey -o ForwardAgent=no)
if [[ $mode == --managed-pair ]]; then
    options+=(-o RequestNoMoreSessions=yes)
fi
pinned=("${options[@]}" -o "UserKnownHostsFile=$scratch/host.known" -i "$scratch/client")
single=(-o ControlMaster=no "${pinned[@]}")
if [[ $mode == --managed-pair ]]; then
    "${guest[@]}" "$client" -G "${single[@]}" "$target" 2>client-config.log |
        awk '$1 == "requestnomoresessions" || $1 == "stricthostkeychecking" {print $1 "\t" $2}' \
        > "$report/managed-client-options.tsv"
fi
cat > common <<CONF
AddressFamily inet
ListenAddress 127.0.0.1
Port $port
HostKey "$scratch/host"
AuthorizedKeysFile "$scratch/account/authorized_keys"
AuthorizedKeysCommand none
PidFile "$scratch/sshd.pid"
AllowUsers $user
PermitRootLogin no
AuthenticationMethods publickey
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitUserRC no
PermitUserEnvironment no
UsePAM no
UseDNS no
DisableForwarding yes
PermitTTY yes
LoginGraceTime 20
LogLevel DEBUG1
Subsystem sftp internal-sftp
SshdAuthPath /usr/lib/openssh/sshd-auth
CONF
cmp /etc/motd /usr/share/base-files/motd
[[ -s /etc/motd ]]
printf 'initial\n' > previous
"${guest[@]}" sh -c 'printf "initial\n" > account/sample.bin'

activate() {
    local first_line
    { cat common; printf 'SshdSessionPath "%s"\nPrintMotd %s\n' "$session" "$motd"; } > config.next
    chmod 0644 config.next
    "${guest[@]}" "$listener" -T -f "$scratch/config.next" > effective
    grep -Fxq "printmotd $motd" effective
    grep -Fxq "sshdsessionpath $session" effective
    sed -E '/^(printmotd|sshdsessionpath) /d' effective > remaining
    if [[ -e policy ]]; then cmp policy remaining; else cp remaining policy; fi
    mv -f config.next config
    if [[ -z $listener_pid ]]; then
        first_line=1
        "${guest[@]}" "$listener" -D -e -f "$scratch/config" >server.log 2>&1 &
        listener_pid=$!
    else
        first_line=$(( $(wc -l < server.log) + 1 ))
        kill -HUP "$listener_pid"
    fi
    for ((i=0; i<100; i++)); do
        if kill -0 "$listener_pid" 2>/dev/null &&
            tail -n "+$first_line" server.log | grep -Fq "Server listening on 127.0.0.1 port $port."; then
            [[ -s sshd.pid && $(cat sshd.pid) == "$listener_pid" ]] && return
        fi
        sleep 0.05
    done
    echo "Listener failed to start or reload in $phase." >&2
    return 1
}

capture_login() {
    # A real PTY merges remote stderr into channel stdout. Keep client logging
    # separate. Ctrl-D closes the authenticated shell without echoing a command.
    mkfifo "$phase.fifo"
    exec {control}<>"$phase.fifo"
    timeout 15 "${guest[@]}" "$client" -tt -v -E "$scratch/$phase.login" "${single[@]}" "$target" \
        < "$phase.fifo" > "$dir/pty-output.txt" 2> "$phase.local-stderr" &
    client_pid=$!
    local prompt=no
    for ((i=0; i<180; i++)); do
        if grep -aFq '$ ' "$dir/pty-output.txt"; then prompt=yes; break; fi
        kill -0 "$client_pid" 2>/dev/null || break
        sleep 0.05
    done
    printf '\004' >&"$control"
    wait "$client_pid"
    client_pid=
    exec {control}>&-
    [[ $prompt == yes ]]
    grep -Fq 'using "publickey"' "$phase.login"
    awk -v expected="debug1: Remote protocol version 2.0, remote software version ${ident#SSH-2.0-}" \
        '{sub(/\r$/, "")} $0 == expected {seen=1} END {exit !seen}' "$phase.login"
    perl -0777 -e '
        my ($path, $expected) = @ARGV;
        open my $motd, "<", "/etc/motd" or die $!;
        open my $pty, "<", $path or die $!;
        my $text = <$motd>; $text =~ s/\n/\r\n/g;
        exit ((index(scalar <$pty>, $text) >= 0) != ($expected eq "yes"));
    ' "$dir/pty-output.txt" "$motd"
}

# Each observation starts after the last client has finished. Server DEBUG1 records
# receipt of the global request and opens of SSH session channels after authentication.
guard_sent='Requesting no-more-sessions@openssh.com'
guard_received='server_input_global_request: rtype no-more-sessions@openssh.com want_reply 0'
channel_open='server_input_channel_open: ctype session rchan '
server_count() {
    awk -v start="$1" -v text="$2" 'NR >= start && index($0, text) {n++} END {print n+0}' server.log
}

check_session_controls() {
    local start socket=$scratch/mux.sock receipt first_receipt='' count
    start=$(( $(wc -l < server.log) + 1 ))
    "${guest[@]}" "$client" -NT -v -E "$scratch/$phase.idle" "${single[@]}" "$target" </dev/null &
    client_pid=$!
    for ((i=0; i<100; i++)); do
        [[ $(server_count "$start" "$guard_received") == 1 ]] && break
        kill -0 "$client_pid" || return 1
        sleep 0.05
    done
    grep -Fq "$guard_sent" "$phase.idle"
    [[ $(server_count "$start" "$guard_received") == 1 ]]
    kill "$client_pid"
    wait "$client_pid" || true
    client_pid=
    [[ $(server_count "$start" "$channel_open") == 0 ]]

    start=$(( $(wc -l < server.log) + 1 ))
    "${guest[@]}" "$client" -MN -S "$socket" "${pinned[@]}" "$target" </dev/null &
    client_pid=$!
    # These clients can use only the master's control socket: fallback TCP fails.
    local reuse=(-S "$socket" -o ProxyCommand=/bin/false "${single[@]}")
    for ((i=0; i<100; i++)); do
        [[ -S $socket ]] && "${guest[@]}" "$client" -O check "${reuse[@]}" "$target" 2>/dev/null && break
        kill -0 "$client_pid" || return 1
        sleep 0.05
    done
    for count in 1 2; do
        receipt=$("${guest[@]}" "$client" -T -v -E "$scratch/$phase.mux$count" "${reuse[@]}" "$target" \
            'printf "%s\n" "$SSH_CONNECTION"')
        grep -Fq 'mux_client_request_session: master session id:' "$phase.mux$count"
        [[ $receipt =~ ^127\.0\.0\.1\ [0-9]+\ 127\.0\.0\.1\ $port$ ]]
        if [[ $count == 1 ]]; then first_receipt=$receipt; else [[ $receipt == "$first_receipt" ]]; fi
    done
    [[ $(server_count "$start" 'Accepted publickey for fixture-user from 127.0.0.1 port ') == 1 ]]
    [[ $(server_count "$start" "$channel_open") == 2 && $(server_count "$start" "$guard_received") == 0 ]]
    "${guest[@]}" "$client" -O exit "${reuse[@]}" "$target" 2>/dev/null
    # A foreground -N master has no remote command exit status; OpenSSH can
    # return 255 after explicitly acknowledging a successful control exit.
    wait "$client_pid" || [[ $? == 255 ]]
    client_pid=
}

for phase in "${phases[@]}"; do
    session=$stock
    suffix=
    motd=no
    dir=$report/phases/$phase
    case $phase in
        name_only|combined) session=$active_session; suffix=' SSHTroll' ;;
        sshesame_name_only|sshesame_combined) session=$scratch/sshd-session-sshesame; suffix=' sshesame' ;;
    esac
    case $phase in notice_only|combined|sshesame_combined) motd=yes ;; esac
    mkdir "$dir"
    printf 'Checking %s on 127.0.0.1:%s\n' "$phase" "$port"
    activate
    perl -MIO::Socket::INET -e '
        alarm 5;
        my $s=IO::Socket::INET->new(PeerAddr=>"127.0.0.1",PeerPort=>$ARGV[0]) or die $!;
        my $ident=<$s>; defined $ident && $ident =~ /\ASSH-2\.0-[^\r\n]+\r\n\z/ or die "Missing SSH identification";
        print $ident;
    ' "$port" > "$dir/ssh.ident"
    ident=$(tr -d '\r\n' < "$dir/ssh.ident")
    if [[ $phase == baseline ]]; then
        [[ $ident == SSH-2.0-OpenSSH_* ]]
        stock_ident=$ident
    elif [[ $mode == --managed-pair && $session == "$active_session" ]]; then
        cmp <(printf 'SSH-2.0-SSHTroll\r\n') "$dir/ssh.ident"
    else
        cmp <(printf '%s%s\r\n' "$stock_ident" "$suffix") "$dir/ssh.ident"
    fi
    capture_login
    exec_start=$(( $(wc -l < server.log) + 1 ))
    "${guest[@]}" "$client" -T -vv -E "$scratch/$phase.exec" "${single[@]}" "$target" \
        'printf "ready\n"' </dev/null > command.out 2> command.err
    cmp <(printf 'ready\n') command.out
    grep -Fq "$guard_sent" "$phase.exec"
    [[ $(server_count "$exec_start" "$guard_received") == 1 ]]
    check_session_controls
    grep -Fq 'Authentications that can continue: publickey' "$phase.exec"
    awk '/^debug2: peer server KEXINIT proposal/{server=1;next}
        server && /^debug2: (KEX algorithms|host key algorithms|ciphers (ctos|stoc)|MACs (ctos|stoc)|compression (ctos|stoc)|languages (ctos|stoc)):/ {
            sub(/^debug2: /,""); sub(/\r$/,""); sub(/: */,"\t"); print
        }
        server && /^debug2: first_kex_follows/{exit}' "$phase.exec" > "$dir/server-kex.tsv"
    [[ $(wc -l < "$dir/server-kex.tsv") == 10 ]]
    if [[ $phase != baseline ]]; then
        cmp "$report/phases/baseline/server-kex.tsv" "$dir/server-kex.tsv"
    fi
    bad_key=0
    "${guest[@]}" "$client" -T "${options[@]}" -o "UserKnownHostsFile=$scratch/host.known" -i "$scratch/wrong" \
        "$target" true </dev/null >/dev/null 2> wrong-key.log || bad_key=$?
    bad_pin=0
    "${guest[@]}" "$client" -T "${options[@]}" -o "UserKnownHostsFile=$scratch/wrong.known" -i "$scratch/client" \
        "$target" true </dev/null >/dev/null 2> wrong-pin.log || bad_pin=$?
    [[ $bad_key == 255 && $bad_pin == 255 ]]
    grep -Fq 'Permission denied' wrong-key.log
    grep -Fq 'Host key verification failed' wrong-pin.log
    head -c 65536 /dev/urandom > upload
    chmod 0644 upload
    printf 'get sample.bin %s/prior\nput %s/upload sample.bin\nget sample.bin %s/downloaded\n' \
        "$scratch" "$scratch" "$scratch" |
        "${guest[@]}" /usr/bin/sftp -S "$client" "${single[@]}" -b - "$target" >sftp.log 2>&1
    cmp previous prior
    cmp upload downloaded
    cmp upload account/sample.bin
    last_hash=$(sha256sum prior | cut -d' ' -f1)
    new_hash=$(sha256sum upload | cut -d' ' -f1)
    mv -f upload previous
    {
        printf 'phase\t%s\nport\t%s\nlistener_pid\t%s\n' "$phase" "$port" "$listener_pid"
        printf 'username\t%s\nauth_method\tpublickey\nauth_methods_offered\tpublickey\n' "$user"
        printf 'exec\tready\nwrong_key_exit\t%s\nwrong_pin_exit\t%s\n' "$bad_key" "$bad_pin"
        printf 'exec_no_more_sessions\tsent_and_received\nidle_no_more_sessions\tsent_and_received\nidle_session_channels\t0\n'
        printf 'mux_authenticated_connections\t1\nmux_session_channels\t2\nmux_no_more_sessions\t0\n'
        printf 'host_key_sha256\t%s\nprintmotd\t%s\n' "$host_hash" "$motd"
        printf 'sftp_bytes\t65536\nsftp_previous_sha256\t%s\nsftp_sha256\t%s\n' "$last_hash" "$new_hash"
        printf 'common_config_sha256\t%s\n' "$(sha256sum policy | cut -d' ' -f1)"
        if [[ $mode == --managed-pair ]]; then
            printf 'client_sha256\t%s\nsession_sha256\t%s\n' \
                "$(sha256sum "$client" | cut -d' ' -f1)" "$(sha256sum "$session" | cut -d' ' -f1)"
        fi
    } > "$dir/application.tsv"
    bash "$ci/classify-openssh-session.sh" "$dir" "$phase" "$port"
done
cmp "$report/phases/baseline/pty-output.txt" "$report/phases/restored/pty-output.txt"
printf '%s\n' 'Passed SSH candidate application checks and restored the stock presentation.'
