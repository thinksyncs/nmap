#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Test only in a disposable Debian 13 container with the two public 1.1 Debian packages.
set -euo pipefail
export LC_ALL=C
if [[ $EUID != 0 || ! -e /.dockerenv || $# -gt 1 || ( $# == 1 && $1 != --backports && $1 != --restricted ) ]]; then
    echo 'Use in a disposable Debian 13 amd64 Docker container: test-observe-ssh.sh [--backports|--restricted]' >&2
    exit 2
fi
here=$(dirname -- "$(realpath -e -- "${BASH_SOURCE[0]}")")
sampler=$here/observe-ssh
if [[ -f /usr/share/service-camouflage-mcp/examples/observe-ssh ]]; then
    sampler=/usr/share/service-camouflage-mcp/examples/observe-ssh
fi
capture=/run/service-camouflage-mcp/ssh.json
umask 077
work=$(mktemp -d /var/tmp/mcp-observer-test.XXXXXXXX)
cd "$work"
chmod 0711 .
install -d -m 0755 /run/sshd /etc/service-camouflage
config=/etc/service-camouflage/observer-test.conf
enrollment=/etc/service-camouflage/managed-sshd-listeners
[[ ! -e $config && ! -e $enrollment && ! -e $capture ]]
useradd -M -d "$work/account" -s /bin/sh -p 'not-a-password-hash' observer-test-user
install -d -m 0700 -o observer-test-user account
for key in host client; do ssh-keygen -q -t ed25519 -f "$work/$key" -N ''; done
install -m 0600 -o observer-test-user client.pub account/authorized_keys
awk '{print "observer-fixture", $1, $2}' host.pub > pinned
fixture_port() {
    perl -MIO::Socket::INET -e 'my $s=IO::Socket::INET->new(LocalAddr=>"127.0.0.1",Listen=>1) or die $!; print $s->sockport'
}
listener_config() {
    local port=$1 pid_file=$2 host_key=$3 authorized=$4 worker=$5
    cat <<CONF
Port $port
ListenAddress 127.0.0.1
PidFile $pid_file
HostKey $host_key
AuthorizedKeysFile $authorized
SshdSessionPath $worker
AllowUsers observer-test-user
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
UsePAM no
PermitUserRC no
PermitUserEnvironment no
DisableForwarding yes
Subsystem sftp internal-sftp
CONF
}
port=$(fixture_port)
listener_config "$port" /run/mcp-observer-test.pid "$work/host" "$work/account/authorized_keys" \
    /usr/lib/service-camouflage/openssh/sshd-session-managed > "$config"
/usr/sbin/sshd -D -e -f "$config" 2>listener.log &
listener=$!
client_pid=
recovery_pid=
cleanup() {
    local pid
    for pid in "$client_pid" "$recovery_pid" "$listener"; do
        if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; fi
    done
}
trap cleanup EXIT
for ((i=0; i<100; i++)); do [[ -s /run/mcp-observer-test.pid ]] && break; sleep .05; done
[[ $(cat /run/mcp-observer-test.pid) == "$listener" ]]
touch "$enrollment"
if /bin/bash "$sampler" "$listener" 2>unexpected; then echo 'Unenrolled listener accepted.' >&2; exit 1; fi
printf '%s\n' "$config" > "$enrollment"
if /bin/bash "$sampler" "$$" 2>unexpected; then echo 'Unrelated process accepted.' >&2; exit 1; fi
if /bin/bash "$sampler" "$listener" 2>unexpected; then echo 'Unconfigured reader group accepted.' >&2; exit 1; fi
groupadd --system observer-test-readers
reader_gid=$(getent group observer-test-readers | cut -d: -f3)
install -d -o root -g "$reader_gid" -m 2750 /run/service-camouflage-mcp
unpriv=(setpriv --reuid=nobody --regid=nogroup --no-new-privs --inh-caps=-all --ambient-caps=-all --bounding-set=-all)
restricted=false
[[ ${1-} != --restricted ]] || restricted=true

observe() {
    local unknown=0 mode=unknown reason=no_workers_at_sample_time
    /bin/bash "$sampler" "$listener"
    [[ $(stat -c '%u:%g:%a' -- "$capture") == "0:$reader_gid:640" ]]
    if "${unpriv[@]}" --clear-groups -- test -r "$capture"; then echo 'Unrelated user can read the snapshot.' >&2; exit 1; fi
    "${unpriv[@]}" --groups "$reader_gid" -- test -r "$capture"
    if [[ $restricted == true && $((MANAGED+STOCK)) -gt 0 ]]; then
        MANAGED=0 STOCK=0 unknown=1
        reason=incomplete_worker_sample
    elif ((MANAGED)); then mode=managed; reason=sampled_worker_executables
    elif ((STOCK)); then mode=stock; reason=sampled_worker_executables; fi
    UNKNOWN=$unknown perl -MJSON::PP -e '
        local $/; my $v=decode_json(<>);
        die "wrong observation" unless $v->{schema}==1 && $v->{listener_pid}==$ENV{LISTENER}
          && $v->{managed_sessions}==$ENV{MANAGED} && $v->{stock_sessions}==$ENV{STOCK} && $v->{unresolved_children}==$ENV{UNKNOWN};
        print "Fixture worker counts: managed=$v->{managed_sessions} stock=$v->{stock_sessions} unresolved=$v->{unresolved_children}\n";
    ' "$capture"
    if [[ -x /usr/bin/service-camouflage-mcp ]]; then
        local status=0 expected_client=would_stop expected_server=stock_fallback
        local command=("${unpriv[@]}" --groups "$reader_gid" -- /usr/bin/service-camouflage-mcp)
        "${command[@]}" --check-ssh-client </dev/null > client.json || status=$?
        if [[ $(dpkg-query -W -f='${Version}' openssh-client) == '1:10.0p1-7+deb13u4' ]]; then
            expected_client=managed_eligible
            [[ $status == 0 ]]
        else
            [[ $status == 1 ]]
        fi
        if [[ $(dpkg-query -W -f='${Version}' openssh-server) == '1:10.0p1-7+deb13u4' ]]; then
            expected_server=managed_eligible
        fi
        "${command[@]}" > reply.jsonl <<'RPC'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_service_status","arguments":{"service":"ssh"}}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_verification_results","arguments":{"service":"ssh"}}}
RPC
        EXPECTED=$mode REASON=$reason CLIENT=$expected_client SERVER=$expected_server \
        VERSION=$(dpkg-query -W -f='${Version}' service-camouflage-openssh-server) perl -MJSON::PP -e '
            my ($cli, $init, $status, $history) = map { decode_json($_) } <>;
            my $v=$status->{result}{structuredContent};
            my $record=$history->{result}{structuredContent};
            my $json=JSON::PP->new->canonical;
            die "client check differs from status" unless $cli->{selector_prediction} eq $ENV{CLIENT}
                && $json->encode($cli) eq $json->encode($v->{local_client});
            die "wrong selector or history" unless $v->{next_session}{selector_prediction} eq $ENV{SERVER}
                && $record->{historical_test}{tested_versions}{managed_packages} eq $ENV{VERSION}
                && $record->{installed_server_build} eq ($ENV{SERVER} eq "managed_eligible"
                    ? "matches_tested_server_files" : "outside_managed_qualification");
            die "wrong observation" unless $v->{observed_sessions}{mode} eq $ENV{EXPECTED}
                && $v->{observed_sessions}{reason} eq $ENV{REASON}
                && $v->{current_host_protections} eq "unverified";
            print "Unprivileged MCP observation: $v->{observed_sessions}{mode} ($v->{observed_sessions}{reason}), server=$ENV{SERVER}, client=$ENV{CLIENT}\n";
        ' client.json reply.jsonl
    fi
}
export LISTENER=$listener
MANAGED=0 STOCK=0 observe
common=(-F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityAgent=none
      -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o GlobalKnownHostsFile=/dev/null
      -o CertificateFile=none -o ControlMaster=no -o ControlPath=none)
opts=("${common[@]}" -o "Port=$port" -o "UserKnownHostsFile=$work/pinned" -o HostKeyAlias=observer-fixture)
session() {
    local client=$1 which=$2
    local extra=()
    if [[ $which == managed ]]; then extra+=(-o RequestNoMoreSessions=yes); fi
    coproc HELD { exec "$client" "${opts[@]}" -i "$work/client" "${extra[@]}" observer-test-user@127.0.0.1 cat; }
    client_pid=$HELD_PID
    printf '%s\n' alive >&"${HELD[1]}"
    IFS= read -r -t 10 reply <&"${HELD[0]}"
    [[ $reply == alive ]]
    if [[ $which == managed ]]; then MANAGED=1 STOCK=0 observe; else MANAGED=0 STOCK=1 observe; fi
    kill "$client_pid"; wait "$client_pid" || true; client_pid=''
}
base=$(dpkg-query -W -f='${Version}' openssh-server)
printf 'Debian OpenSSH before update %s\n' "$base"
if [[ $base == '1:10.0p1-7+deb13u4' ]]; then
    session /usr/bin/ssh-managed managed
else
    if /usr/bin/ssh-managed -G -F /dev/null -o IdentityFile=none \
        -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null observer-fixture > policy 2>&1; then
        echo 'Managed client unexpectedly accepted an unqualified build.' >&2; exit 1
    fi
    grep -Fq 'no qualified managed client' policy
    session /usr/bin/ssh stock
fi
if [[ ${1-} == --backports ]]; then
    # Simulate a scheduler on this isolated host. Only the job runs SFTP.
    # The check runs as the same ordinary user and sees no job configuration.
    job_check() {
        "${unpriv[@]}" --clear-groups -- /usr/bin/service-camouflage-mcp --check-ssh-client > check.json
    }
    backup_job() {
        job_check || return $?
        "${unpriv[@]}" --clear-groups -- /usr/bin/sftp -q -b - -S /usr/bin/ssh-managed \
            "${opts[@]}" -i "$work/job-key" -o RequestNoMoreSessions=yes observer-test-user@127.0.0.1 \
            <<< 'put job-input last-backup'
    }
    install -m 0600 -o nobody client job-key
    chmod 0644 pinned
    head -c 16384 /dev/urandom > job-input
    chmod 0644 job-input
    if [[ $base == '1:10.0p1-7+deb13u4' ]]; then
        # Include process startup and file hashing. This measures only the
        # preflight on this runner, not network time or operator effort.
        "${unpriv[@]}" --clear-groups -- perl -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -e '
            my @ms;
            for (1..21) {
                my $start = clock_gettime(CLOCK_MONOTONIC);
                open my $check, "-|", "/usr/bin/service-camouflage-mcp", "--check-ssh-client" or die $!;
                my $line = <$check>;
                close $check or die "client preflight failed";
                push @ms, 1000 * (clock_gettime(CLOCK_MONOTONIC) - $start);
            }
            @ms = sort { $a <=> $b } @ms;
            printf "Local check elapsed time on this runner, 21 trials, median %.2f ms, maximum %.2f ms\n", $ms[10], $ms[20];
        '
        backup_job
        cmp job-input account/last-backup
        cp job-input previous-input
        echo 'Verified scheduled SFTP input was stored intact (16384 bytes).'

        # A supported host can resume its normal job after reinstalling the
        # verified add-on. Do not downgrade or replace Debian OpenSSH.
        deb=/tmp/packages/service-camouflage-openssh-client_1.1.1-1_amd64.deb
        echo "ba01161ebedd31844004df625cb466647578b2706f1d8843ed911dcb5dceb150  $deb" | sha256sum -c -
        dpkg --remove service-camouflage-openssh-client > remove.log
        head -c 16384 /dev/urandom > job-input
        status=0
        backup_job || status=$?
        [[ $status == 2 ]]
        grep -Fq '"selector_reason":"managed_client_package_absent"' check.json
        cmp previous-input account/last-backup
        dpkg -i "$deb" > reinstall.log
        backup_job
        grep -Fq '"selector_prediction":"managed_eligible"' check.json
        cmp job-input account/last-backup
        cp job-input previous-input
        echo 'Verified missing managed client (exit 2), same-version reinstall and fresh SFTP backup (exit 0, 16384 bytes).'
    else
        echo 'SKIP eligible client timing and reinstall. The installed Debian version is outside qualification.'
    fi
    version=$(apt-cache -t trixie-backports policy openssh-server | awk '$1=="Candidate:" {print $2}')
    [[ $version == *~bpo13+* ]]
    DEBIAN_FRONTEND=noninteractive apt-get -y --no-download --no-remove --no-install-recommends \
        install "openssh-server=$version" "openssh-client=$version" "openssh-sftp-server=$version" > upgrade.log
    printf 'Debian OpenSSH after update %s\n' "$(dpkg-query -W -f='${Version}' openssh-server)"
    head -c 16384 /dev/urandom > job-input
    status=0
    backup_job || status=$?
    [[ $status == 1 ]]
    grep -Fq '"selector_reason":"openssh_version_not_qualified"' check.json
    if [[ -f previous-input ]]; then
        cmp previous-input account/last-backup
    else
        [[ ! -e account/last-backup ]]
    fi
    echo 'Verified the scheduled job reported a blocked run without changing the destination.'
    session /usr/bin/ssh stock

    # Model an operator-approved recovery outside backup_job. This second
    # loopback endpoint allows only SFTP and has its own host and client keys.
    for key in recovery-host recovery-key; do ssh-keygen -q -t ed25519 -f "$work/$key" -N ''; done
    chown nobody recovery-key
    awk '{print "recovery-fixture", $1, $2}' recovery-host.pub > recovery-pinned
    chmod 0644 recovery-pinned
    install -m 0600 -o observer-test-user recovery-key.pub account/recovery_authorized_keys
    recovery_port=$(fixture_port)
    [[ $recovery_port != "$port" ]]
    listener_config "$recovery_port" "$work/recovery.pid" "$work/recovery-host" "$work/account/recovery_authorized_keys" \
        /usr/lib/openssh/sshd-session > recovery.conf
    echo 'ForceCommand internal-sftp' >> recovery.conf
    /usr/sbin/sshd -D -e -f "$work/recovery.conf" 2>recovery.log &
    recovery_pid=$!
    for ((i=0; i<100; i++)); do [[ -s recovery.pid ]] && break; sleep .05; done
    [[ $(cat recovery.pid) == "$recovery_pid" ]]
    install -d -m 0700 -o nobody readback
    recovery_sftp() {
        "${unpriv[@]}" --clear-groups -- /usr/bin/sftp -q -b - -S /usr/bin/ssh "${common[@]}" \
            -o "Port=$recovery_port" -o "UserKnownHostsFile=$work/recovery-pinned" -o HostKeyAlias=recovery-fixture \
            -i "$work/recovery-key" observer-test-user@127.0.0.1
    }
    reconcile() {
        # This fixture has a single writer. Check the destination directly
        # so an SFTP failure can never be mistaken for a missing backup.
        if [[ ! -e account/missed-backup ]]; then
            recovery_sftp <<< 'put job-input missed-backup'
        fi
        recovery_sftp <<< 'get missed-backup readback/result'
        cmp job-input readback/result
    }
    reconcile
    first=$(stat -c '%i:%y:%z' account/missed-backup)
    reconcile
    [[ $(stat -c '%i:%y:%z' account/missed-backup) == "$first" ]]
    if [[ -f previous-input ]]; then cmp previous-input account/last-backup; fi
    status=0
    job_check || status=$?
    [[ $status == 1 ]]
    grep -Fq '"selector_prediction":"would_stop"' check.json
    echo 'Verified separate stock SFTP recovery (16384 bytes), fresh readback and no duplicate write. Managed job remains blocked (exit 1).'
fi
echo 'Verified enrollment, idle observation and actual authenticated session worker selection.'
