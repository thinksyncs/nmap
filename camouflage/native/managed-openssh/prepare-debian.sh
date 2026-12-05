#!/usr/bin/env bash
# Prepare the reviewed, unmodified Debian build used for the managed SSH pair.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
if [[ $# != 1 || $1 != /* || $EUID != 0 ]]; then
    echo "Usage in a disposable Debian 13 amd64 container (root): $0 ABSOLUTE_NEW_WORK_DIRECTORY" >&2
    exit 2
fi
. /etc/os-release
[[ $ID == debian && $VERSION_ID == 13 && $(dpkg --print-architecture) == amd64 ]]
if [[ ! -e /.dockerenv && ! -e /run/.containerenv && ! -s /run/systemd/container ]]; then
    echo 'Use a disposable build container.' >&2
    exit 1
fi
service_policy=0
/usr/sbin/policy-rc.d ssh start || service_policy=$?
if [[ $service_policy != 101 ]]; then
    echo 'Deny package service starts with policy-rc.d before running this build.' >&2
    exit 1
fi
mkdir -p -- "$1"
work=$(realpath -e -- "$1")
if [[ -n $(ls -A -- "$work") ]]; then
    echo "Work directory must be empty: $work" >&2
    exit 1
fi
report=$work/report
mkdir -- "$report" "$work/downloads"
printf 'build-failed\n' > "$report/build-status.txt"

# The signed Sources index authenticates the .dsc; this review pin covers the
# whole source archive, including Debian patches, through its member checksums.
reviewed_version='1:10.0p1-7+deb13u4'
reviewed_dsc='73fed3fd77d60925ed342bcb0afd3c037e4ea0d39333107bf617aa90f859910f'
candidate() { apt-cache policy "$1" | awk '$1 == "Candidate:" {print $2}'; }
review_required() {
    printf 'source-review-required\n' > "$report/build-status.txt"
    echo "$1" >&2
    exit 42
}
server=$(candidate openssh-server)
client=$(candidate openssh-client)
printf 'reviewed\tserver_candidate\tclient_candidate\n%s\t%s\t%s\n' \
    "$reviewed_version" "$server" "$client" > "$report/debian-versions.tsv"
if [[ -z $server || -z $client || $server == '(none)' || $client == '(none)' ]]; then
    echo 'Missing OpenSSH candidate in APT indexes.' >&2
    exit 1
fi
if [[ $server != "$reviewed_version" || $client != "$reviewed_version" ]]; then
    review_required 'Debian OpenSSH changed; review the candidate and both managed profiles.'
fi
apt=(apt-get -o Acquire::AllowInsecureRepositories=false -o APT::Get::AllowUnauthenticated=false)
"${apt[@]}" -y --no-install-recommends install build-essential dpkg-dev patch \
    "openssh-server=$server" "openssh-client=$client"
for package in openssh-server openssh-client; do
    details=$(dpkg-query -W -f='${Architecture}\t${Version}\t${source:Package}\t${source:Version}' "$package")
    [[ $details == "amd64"$'\t'"$reviewed_version"$'\t'"openssh"$'\t'"$reviewed_version" ]] || \
        review_required "Installed $package differs from the reviewed architecture, binary or source version."
done
(cd / && sha256sum usr/sbin/sshd usr/lib/openssh/{sshd-session,sshd-auth} usr/bin/{ssh,sftp}) > "$report/installed-binaries.sha256"

cd "$work/downloads"
"${apt[@]}" source --only-source --download-only "openssh=$reviewed_version"
shopt -s nullglob
dsc=(*.dsc)
(( ${#dsc[@]} == 1 )) || review_required 'Expected exactly one Debian source control file.'
sha256sum -- * > "$report/source-archives.sha256"
printf '%s  %s\n' "$reviewed_dsc" "${dsc[0]}" | sha256sum --check --status || \
    review_required 'The Debian source control file differs from the reviewed archive.'
dpkg-source -x "${dsc[0]}" "$work/source"
cd "$work/source"
[[ $(dpkg-parsechangelog -SSource) == openssh && $(dpkg-parsechangelog -SVersion) == "$reviewed_version" ]] || \
    review_required 'Extracted source does not match the reviewed Debian release.'
printf 'architecture\tbinary_version\tsource_version\treviewed_source_version\n' > "$report/source.tsv"
printf 'amd64\t%s\t%s\t%s\n' "$server" "$reviewed_version" "$reviewed_version" >> "$report/source.tsv"
"${apt[@]}" -y --no-install-recommends build-dep --only-source "openssh=$reviewed_version"
DEB_BUILD_OPTIONS=nocheck dpkg-buildpackage -Tbuild-arch -j4
printf 'reviewed-build\n' > "$report/build-status.txt"
