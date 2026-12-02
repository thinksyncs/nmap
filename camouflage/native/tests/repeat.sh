#!/usr/bin/env bash
# Run independent repetitions of the package's four-phase loopback test.
set -euo pipefail
if [[ $# != 5 || ! $1 =~ ^[1-9][0-9]*$ ]] || (( EUID == 0 )); then
    echo 'Usage: repeat.sh ROUNDS PACKAGE_USR NEW_DIRECTORY NMAP NMAP_DATADIR (run as a regular user)' >&2
    exit 2
fi
rounds=$1
[[ $((rounds)) == "$rounds" ]] || { echo 'Round count is too large' >&2; exit 2; }
prefix=$(realpath "$2")
nmap=$(realpath "$4")
data=$(realpath "$5")
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
mkdir -m 700 -- "$3"
results=$(realpath "$3")
inputs=(
    "$nmap" "$data/nmap-service-probes" "$prefix/share/service-camouflage/service-camouflage-check.nse"
    "$prefix"/bin/service-camouflage-{http,ssh,ftp} "$prefix"/lib/service-camouflage/{dropbear,dropbearkey}
    "$prefix"/share/service-camouflage/{haproxy.cfg,http.lua,dionaea_sip.lua,proftpd.conf,proftpd-normal.conf}
    "$tests"/{verify.sh,http-fixture.c,ssh-exec.c,http-forwarding.pl,ssh-init.sh,ftp-profile.sh,proftpd-fixture.sh}
)
if [[ -f $prefix/share/service-camouflage/proftpd-nepenthes.conf ]]; then
    inputs+=("$prefix/share/service-camouflage/proftpd-nepenthes.conf")
fi
sha256sum -- "${inputs[@]}" > "$results/inputs.sha256"
summary="$results/rounds.tsv"
printf 'round\tresult\texit_code\tapp_checks_passed_of_8\tactive_observed\trestored_observed\tconfirmed_vs_passthrough\tconfirmed_vs_direct\n' > "$summary"
trap 'exit 130' INT
trap 'exit 143' TERM
failures=0
for ((done_rounds=0; done_rounds<rounds; done_rounds++)); do
    round=$((done_rounds + 1))
    dir="$results/round-$round"
    sha256sum --status -c "$results/inputs.sha256" || { echo 'Inputs changed before round' "$round" >&2; exit 1; }
    code=0
    bash "$tests/verify.sh" "$prefix" "$dir" "$nmap" "$data" > "$dir.log" 2>&1 || code=$?
    status=pass
    if ! sha256sum --status -c "$results/inputs.sha256"; then
        status=inputs_changed
    elif (( code != 0 )); then
        status=fail
    fi
    # An interrupted round can leave some observations unavailable. A missing
    # detector result must not count as a measured zero.
    measurements="$dir/observations.tsv"
    [[ -f $measurements ]] || measurements=/dev/null
    awk -F '\t' -v round="$round" -v status="$status" -v code="$code" '
        function count_for(phase, key, index_key) {
            index_key = phase SUBSEP key
            return (index_key in counts) ? counts[index_key] : "NA"
        }
        $2 ~ /^application_(before|after)$/ && $3 == "pass" { app++ }
        $2 == "observed_ports" || $2 == "changed_ports" { counts[$1, $2]=$3 }
        END { OFS="\t"; print round, status, code, app+0,
              count_for("active","observed_ports"), count_for("restored","observed_ports"),
              count_for("presentation-check","changed_ports"), count_for("direct-presentation-check","changed_ports") }
    ' "$measurements" | tee -a "$summary"
    [[ $status != inputs_changed ]] || { echo "Inputs changed during round $round; see $summary" >&2; exit 1; }
    if [[ $status != pass ]]; then ((failures+=1)); fi
done
printf '%s/%s rounds passed. %s\n' "$((rounds - failures))" "$rounds" "$summary"
(( failures == 0 ))
