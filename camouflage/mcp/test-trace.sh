#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
# Exercise the installed program's file, socket and process behavior on Linux.
set -euo pipefail
if [[ $# != 1 || $EUID == 0 ]]; then
    echo 'Usage as an unprivileged user: bash test-trace.sh PATH_TO_PACKAGED_BINARY' >&2
    exit 2
fi
binary=$(realpath -e -- "$1")
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

trace=(strace -ff -qq -s 512
    -e 'trace=%file,%network,%process,%ipc,write,writev,pwrite64,pwritev,pwritev2,truncate,ftruncate,fchmod,fchown,fallocate,copy_file_range,sendfile,fsetxattr,fremovexattr,io_uring_setup')
"${trace[@]}" -o "$work/rpc" "$binary" < "$here/testdata/readonly.jsonl" > "$work/responses.jsonl"
jq -es 'length == 7 and .[3].result.content[0].type == "text" and .[5].error.code == -32602' \
    "$work/responses.jsonl" > /dev/null
status=0
"${trace[@]}" -o "$work/cli" "$binary" --check-ssh-client </dev/null > "$work/client.json" || status=$?
jq -es --argjson status "$status" '
    length == 1 and $status <= 2 and
    .[0].selector_prediction == ["managed_eligible", "would_stop", "unknown"][$status]
' "$work/client.json" > /dev/null

# Accept only read operations within the traced groups. The Go runtime starts
# OS threads and uses SIGURG for asynchronous preemption.
for mode in rpc cli; do
    awk -v exe="$binary" '
    /^--- / || /^\+\+\+ / { next }
    /^execve\(/ && index($0, "execve(\"" exe "\",") == 1 && ++execs == 1 { next }
    /^clone3?\(/ && /CLONE_THREAD/ { next }
    /^tgkill\(/ && /, SIGURG\)/ { next }
    /^(exit|exit_group)\(/ { next }
    /^(write|writev)\([12],/ { next }
    /^(open|openat|openat2|stat|statx|lstat|newfstatat|fstatat64|readlink|readlinkat|access|faccessat|faccessat2)\(/ {
        if ($0 !~ /O_(WRONLY|RDWR|CREAT|TRUNC|APPEND|TMPFILE)/ &&
            $0 !~ /"([^"]*\/)?(\.ssh|home|root)(\/|")/) next
    }
    { print "Unexpected syscall: " $0 > "/dev/stderr"; bad=1 }
    END { exit (bad || execs != 1) }
    ' "$work/$mode".*
done
echo 'Read-only RPC and client check traces passed for the packaged executable.'
