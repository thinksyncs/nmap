#!/usr/bin/env bash
# Exercise the packaged HTTP profiles against one persistent application on loopback.
set -euo pipefail
if (( $# != 2 )); then
    echo 'Usage: http-server-header.sh PACKAGE_USR NEW_DIRECTORY' >&2
    exit 2
fi
service=$(realpath -e -- "$1/bin/service-camouflage-http")
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
umask 077
mkdir -- "$2"
work=$(realpath -- "$2")
cc -Wall -Wextra -Werror -O2 "$tests/http-fixture.c" -o "$work/http-fixture"
token=$(openssl rand -hex 24)
proxy_pid=
app_pid=
stop_proxy() {
    if [[ -n $proxy_pid ]]; then
        kill "$proxy_pid" 2>/dev/null || true
        wait "$proxy_pid" || true
        proxy_pid=
    fi
}
cleanup() {
    stop_proxy
    if [[ -n $app_pid ]]; then
        kill "$app_pid" 2>/dev/null || true
        wait "$app_pid" || true
    fi
}
trap cleanup EXIT
"$work/http-fixture" 0 "$token" "$work/state.bin" > "$work/backend.port" &
app_pid=$!
for ((i=0; i<100; i++)); do
    [[ -s $work/backend.port ]] && break
    kill -0 "$app_pid"
    sleep 0.05
done
read -r backend < "$work/backend.port"
read -r public _ < <("$work/http-fixture" ports)
url="http://127.0.0.1:$public"
auth=(-H "Authorization: Bearer $token")
printf 'healthy\n' > "$work/health.expected"
printf 'phase\tport\trequest\tstatus\tserver\n' > "$work/observations.tsv"

check_header() {
    local key=$1 value=$2
    perl -ne 'BEGIN { ($name, $wanted) = splice @ARGV, 0, 2 }
        push @got, $1 if /^\Q$name\E:[ \t]*([^\r\n]*)\r$/i;
        END { die "Expected one $name: $wanted in $ARGV; found [@got]\n"
                  unless @got == 1 && $got[0] eq $wanted }' "$key" "$value" "$headers"
}
request() {
    local name=$1 expected=$2 path=$3 status
    shift 3
    headers="$work/$phase-$name.head"
    body="$work/$phase-$name.body"
    status=$(curl -q --noproxy '*' --silent --show-error --max-time 5 \
        --dump-header "$headers" --output "$body" --write-out '%{http_code}' "$@" "$url/$path")
    [[ $status == "$expected" ]] || { echo "$phase $name returned $status; expected $expected" >&2; exit 1; }
    check_header Server "$server"
    printf '%s\t%s\t%s\t%s\t%s\n' "$phase" "$public" "$name" "$status" "$server" >> "$work/observations.tsv"
}

previous=
for phase in normal honeyd restored; do
    mode=normal
    server=legitimate-service
    if [[ $phase == honeyd ]]; then mode=honeyd; server='HoneydHTTP/0.1 Python/2.4.6'; fi
    "$service" "$mode" "127.0.0.1:$public" "127.0.0.1:$backend" > "$work/$phase-proxy.log" 2>&1 &
    proxy_pid=$!
    for ((i=0; i<100; i++)); do
        if ! kill -0 "$proxy_pid" 2>/dev/null; then cat "$work/$phase-proxy.log" >&2; exit 1; fi
        if curl -q --noproxy '*' -fs --max-time 1 "$url/health" -o /dev/null; then break; fi
        sleep 0.05
    done
    request health 200 health
    cmp "$body" "$work/health.expected"
    # Read to connection close, so unexpected body bytes in a HEAD response are observable.
    request head 200 health -X HEAD --ignore-content-length -H 'Connection: close'
    check_header Content-Length 8
    [[ ! -s $body ]]
    request options 204 state -X OPTIONS -H 'Origin: https://example.test'
    check_header Access-Control-Allow-Origin 'https://example.test'
    check_header Allow 'GET, HEAD, PUT, OPTIONS'
    [[ ! -s $body ]]
    request unauthorized 401 state
    request denied-write 401 state -X PUT -H "Authorization: Bearer ${token}x" --data-binary 'wrong'
    if [[ -n $previous ]]; then
        request persisted 200 state "${auth[@]}"
        cmp "$body" "$previous"
    else
        [[ ! -e $work/state.bin ]]
    fi
    previous="$work/$phase.payload"
    printf '%s\000\377\r\n' "$phase" > "$previous"
    request write 204 state -X PUT "${auth[@]}" --data-binary "@$previous"
    request read 200 state "${auth[@]}"
    cmp "$body" "$previous"
    cmp "$work/state.bin" "$previous"
    if [[ $phase == honeyd ]]; then
        exec {sip}<>"/dev/tcp/127.0.0.1/$public"
        printf 'OPTIONS sip:example.test SIP/2.0\r\n\r\n' >&"$sip"
        timeout 5 cat <&"$sip" > "$work/honeyd-sip.reply"
        exec {sip}>&-
        printf 'HTTP/1.0 200 OK\r\nAllow: OPTIONS, GET, HEAD, POST\r\nContent-Length: 0\r\nConnection: close\r\n\r\n' |
            cmp - "$work/honeyd-sip.reply"
    fi
    stop_proxy
done
echo "Passed normal, honeyd and restored HTTP on port $public. Results in $work/observations.tsv"
