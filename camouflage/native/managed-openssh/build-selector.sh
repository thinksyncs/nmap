#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
# Compile the public entry point against the qualified distribution and payload.
set -euo pipefail
export LC_ALL=C
[[ $# == 4 ]] || { echo 'Usage: build-selector.sh ROLE DEBIAN_VERSION STOCK_DIGESTS OUTPUT' >&2; exit 2; }
role=$1 version=$2 manifest=$3 out=$4
[[ $version =~ ^[0-9][A-Za-z0-9.+:~-]*$ ]] || exit 2
case $role in
    server) program=sshd-session-managed; inputs=(usr/sbin/sshd usr/lib/openssh/sshd-auth usr/lib/openssh/sshd-session) ;;
    client) program=ssh-managed; inputs=(usr/bin/ssh usr/bin/sftp) ;;
    *) exit 2 ;;
esac
here=$(dirname -- "$(realpath -e -- "${BASH_SOURCE[0]}")")
qualified=$(dirname -- "$out")/qualified/$program
[[ -f $qualified && ! -L $qualified && -x $qualified ]]
receipt=$(mktemp)
trap 'rm -f -- "$receipt"' EXIT
{
    printf '#define ROLE_%s 1\n#define PROGRAM "%s"\n#define PACKAGE "openssh-%s:amd64"\n#define VERSION "%s"\n' \
        "$role" "$program" "$role" "$version"
    read -r digest _ < <(sha256sum < "$qualified")
    [[ $digest =~ ^[a-f0-9]{64}$ ]]
    printf '#define QUALIFIED_DIGEST "%s"\n' "$digest"
    printf 'static const struct { const char *path, *digest; } stock_files[] = {\n'
    for file in "${inputs[@]}"; do
        digest=$(awk -v target="$file" 'NF == 2 && $2 == target {print $1}' "$manifest")
        [[ $digest =~ ^[a-f0-9]{64}$ ]] || { echo "Missing or ambiguous SHA-256 for $file" >&2; exit 1; }
        printf '    {"/%s", "%s"},\n' "$file" "$digest"
    done
    printf '};\n'
} > "$receipt"
cc -std=c11 -O2 -Wall -Wextra -Werror -D_FORTIFY_SOURCE=3 -fstack-protector-strong -fPIE -pie \
    -Wl,-z,relro,-z,now -include "$receipt" "$here/selector.c" -lcrypto -o "$out"
