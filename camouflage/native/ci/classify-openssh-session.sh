#!/usr/bin/env bash
set -euo pipefail
umask 077
if [[ $# != 3 || ! $3 =~ ^[1-9][0-9]{0,4}$ ]] || (( $3 > 65535 )); then
    echo 'Usage: bash classify-openssh-session.sh PHASE_DIRECTORY PHASE PORT' >&2
    exit 2
fi
phase=$2
port=$3
case $phase in
    baseline|restored) expected_product='OpenSSH'; expected_session=session_unknown ;;
    name_only) expected_product='SSHTroll ssh honeypot'; expected_session=session_unknown ;;
    notice_only) expected_product='OpenSSH'; expected_session=session_known_honeypots ;;
    combined) expected_product='SSHTroll ssh honeypot'; expected_session=session_known_honeypots ;;
    *) echo "Unknown SSH fixture phase: $phase" >&2; exit 2 ;;
esac
ci=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")
dir=$(realpath -e -- "$1")
tools=$(realpath -e -- "${OPENSSH_DETECTORS_DIR:?Set OPENSSH_DETECTORS_DIR to the prepared tools directory}")
(cd "$tools" && sha256sum --check --status SHA256SUMS)

# analyze appends to its output files. Require a fresh directory and leave all
# raw results there on mismatches, so the artifact shows what the observers saw.
mkdir -- "$dir/detectors"
cd "$dir/detectors"
mkdir sshamble
perl "$ci/sshamble-session-input.pl" "$dir" "$phase" "$port" > sshamble-input.jsonl
# Nmap prepends NMAP_ARGS to the actual command line. Keep this inventory
# restricted to the one fixture even in a developer's customized environment.
unset NMAP_ARGS NMAPDIR
"$tools/bin/nmap" --datadir "$tools/share/nmap" --unprivileged -sT -Pn -n \
    -sV --version-intensity 7 -p "$port" -oX nmap.xml 127.0.0.1 > nmap.log
"$tools/bin/sshamble" analyze -o sshamble sshamble-input.jsonl > sshamble.log 2>&1

# Require a successful version probe on exactly this local TCP port. Service
# table guesses, incomplete scans, or ambiguous endpoint sets fail the gate.
run='/nmaprun[@scanner="nmap" and @version="7.992SVN"]'
host="$run/host[status/@state='up'][address[@addrtype='ipv4' and @addr='127.0.0.1']]"
service="$host/ports/port[@protocol='tcp' and @portid='$port'][state/@state='open']/service[@name='ssh' and @method='probed']"
complete="count($run/runstats/finished[@exit='success']) = 1 and count($run/host) = 1 and count($run/host/ports/port) = 1 and count($service) = 1"
if [[ $(xmllint --nonet --xpath "$complete" nmap.xml) != true ]]; then
    echo "Nmap did not complete service identification on 127.0.0.1:$port" >&2
    exit 1
fi
product=$(xmllint --nonet --xpath "string($service/@product)" nmap.xml)

# A negative requires an explicit session_unknown record from SSHamble. Check
# that the classified record also names this exact authenticated connection.
shopt -s nullglob
categories=(sshamble/session_*.jsonl)
if (( ${#categories[@]} != 1 )); then
    echo 'Expected exactly one SSHamble session category for one captured session' >&2
    exit 1
fi
session=$(basename -- "${categories[0]}" .jsonl)
perl -MJSON::PP -e '
    use strict; use warnings;
    my $json = JSON::PP->new->utf8->canonical;
    sub single_record {
        open my $f, "<:raw", $_[0] or die "$_[0]: $!";
        my @lines = <$f>;
        die "$_[0]: expected one JSONL record\n" unless @lines == 1;
        return $json->decode($lines[0]);
    }
    my $input = single_record(shift @ARGV);
    # The release omits empty language lists when re-encoding its record.
    for my $key (keys %{$input->{kex}}) {
        delete $input->{kex}{$key} unless @{$input->{kex}{$key}};
    }
    for my $path (@ARGV) {
        my $actual = single_record($path);
        for my $key (keys %$input) {
            die "$path: recorded $key differs from input\n"
                unless exists($actual->{$key}) &&
                    $json->encode($actual->{$key}) eq $json->encode($input->{$key});
        }
    }
' sshamble-input.jsonl "${categories[0]}" sshamble/session-publickey.jsonl
printf 'phase\tport\tnmap_product\tsshamble_session\n%s\t%s\t%s\t%s\n' \
    "$phase" "$port" "$product" "$session" | tee results.tsv
if [[ $product != "$expected_product" || $session != "$expected_session" ]]; then
    printf 'Expected Nmap "%s" and SSHamble "%s" in %s\n' "$expected_product" "$expected_session" "$phase" >&2
    exit 1
fi
