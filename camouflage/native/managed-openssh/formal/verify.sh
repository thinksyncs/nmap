#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
set -euo pipefail
spec=$(dirname -- "$(realpath -e -- "${BASH_SOURCE[0]}")")/selector.qnt
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
echo '{"maxHeap":"-Xmx1G","stackSize":"-Xss4m","workers":2}' > tlc.json
quint --version
quint typecheck "$spec"
quint test "$spec" --backend=typescript
verify() {
    quint verify "$spec" --backend=tlc --tlc-config=tlc.json --verbosity=3 "$@"
}
verify --invariant=safety,qualifiedRuns
# Require a real counterexample to each isolated regression. A checker
# failure, download failure or unexpected pass must fail this script.
negative_control() {
    local step=$1 invariant=$2
    if verify --step="$step" --invariant="$invariant" > "$step.log" 2>&1 ||
       ! grep -Fq 'error: found a counterexample' "$step.log"; then
        cat "$step.log" >&2
        echo "Missing counterexample for $step ($invariant)" >&2
        exit 1
    fi
    echo "Expected violation of $invariant with $step"
    sed -n '/^State [0-9]/,/states generated/p' "$step.log"
}
negative_control staleStep currentVersion
negative_control readErrorStep completeQueries
