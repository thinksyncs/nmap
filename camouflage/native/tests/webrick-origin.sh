#!/usr/bin/env bash
# Point RUBY_BIN at a Ruby with the webrick gem installed. All requests stay on loopback.
set -euo pipefail
if (( $# != 2 )); then echo 'Usage: webrick-origin.sh PACKAGE_USR NEW_DIRECTORY' >&2; exit 2; fi
prefix=$(realpath -e -- "$1")
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ruby=${RUBY_BIN:-ruby}
stock=$("$ruby" -rwebrick -e 'puts WEBrick::Config::HTTP[:ServerSoftware]')
[[ $stock == WEBrick/* ]] || { echo "Expected an unmodified WEBrick default, got $stock" >&2; exit 1; }
umask 077
mkdir -- "$2"
work=$(realpath -- "$2")
mkdir "$work/www"
printf 'WEBrick application home\n' > "$work/www/index.html"
printf 'initial state\0\377\n' > "$work/initial.payload"
cp -- "$work/initial.payload" "$work/state.bin"
previous="$work/initial.payload"
export TEST_PASSWORD
TEST_PASSWORD=$(openssl rand -hex 24)
auth=(--basic --user "operator:$TEST_PASSWORD")
read -r public backend < <("$ruby" -rsocket -e '
  sockets = Array.new(2) { TCPServer.new("127.0.0.1", 0) }; puts sockets.map { |s| s.addr[1] }.join(" ")')
printf 'phase\tpublic_port\torigin_port\tserver\tstate_before_sha256\tstate_after_sha256\n' > "$work/observations.tsv"

pids=()
stop_services() {
    if (( ${#pids[@]} )); then
        kill "${pids[@]}" 2>/dev/null || true
        for pid in "${pids[@]}"; do wait "$pid" || true; done
        pids=()
    fi
}
trap stop_services EXIT
wait_ready() {
    local pid=$1 port=$2 log=$3
    for ((tries=0; tries<100; tries++)); do
        if ! kill -0 "$pid" 2>/dev/null; then cat "$log" >&2; return 1; fi
        if curl -q --noproxy '*' -fs --max-time 1 "http://127.0.0.1:$port/" -o /dev/null; then return; fi
        sleep 0.05
    done
    echo "Timed out waiting for $phase on $port" >&2; return 1
}
request() {
    local name=$1 port=$2 expected=$3 path=$4 status
    shift 4
    headers="$work/$phase-$name.head"
    body="$work/$phase-$name.body"
    status=$(curl -q --noproxy '*' --silent --show-error --max-time 5 --dump-header "$headers" \
        --output "$body" --write-out '%{http_code}' "$@" "http://127.0.0.1:$port/$path")
    [[ $status == "$expected" ]] || { echo "$phase $name returned $status; expected $expected" >&2; exit 1; }
    # Check the observed value and reject duplicate, differently cased Server fields.
    perl -ne 'BEGIN { $want = shift @ARGV }; push @v, $1 if /^Server:\s*([^\r\n]+)\r$/i;
        END { die "Unexpected Server header(s) in $ARGV: [@v]\n" unless @v == 1 && $v[0] eq $want }' "$server" "$headers"
}
check_footer() {
    # Match the native error-page address, not an unrelated mention in its body.
    perl -0777 -ne 'BEGIN { $want = shift @ARGV }; die "Missing WEBrick 404 footer in $ARGV\n"
        unless m{<ADDRESS>\s*\Q$want\E at\s+[^<]+</ADDRESS>}i' "$server" "$body"
}

for phase in direct passthrough active restored; do
    origin=$public
    server=$stock
    preload=()
    if [[ $phase == passthrough || $phase == active ]]; then origin=$backend; fi
    if [[ $phase == active ]]; then
        server='HoneydHTTP/0.1 Python/2.4.6'
        preload=(-r "$prefix/share/service-camouflage/origins/webrick-honeyd.rb")
    fi
    "$ruby" "${preload[@]}" "$tests/webrick-origin-app.rb" "$work" "$origin" > "$work/$phase-site.log" 2>&1 &
    pids+=("$!")
    wait_ready "$!" "$origin" "$work/$phase-site.log"
    if [[ $origin != "$public" ]]; then
        mode=normal
        [[ $phase == active ]] && mode=active
        "$prefix/bin/service-camouflage-http" "$mode" "127.0.0.1:$public" "127.0.0.1:$origin" > "$work/$phase-relay.log" 2>&1 &
        pids+=("$!")
        wait_ready "$!" "$public" "$work/$phase-relay.log"
        request origin-missing "$origin" 404 missing
        check_footer
    fi
    request index "$public" 200 ''
    cmp "$work/www/index.html" "$body"
    request missing "$public" 404 missing
    check_footer
    request head "$public" 200 '' -X HEAD --ignore-content-length -H 'Connection: close'
    [[ ! -s $body ]]
    request options "$public" 200 state -X OPTIONS "${auth[@]}"
    perl -ne 'if (/^Allow:(.*)/i) { %seen = map { $_ => 1 } $1 =~ /([A-Z]+)/g }
        END { die "Missing GET, HEAD, OPTIONS or PUT in $ARGV\n" if grep { !$seen{$_} } qw(GET HEAD OPTIONS PUT) }' "$headers"
    request unauthenticated "$public" 401 state
    grep -iq '^WWW-Authenticate: Basic ' "$headers"
    request denied-write "$public" 401 state -X PUT --user "operator:${TEST_PASSWORD}x" --data-binary wrong
    request before "$public" 200 state "${auth[@]}"
    cmp "$previous" "$body"
    before=$(sha256sum "$body")
    previous="$work/$phase.payload"
    openssl rand 65536 > "$previous"
    request write "$public" 204 state -X PUT "${auth[@]}" --data-binary "@$previous"
    request after "$public" 200 state "${auth[@]}"
    cmp "$previous" "$body"
    cmp "$previous" "$work/state.bin"
    after=$(sha256sum "$body")
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$phase" "$public" "$origin" "$server" "${before%% *}" "${after%% *}" >> "$work/observations.tsv"
    stop_services
done
cat "$work/observations.tsv"
