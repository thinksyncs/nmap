#!/usr/bin/env bash
# Replay public 1.2.0 captures with the stock Recog 3.1.38 CLI. No listeners are used.
set -euo pipefail
if (( $# < 2 || $# > 3 )); then
    echo 'Usage: replay-http-ssh-recog.sh RECOG_MATCH XML_DIR [MEASUREMENTS_ZIP]' >&2
    exit 2
fi
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
matcher=$(command -v -- "$1") || { echo "Cannot find recog_match: $1" >&2; exit 1; }
database=$(realpath -e -- "$2")
archive=$(realpath -e -- "${3:-$tests/../../downloads/service-camouflage_1.2.0_measurements.zip}")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
(
    cd -- "$database"
    sha256sum --check --status <<'HASHES' || { echo 'Recog XML missing or checksum mismatch' >&2; exit 1; }
010af0e05688945f669fd804520acf65b0160f89fc7702cc7faf12989a213302  http_servers.xml
a3e608cd8a46a177b6407875d7e31a34157c858cc9e3393920a99405e1f4f4b6  ssh_banners.xml
HASHES
)

# Pin the six raw records in each cycle; the rest of the ZIP can be repackaged.
captures=(c82e7d2e5fc7e3210fdddeeba63135b86fe8f8c4257bd20e9a82cc5630f87e14
          df344dd3a23cf2bed9359237c103f8ec8ea3b0f8991756a9cfb8f2ad989d3689)
printf 'cycle\tphase\tprotocol\tinput\tmatch_count\tproduct\tversion\n'
for cycle in 1 2; do
    member="release-cycle-$cycle"
    files=()
    for phase in normal active restored; do
        for suffix in http.head ssh.ident; do
            raw="$work/$phase-$suffix"
            unzip -p "$archive" "$member/$phase-$suffix" > "$raw"
            files+=("$raw")
        done
    done
    digest=$(cat -- "${files[@]}" | sha256sum)
    [[ ${digest%% *} == "${captures[cycle-1]}" ]] || { echo "Changed raw capture in $member" >&2; exit 1; }

    for phase in normal active restored; do
        for protocol in http ssh; do
            if [[ $protocol == http ]]; then
                xml=http_servers.xml product=WEBrick version=1.9.1
                # The HTTP dictionary takes one Server field value without its header name.
                perl -0777 -ne 'my @v = /^Server:[ \t]*([^\r\n]+)\r$/img;
                    die "Expected exactly one Server header in $ARGV\n" unless @v == 1;
                    print "$v[0]\n"' "$work/$phase-http.head" > "$work/input"
            else
                xml=ssh_banners.xml product='Dropbear SSH' version=2026.94
                if [[ $phase == active ]]; then product=; version=; fi
                # ssh.banner consumes the software version and optional comment together.
                perl -0777 -ne '/\ASSH-2\.0-([^\r\n]+)\r\n\z/ or die "Invalid identification in $ARGV\n";
                    print "$1\n"' "$work/$phase-ssh.ident" > "$work/input"
            fi
            label="$member/$phase-$protocol"
            unzip -p "$archive" "$label-recog.json" > "$work/archived.json"
            "$matcher" --multi-match --format json "$database/$xml" "$work/input" > "$work/replayed.json"
            jq -ner --arg cycle "$cycle" --arg phase "$phase" --arg protocol "$protocol" \
                --arg input "$(< "$work/input")" --arg product "$product" --arg version "$version" \
                --slurpfile saved "$work/archived.json" --slurpfile replay "$work/replayed.json" '
                (if $product == "" then
                    $saved == [{data:$input, match_failure:true, match:null}] and
                    $replay == [{data:$input, match_failure:true, matches:null}]
                 else
                    $saved[0].match as $m |
                    $m["service.product"] == $product and $m["service.version"] == $version and
                    $saved == [{data:$input, match:$m}] and $replay == [{data:$input, matches:[$m]}]
                 end) as $ok |
                if $ok then [$cycle,$phase,$protocol,$input,($replay[0].matches | length),$product,$version] | @tsv
                else error("Unexpected Recog result for cycle \($cycle) \($phase) \($protocol)") end'
        done
    done
done
