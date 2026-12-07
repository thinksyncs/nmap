#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
umask 022

if [[ $# != 2 || $1 != /* || $2 != /* ]]; then
    echo 'Usage: bash package.sh ABSOLUTE_WORK_DIRECTORY ABSOLUTE_OUTPUT_DIRECTORY' >&2
    exit 2
fi
here=$(dirname -- "$(realpath -e -- "${BASH_SOURCE[0]}")")
work=$(realpath -e -- "$1")
output=$(realpath -ms -- "$2")
if [[ -L $output || ( -e $output && ! -d $output ) ]] ||
   [[ -d $output && -n $(ls -A -- "$output") ]]; then
    echo "Output must be a new or empty directory: $output" >&2
    exit 1
fi

base_version='1:10.0p1-7+deb13u4'
version=1.1.0-1
# Default archive timestamps to the 1.1.0-1 packaging date (2026-12-07 UTC).
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1796601600}
[[ $(dpkg --print-architecture) == amd64 ]] || { echo 'Build the packages on Debian amd64.' >&2; exit 1; }
for package in openssh-client openssh-server; do
    if [[ $(dpkg-query -W -f='${Status} ${Version}' "$package") != "install ok installed $base_version" ]]; then
        echo "Packaging needs the tested Debian $package $base_version." >&2
        exit 1
    fi
done
if ! awk -F '\t' -v v="$base_version" '
    NR==1 {header=($0=="architecture\tbinary_version\tsource_version\treviewed_source_version")}
    NR==2 {matches=(NF==4 && $1=="amd64" && $2==v && $3==v && $4==v)}
    END {exit !(NR==2 && header && matches)}
' "$work/report/source.tsv"; then
    echo 'The build report must identify the reviewed Debian OpenSSH source.' >&2
    exit 1
fi

pair=$work/pair
for file in ssh-managed sshd-session-managed; do
    [[ -f $pair/$file && -x $pair/$file && ! -L $pair/$file ]] || { echo "Missing managed executable: $file" >&2; exit 1; }
done
stage=$(mktemp -d -- "$(dirname -- "$output")/.managed-openssh-deb.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
cd "$stage"
mkdir debian packages
(cd "$pair" && sha256sum ssh-managed sshd-session-managed) > pair.sha256
if ! cmp -s <(sort pair.sha256) <(sort -- "$pair/SHA256SUMS"); then
    echo 'The pair manifest must contain the two matching executable digests.' >&2
    exit 1
fi
bash "$here/check.sh" "$work"

# dpkg-shlibdeps resolves the symbol versions used by each staged ELF against
# the Debian packages installed on this build host.
cat > debian/control <<'CONTROL'
Source: service-camouflage-openssh
Section: net
Priority: optional
Maintainer: Service Camouflage contributors <maintainers@localhost>

Package: service-camouflage-openssh-client
Architecture: amd64
Description: Managed OpenSSH client

Package: service-camouflage-openssh-server
Architecture: amd64
Description: Managed OpenSSH session worker
CONTROL

for role in client server; do
    package=service-camouflage-openssh-$role
    root=debian/$package
    case $role in
        client) program=ssh-managed; other_role=server; description='OpenSSH client with a per-host session protection option' ;;
        server) program=sshd-session-managed; other_role=client; description='OpenSSH session worker for a managed presentation' ;;
    esac
    bin_dir=$root/usr/lib/service-camouflage/openssh
    installed=$bin_dir/qualified/$program
    install -Dm755 -- "$pair/$program" "$installed"
    # Keep the public 1.0 paths used in sshd_config and managed client jobs.
    selector=$bin_dir/$program
    bash "$here/build-selector.sh" "$role" "$base_version" "$work/report/installed-binaries.sha256" "$selector"
    mkdir "$root/DEBIAN"
    executables=("$installed" "$selector")
    if [[ $role == server ]]; then
        cc -std=gnu11 -O2 -Wall -Wextra -Werror -D_FORTIFY_SOURCE=3 -fstack-protector-strong -fPIE -pie \
            -Wl,-z,relro,-z,now -o "$bin_dir/reload-listener" "$here/reload-listener.c"
        install -m 0755 -- "$here/refresh-listeners" "$bin_dir/refresh-listeners"
        install -m 0755 -- "$here/server-postinst" "$root/DEBIAN/postinst"
        install -m 0644 -- "$here/server-triggers" "$root/DEBIAN/triggers"
        executables+=("$bin_dir/reload-listener")
    fi
    # Preserve the exact binary measured by check.sh through package staging.
    expected=$(awk -v file="$program" '$2 == file {print $1}' pair.sha256)
    printf '%s  %s\n' "$expected" "$installed" | sha256sum --check --status
    readelf -hW -- "$installed" > elf.header
    if ! grep -Eq 'Class:[[:space:]]+ELF64$' elf.header ||
       ! grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64$' elf.header; then
        echo "Unexpected ELF architecture for $program." >&2
        exit 1
    fi
    dependencies=$(dpkg-shlibdeps -O "${executables[@]}")
    if [[ $dependencies != shlibs:Depends=?* || $dependencies == *$'\n'* ]]; then
        echo "Missing or ambiguous Debian shared-library dependencies for $program." >&2
        exit 1
    fi
    install -Dm644 -- "$here/copyright" "$root/usr/share/doc/$package/copyright"
    {
        printf '\nThe update selector shipped alongside the OpenSSH program uses this license.\n\n'
        cat -- "$here/../../LICENSE"
    } >> "$root/usr/share/doc/$package/copyright"
    if [[ $role == client ]]; then
        mkdir -p "$root/usr/bin"
        ln -s ../lib/service-camouflage/openssh/ssh-managed "$root/usr/bin/ssh-managed"
    fi
    cat > "$root/DEBIAN/control" <<CONTROL
Package: $package
Version: $version
Architecture: amd64
Section: net
Priority: optional
Maintainer: Service Camouflage contributors <maintainers@localhost>
Depends: openssh-$role, ${dependencies#shlibs:Depends=}
Breaks: service-camouflage-openssh-$other_role (<< 1.1.0-1)
Description: $description
 This side-by-side build is derived from Debian OpenSSH $base_version.
CONTROL
    dpkg-deb --root-owner-group --build "$root" "packages/${package}_${version}_amd64.deb"
done

(cd packages && sha256sum -- *.deb > SHA256SUMS)
# A single rename publishes both packages and their manifest together. An
# existing nonempty destination, including one won by another build, is kept.
mv -T -- packages "$output"
