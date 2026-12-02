#!/usr/bin/env bash
# Owned IPv4 loopback listeners only. No personal SSH configuration is read.
set -euo pipefail
if (( ($# != 4 && $# != 5) || EUID == 0 )); then
    echo 'Usage: verify.sh PACKAGE_USR NEW_DIRECTORY NMAP NMAP_DATADIR [BANNER_PR_SCRIPT] (run as a regular user)' >&2
    exit 2
fi
prefix=$(realpath "$1")
work=$2
nmap=$(realpath "$3")
data=$(realpath "$4")
banner_script=
if (( $# == 5 )); then banner_script=$(realpath "$5"); fi
source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
mkdir -m 700 -- "$work"
work=$(realpath "$work")
cc -Wall -Wextra -Werror -O2 "$source_dir/http-fixture.c" -o "$work/http-fixture"
cc -Wall -Wextra -Werror -O2 "$source_dir/ssh-exec.c" -lssh2 -o "$work/ssh-exec"
read -r web upstream ssh ftp < <("$work/http-fixture" ports)
user=$(id -un)
group=$(id -gn)
password=$(openssl rand -hex 24)
export SERVICE_CAMOUFLAGE_KEYS="$work/keys"
ssh_service="$prefix/bin/service-camouflage-ssh"
http_service="$prefix/bin/service-camouflage-http"
verifier="$prefix/share/service-camouflage/service-camouflage-check.nse"
[[ -r $verifier ]] || { echo "Missing packaged verifier: $verifier" >&2; exit 1; }
if [[ -n ${TEST_NSS_WRAPPER:-} ]]; then
    printf '%s:x:%s:%s:Test:%s:/bin/sh\n' "$user" "$(id -u)" "$(id -g)" "$work" > "$work/passwd"
    printf '%s:x:%s:%s\n' "$group" "$(id -g)" "$user" > "$work/group"
    export LD_PRELOAD="$TEST_NSS_WRAPPER" NSS_WRAPPER_PASSWD="$work/passwd" NSS_WRAPPER_GROUP="$work/group"
fi
ssh-keygen -q -t ecdsa -b 256 -N '' -f "$work/client"
ssh-keygen -q -t ecdsa -b 256 -N '' -f "$work/wrong"
bash "$source_dir/ssh-init.sh" "$prefix"
sh "$source_dir/ftp-profile.sh" "$prefix"
perl "$source_dir/http-forwarding.pl" "$http_service"
"$ssh_service" init "$work/client.pub" > "$work/init.log"
"$prefix/lib/service-camouflage/dropbearkey" -y -f "$work/keys/hostkey" |
    awk '$1 == "ssh-ed25519" {print $2}' | base64 -d > "$work/host.blob"
openssl rand 256 > "$work/wrong.blob"
mkdir "$work/ftp-home"
hash=$(printf '%s' "$password" | openssl passwd -6 -stdin)
printf 'transfer:%s:%s:%s:FTP:%s:/bin/sh\n' "$hash" "$(id -u)" "$(id -g)" "$work/ftp-home" > "$work/users"
printf '%s:x:%s:transfer\n' "$group" "$(id -g)" > "$work/groups"
chmod 600 "$work/users" "$work/groups"
if [[ $(sha256sum "$data/nmap-service-probes" | cut -d' ' -f1) != 57cc029b3610a55124e35bf1cb4830010ecf19d678298bafbee2ed8482bb4239 ]]; then
    echo 'Unexpected Nmap probe database' >&2; exit 1
fi
nmap_hash=$(sha256sum "$nmap" | cut -d' ' -f1)
printf 'condition\thttp\tssh\tftp\tapplication_checks\n' > "$work/summary.tsv"
printf 'phase\tcheck\tvalue\n' > "$work/observations.tsv"
measurement_failed=0
record_mismatch() {
    printf 'Measurement mismatch: %s\n' "$1" >&2
    measurement_failed=1
}
app_pid= proxy_pid= ssh_pid= ftp_pid=
stop_case() {
    local pid
    for pid in "$proxy_pid" "$ssh_pid" "$ftp_pid" "$app_pid"; do
        if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    done
    app_pid= proxy_pid= ssh_pid= ftp_pid=
}
trap stop_case EXIT
wait_port() {
    local pid=$1 port=$2 attempt
    for ((attempt=0; attempt<100; attempt++)); do
        if ! kill -0 "$pid" 2>/dev/null; then echo "Listener exited on port $port" >&2; exit 1; fi
        if (echo > "/dev/tcp/127.0.0.1/$port") 2>/dev/null; then return; fi
        sleep .05
    done
    echo "Listener unavailable on port $port" >&2
    exit 1
}
ftp_config() {
    local active=$1
    cat > "$work/proftpd.conf" <<EOF
ModulePath "${TEST_PROFTPD_MODULES:-/usr/lib/proftpd}"
LoadModule mod_xfer.c
ServerName LocalFTP
ServerType standalone
DefaultAddress 127.0.0.1
SocketBindTight on
UseIPv6 off
UseReverseDNS off
Port $ftp
User $user
Group $group
AuthOrder mod_auth_file.c
AuthUserFile "$work/users"
AuthGroupFile "$work/groups"
RequireValidShell off
UseFtpUsers off
AuthPAM off
WtmpLog off
TransferLog none
ControlsEngine off
CapabilitiesEngine off
SystemLog "$work/proftpd.log"
PidFile "$work/proftpd.pid"
ScoreboardFile "$work/scoreboard"
AllowOverwrite on
EOF
    if [[ $active != direct ]]; then
        "$prefix/bin/service-camouflage-ftp" "$active" "$work/ftp-presentation"
        printf 'Include "%s/ftp-presentation/presentation.conf"\n' "$work" >> "$work/proftpd.conf"
    fi
    printf 'ServerIdent on\n' >> "$work/proftpd.conf"
}
ssh_client() {
    "$work/ssh-exec" "$ssh" "$user" "$work/$1.pub" "$work/$1" "$work/$2.blob" "${@:3}"
}
curl_local() {
    curl -q --noproxy '*' --max-time 8 "$@"
}
check_app() {
    local previous=$1 size=$2 upload="$work/next-payload" status
    # Keep the last successful write for the persistence checks below.
    openssl rand "$size" > "$upload"
    status=$(curl_local -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$web/state")
    [[ $status == 401 ]]
    status=$(curl_local -sS -o /dev/null -w '%{http_code}' \
        -H "Authorization: Bearer ${password}0" "http://127.0.0.1:$web/state")
    [[ $status == 401 ]]
    curl_local -fsS -i -X OPTIONS "http://127.0.0.1:$web/state" |
        grep -qi 'Access-Control-Allow-Origin: https://example.test'
    if [[ $previous == yes ]]; then
        curl_local -fsS -H "Authorization: Bearer $password" "http://127.0.0.1:$web/state" > "$work/download"
        cmp "$work/payload" "$work/download"
    fi
    status=$(curl_local -sS -o /dev/null -w '%{http_code}' -H "authorization: Bearer $password" \
        -T "$upload" "http://127.0.0.1:$web/state")
    [[ $status == 204 ]]
    status=$(curl_local -sS -o "$work/download" -w '%{http_code}' \
        -H "aUtHoRiZaTiOn: Bearer $password" "http://127.0.0.1:$web/state")
    [[ $status == 200 ]]
    cmp "$upload" "$work/download"
    curl_local -fsS -I -H "Authorization: Bearer $password" "http://127.0.0.1:$web/state" |
        tr -d '\r' | grep -iqx "Content-Length: $size"
    if ssh_client client wrong > /dev/null 2>&1; then echo 'Accepted wrong host key' >&2; exit 1
    else [[ $? == 2 ]] || exit 1; fi
    if ssh_client wrong host > /dev/null 2>&1; then echo 'Accepted wrong client key' >&2; exit 1
    else [[ $? == 3 ]] || exit 1; fi
    [[ $(ssh_client client host) == ready ]]
    if [[ $previous == yes ]]; then ssh_client client host read "$work/sftp.bin" "$work/payload"; fi
    ssh_client client host write "$work/sftp.bin" "$upload"
    ssh_client client host read "$work/sftp.bin" "$upload"
    local ftp_url="ftp://127.0.0.1:$ftp/object"
    if [[ $previous == yes ]]; then
        curl_local -fsS --user "transfer:$password" "$ftp_url" > "$work/download"
        cmp "$work/payload" "$work/download"
    fi
    curl_local -fsS --user "transfer:$password" -T "$upload" "$ftp_url"
    curl_local -fsS --user "transfer:$password" "$ftp_url" > "$work/download"
    cmp "$upload" "$work/download"
    local ftp_exit=0 ftp_reply
    ftp_reply=$(curl_local -s -o /dev/null -w '%{response_code}' --user transfer:wrong "$ftp_url") || ftp_exit=$?
    if [[ $ftp_exit != 67 || $ftp_reply != 530 ]]; then
        echo "Expected FTP authentication denial (530), got reply $ftp_reply and curl exit $ftp_exit" >&2
        exit 1
    fi
    mv -- "$upload" "$work/payload"
}
product_for_port() {
    [[ -s "$work/$2.xml" ]] || { echo "Empty or missing $2.xml" >&2; return 1; }
    PORT_ID="$1" perl -0777 -ne '
        die "Incomplete scan in $ARGV\n"
            unless m{<runstats>\s*<finished\b[^>]*\bexit="success"[^>]*>.*?</runstats>\s*</nmaprun>\s*$}s;
        my @ports = m{<port protocol="tcp" portid="\Q$ENV{PORT_ID}\E">(.*?)</port>}sg;
        die "Missing or ambiguous open TCP port $ENV{PORT_ID} in $ARGV\n"
            unless @ports == 1 && $ports[0] =~ /<state state="open"/;
        # Nmap may legitimately omit the service or report only a table lookup.
        if ($ports[0] =~ /<service\b([^>]*)>/) {
            my $service = $1;
            die "Missing service method in $ARGV\n" unless $service =~ /\bmethod="(probed|table)"/;
            my $method = $1;
            print "$1\n" if $method eq "probed" && $service =~ /\bproduct="([^"]*)"/;
        }
    ' "$work/$2.xml"
}
fragmented_sip() {
    exec 9<> "/dev/tcp/127.0.0.1/$web"
    printf 'OPTIONS si' >&9
    sleep .03
    printf 'p:example.test SIP/2.0\r\n\r\n' >&9
    cat <&9 > "$work/sip-response"
    exec 9<&-
    exec 9>&-
    printf 'HTTP/1.0 200 OK\r\nAllow: OPTIONS, GET, HEAD, POST\r\nContent-Length: 0\r\nConnection: close\r\n\r\n' > "$work/expected-sip"
    cmp "$work/sip-response" "$work/expected-sip"
}
check_count() {
    local report=$1 key=$2 expected=$3 actual
    # Only consume the packaged checker's structured output from this Nmap invocation.
    actual=$(COUNT_KEY="$key" perl -0777 -ne '
        while (m{<script\b[^>]*\bid="service-camouflage-check"[^>]*>(.*?)</script>}sg) {
            my $body = $1;
            my ($summary, $ports) = split /<table key="ports">/, $body, 2;
            die "No completed port comparison in $ARGV\n" unless defined $ports
                && $summary =~ m{<elem key="status">compared</elem>};
            while ($summary =~ m{<elem key="\Q$ENV{COUNT_KEY}\E">([0-9]+)</elem>}g) { print "$1\n" }
        }' "$work/$report.xml")
    [[ $actual =~ ^[0-9]+$ ]] || { echo "$report: missing or ambiguous $key" >&2; return 1; }
    printf '%s\t%s\t%s\n' "$report" "$key" "$actual" >> "$work/observations.tsv"
    if [[ $actual != "$expected" ]]; then
        record_mismatch "$report: $key=$actual, expected $expected"
    fi
}
for condition in direct passthrough active restored; do
    mode=normal
    [[ $condition == active ]] && mode=active
    app_port=$upstream
    [[ $condition == direct || $condition == restored ]] && app_port=$web
    "$work/http-fixture" "$app_port" "$password" "$work/state.bin" > "$work/$condition-app.log" 2>&1 &
    app_pid=$!
    wait_port "$app_pid" "$app_port"
    if [[ $condition == passthrough || $condition == active ]]; then
        "$http_service" "$mode" "127.0.0.1:$web" "127.0.0.1:$upstream" > "$work/$condition-http.log" 2>&1 &
        proxy_pid=$!
        wait_port "$proxy_pid" "$web"
    fi
    "$ssh_service" "$mode" "127.0.0.1:$ssh" > "$work/$condition-ssh.log" 2>&1 &
    ssh_pid=$!
    if [[ $condition == direct ]]; then ftp_config direct; else ftp_config "$mode"; fi
    proftpd -n -c "$work/proftpd.conf" > "$work/$condition-ftp.log" 2>&1 &
    ftp_pid=$!
    wait_port "$ssh_pid" "$ssh"
    wait_port "$ftp_pid" "$ftp"
    previous=yes
    [[ $condition == direct ]] && previous=no
    check_app "$previous" 65536
    printf '%s\tapplication_before\tpass\n' "$condition" >> "$work/observations.tsv"
    check_args=()
    if [[ $condition == active || $condition == restored ]]; then
        check_args=(--script "$verifier" --script-args 'service-camouflage-check.live=1,service-camouflage-check.normal=passthrough.xml')
    fi
    (cd "$work" && timeout 180 "$nmap" --datadir "$data" --unprivileged -sT -Pn -n -sV --version-intensity 7 \
        "${check_args[@]}" -p "$web,$ssh,$ftp" -oX "$condition.xml" 127.0.0.1 > "$condition-nmap.log")
    if [[ $condition == active || $condition == restored ]]; then
        observed=0
        [[ $condition != active ]] || observed=3
        check_count "$condition" observed_ports "$observed"
    fi
    http_product=$(product_for_port "$web" "$condition")
    ssh_product=$(product_for_port "$ssh" "$condition")
    ftp_product=$(product_for_port "$ftp" "$condition")
    check_app yes 1021
    printf '%s\tapplication_after\tpass\n' "$condition" >> "$work/observations.tsv"
    if [[ $condition == active ]]; then
        fragmented_sip
        if [[ -n $banner_script ]]; then
            timeout 180 "$nmap" --datadir "$data" --unprivileged -sT -Pn -n -sV --version-all \
                -p "$web,$ssh,$ftp" --script "$banner_script" \
                --script-args 'banner.sample_size=3,banner.min_responses=2,banner.timeout=3s' \
                -oX "$work/banner-pr.xml" 127.0.0.1 > "$work/banner-pr.log"
            grep -o '<elem key="verdict">[^<]*' "$work/banner-pr.xml" |
                sed 's/<elem key="verdict">//' > "$work/banner-pr-verdict.txt"
            [[ -s "$work/banner-pr-verdict.txt" ]]
        fi
        if [[ $http_product != 'Dionaea Honeypot httpd' ||
              $ssh_product != 'SSHTroll ssh honeypot' ||
              $ftp_product != 'Dionaea honeypot ftpd' ]]; then
            record_mismatch "$condition: one or more expected products missing (see summary.tsv)"
        fi
    else
        if [[ $http_product == 'Dionaea Honeypot httpd' ||
              $ssh_product == 'SSHTroll ssh honeypot' ||
              $ftp_product == 'Dionaea honeypot ftpd' ]]; then
            record_mismatch "$condition: unexpected presentation in a control (see summary.tsv)"
        fi
    fi
    printf '%s\t%s\t%s\t%s\tpass\n' "$condition" "$http_product" "$ssh_product" "$ftp_product" >> "$work/summary.tsv"
    printf '%s: %s | %s | %s\n' "$condition" "$http_product" "$ssh_product" "$ftp_product"
    stop_case
done
compare_captures() {
    local baseline=$1 report=$2
    (cd "$work" && "$nmap" --datadir "$data" --unprivileged -n --script "$verifier" \
        --script-args "service-camouflage-check.normal=$baseline.xml,service-camouflage-check.active=active.xml,service-camouflage-check.restored=restored.xml" \
        -oX "$report.xml" > "$report.log")
    check_count "$report" changed_ports 3
}
compare_captures passthrough presentation-check
compare_captures direct direct-presentation-check
[[ $(sha256sum "$nmap" | cut -d' ' -f1) == "$nmap_hash" ]]
[[ $(sha256sum "$data/nmap-service-probes" | cut -d' ' -f1) == 57cc029b3610a55124e35bf1cb4830010ecf19d678298bafbee2ed8482bb4239 ]]
if (( measurement_failed )); then
    echo "Measurement mismatch: $work/observations.tsv and $work/summary.tsv" >&2
    exit 1
fi
echo "pass: $work/summary.tsv"
