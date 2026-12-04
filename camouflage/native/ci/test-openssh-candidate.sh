#!/usr/bin/env bash
# Run in Debian's candidate-build environment after building the two sshd-session profiles.
set -euo pipefail
umask 077
if [[ $# != 1 || $1 != /* ]]; then
    echo "Usage: $0 ABSOLUTE_WORK_DIRECTORY" >&2
    exit 2
fi
work=$(realpath -e -- "$1")
ci=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
report=$work/report
mkdir -p -- "$report"
mkdir -- "$report/phases" "$report/sshesame-smoke"

scratch=$(mktemp -d /tmp/openssh-candidate.XXXXXXXX)
listener_pid=
shell_pid=
cleanup() {
    if [[ -n $shell_pid ]]; then kill "$shell_pid" 2>/dev/null || true; wait "$shell_pid" || true; fi
    if [[ -n $listener_pid ]]; then kill "$listener_pid" 2>/dev/null || true; wait "$listener_pid" || true; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
cd "$scratch"
mkdir account
for name in sshtroll sshesame; do
    install -m 0755 -- "$work/profiles/sshd-session-$name" "sshd-session-$name"
done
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
    -o PreferredAuthentications=publickey -o ForwardAgent=no -o ControlMaster=no)
pinned=("${options[@]}" -o "UserKnownHostsFile=$scratch/host.known" -i "$scratch/client")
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
    timeout 15 "${guest[@]}" ssh -tt -v -E "$scratch/$phase.login" "${pinned[@]}" "$target" \
        < "$phase.fifo" > "$dir/pty-output.txt" 2> "$phase.local-stderr" &
    shell_pid=$!
    local prompt=no
    for ((i=0; i<180; i++)); do
        if grep -aFq '$ ' "$dir/pty-output.txt"; then prompt=yes; break; fi
        kill -0 "$shell_pid" 2>/dev/null || break
        sleep 0.05
    done
    printf '\004' >&"$control"
    wait "$shell_pid"
    shell_pid=
    exec {control}>&-
    [[ $prompt == yes ]]
    grep -Fq 'using "publickey"' "$phase.login"
    grep -Fq "remote software version ${ident#SSH-2.0-}" "$phase.login"
    perl -0777 -e '
        my ($path, $expected) = @ARGV;
        open my $motd, "<", "/etc/motd" or die $!;
        open my $pty, "<", $path or die $!;
        my $text = <$motd>; $text =~ s/\n/\r\n/g;
        exit ((index(scalar <$pty>, $text) >= 0) != ($expected eq "yes"));
    ' "$dir/pty-output.txt" "$motd"
}

for phase in sshesame_smoke baseline name_only notice_only combined restored; do
    session=$stock
    motd=no
    dir=$report/phases/$phase
    case $phase in
        sshesame_smoke) session=$scratch/sshd-session-sshesame; dir=$report/sshesame-smoke ;;
        name_only|combined) session=$scratch/sshd-session-sshtroll ;;
    esac
    case $phase in notice_only|combined) motd=yes ;; esac
    [[ $phase == sshesame_smoke ]] || mkdir "$dir"
    printf 'Checking %s on 127.0.0.1:%s\n' "$phase" "$port"
    activate
    perl -MIO::Socket::INET -e '
        alarm 5;
        my $s=IO::Socket::INET->new(PeerAddr=>"127.0.0.1",PeerPort=>$ARGV[0]) or die $!;
        my $ident=<$s>; defined $ident && $ident =~ /\ASSH-2\.0-[^\r\n]+\r\n\z/ or die "Missing SSH identification";
        print $ident;
    ' "$port" > "$dir/ssh.ident"
    ident=$(tr -d '\r\n' < "$dir/ssh.ident")
    case $phase in
        sshesame_smoke) [[ $ident == SSH-2.0-sshesame ]] ;;
        name_only|combined) [[ $ident == SSH-2.0-SSHTroll ]] ;;
        baseline) [[ $ident == SSH-2.0-OpenSSH_* ]] ;;
        *) cmp "$report/phases/baseline/ssh.ident" "$dir/ssh.ident" ;;
    esac
    capture_login
    "${guest[@]}" ssh -T -vv -E "$scratch/$phase.exec" "${pinned[@]}" "$target" \
        'printf "ready\n"' </dev/null > command.out 2> command.err
    cmp <(printf 'ready\n') command.out
    grep -Fq 'Authentications that can continue: publickey' "$phase.exec"
    awk '/^debug2: peer server KEXINIT proposal/{server=1;next}
        server && /^debug2: (KEX algorithms|host key algorithms|ciphers (ctos|stoc)|MACs (ctos|stoc)|compression (ctos|stoc)|languages (ctos|stoc)):/ {
            sub(/^debug2: /,""); sub(/\r$/,""); sub(/: */,"\t"); print
        }
        server && /^debug2: first_kex_follows/{exit}' "$phase.exec" > "$dir/server-kex.tsv"
    [[ $(wc -l < "$dir/server-kex.tsv") == 10 ]]
    if [[ $phase != sshesame_smoke && $phase != baseline ]]; then
        cmp "$report/phases/baseline/server-kex.tsv" "$dir/server-kex.tsv"
    fi
    bad_key=0
    "${guest[@]}" ssh -T "${options[@]}" -o "UserKnownHostsFile=$scratch/host.known" -i "$scratch/wrong" \
        "$target" true </dev/null >/dev/null 2> wrong-key.log || bad_key=$?
    bad_pin=0
    "${guest[@]}" ssh -T "${options[@]}" -o "UserKnownHostsFile=$scratch/wrong.known" -i "$scratch/client" \
        "$target" true </dev/null >/dev/null 2> wrong-pin.log || bad_pin=$?
    [[ $bad_key == 255 && $bad_pin == 255 ]]
    grep -Fq 'Permission denied' wrong-key.log
    grep -Fq 'Host key verification failed' wrong-pin.log
    head -c 65536 /dev/urandom > upload
    chmod 0644 upload
    printf 'get sample.bin %s/prior\nput %s/upload sample.bin\nget sample.bin %s/downloaded\n' \
        "$scratch" "$scratch" "$scratch" |
        "${guest[@]}" sftp "${pinned[@]}" -b - "$target" >sftp.log 2>&1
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
        printf 'host_key_sha256\t%s\nprintmotd\t%s\n' "$host_hash" "$motd"
        printf 'sftp_bytes\t65536\nsftp_previous_sha256\t%s\nsftp_sha256\t%s\n' "$last_hash" "$new_hash"
        printf 'common_config_sha256\t%s\n' "$(sha256sum policy | cut -d' ' -f1)"
    } > "$dir/application.tsv"
    if [[ $phase != sshesame_smoke ]]; then
        bash "$ci/classify-openssh-session.sh" "$dir" "$phase" "$port"
    fi
done
cmp "$report/phases/baseline/pty-output.txt" "$report/phases/restored/pty-output.txt"
printf '%s\n' 'Passed SSH candidate application checks and restored the stock presentation.'
