#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
# Run as an ordinary Linux user. Needs Bash, a C compiler, libcrypto and GNU ld.
set -euo pipefail
here=$(dirname -- "$(realpath -e -- "${BASH_SOURCE[0]}")")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
printf '#!/bin/sh\ncat reply\ntest ! -e fail-query\n' > query
printf '#!/bin/sh\necho stock\n' > fallback
chmod +x query fallback
printf '#include <stdio.h>\nint main(void) { puts("managed"); }\n' | cc -x c -o original -
printf stock > stock
cat > receipt.h <<RECEIPT
#define PROGRAM "marker"
#define PACKAGE "fixture"
#define VERSION "1"
#define QUALIFIED_DIGEST "$(sha256sum original | cut -d' ' -f1)"
static const struct { const char *path, *digest; } stock_files[] = {
    {"stock", "$(sha256sum stock | cut -d' ' -f1)"}
};
RECEIPT

failures=0
check() {
    local test=$1 expected=$2 rc=0 want_rc=0 result
    printf 'installed ok 1' > reply
    printf stock > stock
    cp original marker
    chmod +x marker
    rm -f fail-query
    case $test in
        drift) printf 'installed ok 2' > replacement ;;
        mismatch) printf 'installed ok 2' > reply ;;
        pending) printf 'unpacked ok 1' > reply ;;
        broken) printf 'installed reinstreq 1' > reply ;;
        empty) : > reply ;;
        short) printf 'installed ok ' > reply ;;
        extra) printf '\n' >> reply ;;
        failed-query) touch fail-query ;;
        stock-change) printf x >> stock ;;
        payload-change) printf x >> marker ;;
        exec-failure) chmod -x marker ;;
    esac
    if [[ $expected == fallback ]]; then
        if [[ $role == server ]]; then expected=stock; else expected=; want_rc=255; fi
    fi
    result=$(SCENARIO="$test" ./selector 2>diagnostic) || rc=$?
    if [[ $result != "$expected" || $rc != "$want_rc" ]] ||
       { [[ $want_rc == 255 ]] && ! grep -q 'no qualified managed client' diagnostic; }; then
        echo "FAIL $role $test: got '$result' ($rc), expected '$expected' ($want_rc)" >&2
        ((failures+=1))
    else
        echo "PASS $role $test"
    fi
}

for role in client server; do
    cc -std=c11 -Wall -Wextra -Werror -O2 -DROLE_"$role" -include receipt.h \
        -c "$here/../selector.c" -o selector.o
    cc -std=c11 -Wall -Wextra -Werror -O2 "$here/selector-fixture.c" selector.o \
        -Wl,--wrap=posix_spawn,--wrap=read,--wrap=open,--wrap=execv -lcrypto -o selector
    check qualified managed
    check eintr managed
    for test in mismatch pending broken empty short extra failed-query stock-change \
                payload-change exec-failure drift first-eio last-eio; do
        check "$test" fallback
    done
    check restored managed
done
((failures == 0))
