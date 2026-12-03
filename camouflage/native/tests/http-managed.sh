#!/usr/bin/env bash
# Exercise one real HAProxy listener reloading three profiles against a persistent HTTP application.
set -euo pipefail
if (( $# != 2 )); then echo 'Usage: http-managed.sh PACKAGE_USR NEW_DIRECTORY' >&2; exit 2; fi
prefix=$(realpath -e -- "$1")
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
service="$prefix/bin/service-camouflage-http"
selector="$prefix/bin/service-camouflage-http-profile"
umask 077
mkdir -- "$2"
out=$(realpath -- "$2")
work=$(mktemp -d)
directory="$work/profile"
app_pid= master= stub_pid=
stop_proxy() {
    if [[ -n $master ]]; then kill "$master" 2>/dev/null || true; wait "$master" || true; master=; fi
}
cleanup() {
    stop_proxy
    if [[ -n $stub_pid ]]; then kill "$stub_pid" 2>/dev/null || true; wait "$stub_pid" || true; fi
    if [[ -n $app_pid ]]; then kill "$app_pid" 2>/dev/null || true; wait "$app_pid" || true; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
cc -Wall -Wextra -Werror -O2 "$tests/http-fixture.c" -o "$work/application"
token=$(openssl rand -hex 24)
auth=(-H "Authorization: Bearer $token")
printf 'initial\000\377\n' > "$work/previous"
cp "$work/previous" "$work/state.bin"
printf 'healthy\n' > "$work/healthy"
printf 'application profile\n' > "$work/profile-page"
"$work/application" 0 "$token" "$work/state.bin" > "$work/backend.port" &
app_pid=$!
for ((i=0; i<100; i++)); do [[ -s $work/backend.port ]] && break; kill -0 "$app_pid"; sleep 0.05; done
read -r backend < "$work/backend.port"
read -r public spare _ < <("$work/application" ports)
listen="127.0.0.1:$public"
origin="127.0.0.1:$backend"
printf 'phase\tport\tpid\tselected\tloaded\tserver\n' > "$out/observations.tsv"
printf 'phase\tbytes\tprevious_sha256\tstored_sha256\n' > "$out/transfers.tsv"
printf 'control\tresult\n' > "$out/controls.tsv"

check_status() {
    local selected=$1 loaded=$2 result
    # A graceful reload is asynchronous; the prior worker can still serve its UNIX socket.
    local until_time=$((SECONDS + 10))
    while (( SECONDS < until_time )); do
        if result=$("$selector" status "$directory") && grep -Fxq "selected=$selected" <<< "$result" &&
            grep -Fxq "loaded=$loaded" <<< "$result"; then return; fi
        if [[ -n $master ]]; then kill -0 "$master"; fi
        sleep 0.05
    done
    echo "Expected selected=$selected loaded=$loaded; observed: $result" >&2
    return 1
}
start_proxy() {
    "$service" "$@" "$listen" "$origin" > "$work/proxy.log" 2>&1 &
    master=$!
    for ((i=0; i<100; i++)); do
        if ! kill -0 "$master" 2>/dev/null; then break; fi
        if curl -q --noproxy '*' -fs --max-time 1 "http://$listen/health" -o /dev/null; then return; fi
        sleep 0.05
    done
    cat "$work/proxy.log" >&2
    return 1
}
check_server() {
    perl -ne 'BEGIN { $want=shift @ARGV }; push @v, $1 if /^Server:[ \t]*([^\r\n]+)\r$/i;
        END { die "Expected one $want Server field in $ARGV; found [@v]\n" unless @v == 1 && $v[0] eq $want;
              print "$v[0]\n" }' "$1" "$2"
}
request() {
    local expected=$1 path=$2 code
    shift 2
    code=$(curl -q --noproxy '*' --silent --show-error --max-time 5 -D "$work/headers" -o "$work/body" \
        -w '%{http_code}' "$@" "http://$listen/$path")
    [[ $code == "$expected" ]] || { echo "$phase $path returned $code, expected $expected" >&2; exit 1; }
    observed_server=$(check_server "$server" "$work/headers")
}
observe() {
    local selected=$2 loaded=$3
    phase=$1
    server=legitimate-service
    [[ $loaded != honeyd ]] || server='HoneydHTTP/0.1 Python/2.4.6'
    if [[ $selected == legacy ]]; then selected=unmanaged; loaded=unmanaged; else check_status "$selected" "$loaded"; fi
    request 200 health
    cmp "$work/healthy" "$work/body"
    request 200 profile
    cmp "$work/profile-page" "$work/body"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$phase" "$public" "$master" "$selected" "$loaded" "$observed_server" >> "$out/observations.tsv"
}
application_checks() {
    local bytes=$1 before after
    request 401 state -X PUT -H "Authorization: Bearer ${token}x" --data-binary rejected
    request 200 state "${auth[@]}"
    cmp "$work/previous" "$work/body"
    before=$(sha256sum "$work/body")
    openssl rand "$bytes" > "$work/previous"
    request 204 state -X PUT "${auth[@]}" --data-binary "@$work/previous"
    request 200 state "${auth[@]}"
    cmp "$work/previous" "$work/body"
    cmp "$work/previous" "$work/state.bin"
    after=$(sha256sum "$work/body")
    printf '%s\t%s\t%s\t%s\n' "$phase" "$bytes" "${before%% *}" "${after%% *}" >> "$out/transfers.tsv"
}

reject_master() {
    local dir=$1 code=0
    timeout -k 1 5 "$service" run "$dir" "127.0.0.1:$spare" "$origin" > "$work/rejected.log" 2>&1 || code=$?
    # A server which starts and is then killed by timeout did not reject the operation.
    [[ $code == 1 ]] || { echo "Expected rejected master; got $code" >&2; cat "$work/rejected.log" >&2; exit 1; }
}
check_status unset unavailable
[[ ! -e $directory ]]
printf 'status-on-absent-directory\tleft absent\n' >> "$out/controls.tsv"
printf 'Operator-owned content\n' > "$work/sentinel"
for kind in regular symlink; do
    conflict="$work/$kind"
    "$selector" normal "$conflict" > /dev/null
    if [[ $kind == regular ]]; then cp "$work/sentinel" "$conflict/status.sock"; else ln -s "$work/sentinel" "$conflict/status.sock"; fi
    inode=$(stat -c '%d:%i' "$conflict/status.sock")
    reject_master "$conflict"
    [[ $(stat -c '%d:%i' "$conflict/status.sock") == "$inode" && $(cat "$conflict/status.sock") == 'Operator-owned content' ]]
    if [[ $kind == symlink ]]; then [[ $(readlink "$conflict/status.sock") == "$work/sentinel" ]]; fi
    printf '%s-status-path\trejected and preserved\n' "$kind" >> "$out/controls.tsv"
done

foreign="$work/stalled"
"$selector" normal "$foreign" > /dev/null
perl -MIO::Socket::UNIX -e '
    my ($socket, $capture) = @ARGV;
    my $listener = IO::Socket::UNIX->new(Type=>SOCK_STREAM, Local=>$socket, Listen=>1) or die $!;
    chmod 0600, $socket or die $!;
    my $client = $listener->accept() or die $!;
    open my $file, ">", $capture or die $!;
    print {$file} scalar <$client>; close $file;
    sleep 10;' "$foreign/status.sock" "$work/query" &
stub_pid=$!
for ((i=0; i<100; i++)); do [[ -S $foreign/status.sock && $(stat -c %a "$foreign/status.sock") == 600 ]] && break; kill -0 "$stub_pid"; sleep 0.05; done
timeout 5 "$selector" status "$foreign" > "$work/stalled.status"
grep -Fxq 'loaded=unavailable' "$work/stalled.status"
[[ $(tr -d '\r\n' < "$work/query") == 'GET /profile HTTP/1.1' ]]
kill "$stub_pid"; wait "$stub_pid" || true; stub_pid=
printf 'silent-foreign-socket\tbounded read-only query; unavailable\n' >> "$out/controls.tsv"
for mode in normal active honeyd; do
    start_proxy "$mode"
    observe "legacy-$mode" legacy "$mode"
    stop_proxy
done
"$selector" normal "$directory"
check_status normal unavailable
start_proxy run "$directory"
observe initial normal normal
inode=$(stat -c '%d:%i' "$directory/status.sock")
reject_master "$directory"
[[ $(stat -c '%d:%i' "$directory/status.sock") == "$inode" ]]
check_status normal normal
printf 'second-master-different-port\trejected; original socket retained\n' >> "$out/controls.tsv"
# Query the worker directly and verify it rejects requests outside the read-only contract.
timeout 5 perl -MIO::Socket::UNIX -e '
    print "method\tpath\tstatus\n";
    for my $case (["GET", "/profile"], ["POST", "/profile"], ["GET", "/other"]) {
        my ($method, $path) = @$case;
        my $s = IO::Socket::UNIX->new(Type=>SOCK_STREAM, Peer=>$ARGV[0]) or die $!;
        print {$s} "$method $path HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nContent-Length: 0\r\n\r\n";
        local $/; my $reply = <$s> // "";
        my ($code) = $reply =~ /\AHTTP\/1\.[01] (\d{3})\b/;
        die "Missing HTTP status for $method $path\n" unless defined $code;
        if ($method eq "GET" && $path eq "/profile") {
            die "Unexpected live profile\n" unless $code == 200 && $reply =~ /\r\n\r\nnormal\z/;
        } else {
            die "Unexpected status $code for $method $path\n" unless $code >= 400 && $code < 500;
        }
        print "$method\t$path\t$code\n";
    }
' "$directory/status.sock" > "$out/status-requests.tsv"
check_status normal normal
printf 'worker-readonly-endpoint\tGET accepted; POST and other path rejected; state preserved\n' >> "$out/controls.tsv"
application_checks 65536
loaded=normal
for selected in active honeyd normal; do
    "$selector" "$selected" "$directory"
    observe "pending-$selected" "$selected" "$loaded"
    if [[ $selected == honeyd ]]; then
        # Confirm the old worker has forwarded the authorized request before reloading it.
        exec {held}<>"/dev/tcp/127.0.0.1/$public"
        openssl rand 1024 > "$work/inflight"
        printf 'PUT /state HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer %s\r\nContent-Length: 1024\r\nExpect: 100-continue\r\nConnection: close\r\n\r\n' "$token" >&"$held"
        if ! IFS= read -r -t 5 -u "$held" interim || [[ $interim != $'HTTP/1.1 100 Continue\r' ]] ||
            ! IFS= read -r -t 5 -u "$held" blank || [[ $blank != $'\r' ]]; then
            echo 'The origin did not acknowledge the in-flight request before reload' >&2; exit 1
        fi
    fi
    kill -USR2 "$master"
    check_status "$selected" "$selected"
    if [[ $selected == honeyd ]]; then
        cat "$work/inflight" >&"$held"
        timeout 5 cat <&"$held" > "$work/held.reply"
        exec {held}>&-
        grep -q '^HTTP/1.0 204 ' "$work/held.reply"
        previous_server=$(check_server legitimate-service "$work/held.reply")
        cmp "$work/inflight" "$work/state.bin"
        cp "$work/inflight" "$work/previous"
        printf 'port\tloaded_after_reload\theld_response_status\theld_response_server\tstored_bytes\n%s\thoneyd\t204\t%s\t1024\n' \
            "$public" "$previous_server" > "$out/continuity.tsv"
    fi
    observe "loaded-$selected" "$selected" "$selected"
    application_checks 4096
    loaded=$selected
done
stop_proxy
check_status normal unavailable
printf 'public-profile-route\tapplication content in every mode\n' >> "$out/controls.tsv"
cat "$out/observations.tsv" "$out/continuity.tsv"
