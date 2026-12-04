#!/usr/bin/env bash
# Build trial workers in the disposable Debian container used by CI.
set -euo pipefail
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_GLOBAL=/dev/null
export GIT_SSH_COMMAND=/bin/false GIT_ALLOW_PROTOCOL=https GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null
export GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false
if [[ $# != 1 || $1 != /* || $EUID != 0 ]]; then
    echo "Usage inside a Debian 13 amd64 build container (root): $0 ABSOLUTE_EMPTY_WORK_DIRECTORY" >&2
    exit 2
fi
. /etc/os-release
if [[ $ID != debian || $VERSION_ID != 13 || $(dpkg --print-architecture) != amd64 ]]; then
    echo 'The OpenSSH candidate build requires Debian 13 amd64.' >&2
    exit 1
fi
if [[ ! -e /.dockerenv && ! -e /run/.containerenv && ! -s /run/systemd/container ]]; then
    echo 'Run this build in a disposable Debian container.' >&2
    exit 1
fi
service_policy=0
if [[ -x /usr/sbin/policy-rc.d ]]; then
    /usr/sbin/policy-rc.d ssh start || service_policy=$?
fi
if [[ $service_policy != 101 ]]; then
    echo 'Configure policy-rc.d to deny starting ssh before installing the CI packages.' >&2
    exit 1
fi
helper=$(realpath -e -- "$(dirname -- "$0")/../build-openssh-session-profiles.sh")
mkdir -p -- "$1"
work=$(realpath -e -- "$1")
if [[ -n $(ls -A -- "$work") ]]; then
    echo "Work directory must be empty: $work" >&2
    exit 1
fi
report=$work/report
mkdir -- "$report" "$work/downloads"
printf 'build-failed\n' > "$report/build-status.txt"
IFS=$'\t' read -r reviewed_version reviewed_hash < <("$helper" --print-source-lock)

# Use the server package's source version: a binary-only rebuild may have a
# +b suffix that does not exist in the deb-src index.
candidate=$(apt-cache policy openssh-server | awk '$1 == "Candidate:" { print $2 }')
if [[ -z $candidate || $candidate == '(none)' ]]; then
    echo 'No APT candidate for openssh-server.' >&2
    exit 1
fi
apt=(apt-get -o Acquire::AllowInsecureRepositories=false -o APT::Get::AllowUnauthenticated=false)
"${apt[@]}" install -y --no-install-recommends build-essential dpkg-dev patch \
    "openssh-server=$candidate" "openssh-client=$candidate"
binary_version=$(dpkg-query -W -f='${Version}' openssh-server)
source_version=$(dpkg-query -W -f='${source:Version}' openssh-server)
[[ $binary_version == "$candidate" && $(dpkg-query -W -f='${Version}' openssh-client) == "$candidate" ]]
[[ $(dpkg-query -W -f='${source:Package}' openssh-server) == openssh ]]
(
    cd /
    sha256sum usr/sbin/sshd usr/lib/openssh/{sshd-session,sshd-auth} usr/bin/{ssh,sftp}
) > "$report/installed-binaries.sha256"
(
    cd "$(dirname -- "$helper")"
    sha256sum build-openssh-session-profiles.sh openssh-session-ident.patch
) > "$report/profile-inputs.sha256"

cd "$work/downloads"
"${apt[@]}" source --only-source --download-only "openssh=$source_version"
shopt -s nullglob
dsc=(*.dsc)
if (( ${#dsc[@]} != 1 )); then
    echo 'Expected one Debian OpenSSH source control file.' >&2
    exit 1
fi
sha256sum -- * > "$report/source-archives.sha256"
dpkg-source -x "${dsc[0]}" "$work/source"
cd "$work/source"
[[ $(dpkg-parsechangelog -SSource) == openssh && $(dpkg-parsechangelog -SVersion) == "$source_version" ]]
actual_hash=missing-or-not-regular
if [[ -f kex.c && ! -L kex.c ]]; then
    actual_hash=$(sha256sum kex.c)
    actual_hash=${actual_hash%% *}
fi
printf 'architecture\tbinary_version\tsource_version\treviewed_source_version\tkex_sha256\treviewed_kex_sha256\n' > "$report/source.tsv"
printf 'amd64\t%s\t%s\t%s\t%s\t%s\n' "$binary_version" "$source_version" "$reviewed_version" \
    "$actual_hash" "$reviewed_hash" >> "$report/source.tsv"
if [[ $actual_hash != "$reviewed_hash" ]]; then
    printf 'source-review-required\n' > "$report/build-status.txt"
    echo 'Debian kex.c changed. Review the patch and source lock before producing workers.' >&2
    exit 42
fi

"${apt[@]}" build-dep -y --only-source --no-install-recommends "openssh=$source_version"
DEB_BUILD_OPTIONS=nocheck dpkg-buildpackage -Tbuild-arch -j4
"$helper" --ci-candidate "$source_version" "$work/source/debian/build-deb" "$work/profiles"
(cd "$work/profiles" && sha256sum sshd-session-sshtroll sshd-session-sshesame) > "$report/workers.sha256"
if [[ $source_version == "$reviewed_version" ]]; then
    printf 'reviewed-build\n' > "$report/build-status.txt"
else
    printf 'candidate-build\n' > "$report/build-status.txt"
fi
