#!/usr/bin/env bash
# Verify HTTP/1.1 Early Hints through the packaged TCP relay on loopback.
set -euo pipefail
if (( $# != 2 )); then echo 'Usage: lighttpd-origin.sh PACKAGE_USR NEW_DIRECTORY' >&2; exit 2; fi
prefix=$(realpath -e -- "$1")
origins="$prefix/share/service-camouflage/origins"
IFS= read -r branded < "$origins/server-software.txt"
site_tag='ExampleSite/1.0'
lighttpd=( "${LIGHTTPD_BIN:-lighttpd}" )
if [[ -n ${LIGHTTPD_MODULES:-} ]]; then lighttpd+=( -m "$LIGHTTPD_MODULES" ); fi
umask 077
mkdir -- "$2"
work=$(realpath -- "$2")
mkdir "$work/site"
ln -s -- "$origins/lighttpd-honeyd.conf" "$work/origin.conf"
export LIGHTTPD_TEST_DIR="$work"
read -r public origin < <(perl -MIO::Socket::INET -e '
    my @s = map { IO::Socket::INET->new(LocalAddr=>"127.0.0.1", LocalPort=>0, Listen=>1) or die $! } 1..2;
    print join(" ", map { $_->sockport } @s), "\n";')
cat > "$work/site/page.cgi" <<'PERL'
use strict;
use warnings;
binmode STDOUT;
$| = 1;
my $software = $ENV{SERVER_SOFTWARE} // die "Missing SERVER_SOFTWARE";
my $body = "Application page\n";
print "Status: 103 Early Hints\r\nServer: $software\r\nLink: </style.css>; rel=preload; as=style\r\n\r\n";
print "Status: 200 OK\r\nServer: $software\r\nContent-Type: text/plain\r\nContent-Length: ", length($body), "\r\n\r\n", $body;
PERL
printf 'Application page\n' > "$work/expected.body"
printf 'phase\tpublic_port\troute\tstatus\tserver\tlink\n' > "$work/observations.tsv"
pids=()
stop_services() {
    local pid
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
    for pid in "${pids[@]}"; do wait "$pid" 2>/dev/null || true; done
    pids=()
}
trap stop_services EXIT

request() {
    local route=$1 capture="$work/$phase-$1"
    curl -q --noproxy '*' --http1.1 --max-time 5 -sS -D "$capture.head" -o "$capture.body" "http://127.0.0.1:$public/$route"
    perl - "$capture.head" "$phase" "$public" "$route" "$expected" <<'PERL' >> "$work/observations.tsv"
use strict;
use warnings;
my ($file, $phase, $port, $route, $expected) = @ARGV;
open my $fh, '<:raw', $file or die "$file: $!";
my @blocks = split /\r\n\r\n/, do { local $/; <$fh> };
my @statuses = $route eq 'page.cgi' ? (103, 200) : (404);
die "Unexpected response count in $file\n" unless @blocks == @statuses;
for my $block (@blocks) {
    my ($line, @headers) = split /\r\n/, $block;
    my ($status) = $line =~ m{\AHTTP/1\.1 (\d{3})\b};
    die "Unexpected status in $file: $line\n" unless defined $status && $status == shift @statuses;
    my @server = map { /^Server:[ \t]*(.+?)\s*$/i ? ($1) : () } @headers;
    die "Unexpected Server in $file: @server\n" unless @server == 1 && $server[0] eq $expected;
    my @link = map { /^Link:[ \t]*(.+?)\s*$/i ? ($1) : () } @headers;
    die "Unexpected Early Hints Link in $file\n" if $status == 103 &&
        !(@link == 1 && $link[0] eq '</style.css>; rel=preload; as=style');
    print join("\t", $phase, $port, $route, $status, $server[0], join(', ', @link)), "\n";
}
PERL
}

for phase in normal active restored; do
    mode=normal
    expected=$site_tag
    cat > "$work/lighttpd.conf" <<EOF
server.document-root = env.LIGHTTPD_TEST_DIR + "/site"
server.upload-dirs = (env.LIGHTTPD_TEST_DIR)
server.bind = "127.0.0.1"
server.port = $origin
server.tag = "$site_tag"
server.modules += ( "mod_cgi" )
cgi.assign = ( ".cgi" => "/usr/bin/perl" )
EOF
    if [[ $phase == active ]]; then
        mode=active
        expected=$branded
        printf 'include "origin.conf"\n' >> "$work/lighttpd.conf"
    fi
    "${lighttpd[@]}" -tt -f "$work/lighttpd.conf"
    "${lighttpd[@]}" -D -f "$work/lighttpd.conf" > "$work/$phase-site.log" 2>&1 &
    pids+=("$!")
    "$prefix/bin/service-camouflage-http" "$mode" "127.0.0.1:$public" "127.0.0.1:$origin" > "$work/$phase-relay.log" 2>&1 &
    pids+=("$!")
    for ((i=0; i<100; i++)); do
        kill -0 "${pids[@]}" || { cat "$work/$phase-"{site,relay}.log >&2; exit 1; }
        if curl -q --noproxy '*' --max-time 1 -fs "http://127.0.0.1:$public/page.cgi" -o /dev/null; then break; fi
        sleep 0.05
    done
    if (( i == 100 )); then echo "Failed to reach $phase CGI on port $public" >&2; exit 1; fi
    request page.cgi
    cmp "$work/$phase-page.cgi.body" "$work/expected.body"
    request missing
    grep -Fq '404 Not Found' "$work/$phase-missing.body"
    if [[ $phase != normal ]]; then cmp "$work/normal-missing.body" "$work/$phase-missing.body"; fi
    stop_services
done
cat "$work/observations.tsv"
