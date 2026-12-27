# Managed OpenSSH update checks

The [Debian update contract](../README.md#apply-future-debian-updates)
applies to each invocation of [the selector](../selector.c). A server can
try the stock session program. A managed client must stop before connecting
when its local build cannot be qualified.

## Reproduce

From this directory on Linux, run the model and implementation separately.

```sh
# Requires Quint 0.35.1 (@informalsystems/quint) and Java 21.
bash verify.sh

# Requires Bash, glibc, a C compiler, GNU ld and libssl-dev.
bash ../tests/test-selector.sh
```

The model check uses TLC from Apalache 0.62.4. Quint downloads it on first
use. The [workflow](../../../../.github/workflows/managed-openssh.yml)
pins the archive digest. Neither test installs packages on the target host
or needs an SSH account.

## What the checks cover

| Requirement | Quint check | C fixture observations |
| --- | --- | --- |
| Both package observations must identify the qualified revision, including after hashing. | `currentVersion` | `drift` changes only the revision during verification. `pending`, `broken` and `mismatch` start unqualified. |
| Every query needs an exact reply, clean EOF and successful exit. | `completeQueries` | `first-eio`, `last-eio`, `empty`, `short`, `extra` and `failed-query` reject the managed program. `eintr` retries. |
| All stock checks and the pinned managed program must pass. | `verifiedFiles` | `stock-change`, `payload-change` and `exec-failure` exercise both roles. |
| On failure the client stops and the server requests stock. | `clientStops`, `serverFallsBack` | Exit 255 with a diagnostic and no program output on the client. The server executes a stock marker. |
| A successful check enables managed execution, including on a later retry. | `qualifiedRuns` and both recovery tests | `qualified` and `restored` execute a marker via the verified descriptor. |

TLC explores the finite graph to exhaustion. Each attempt has one of two
roles, three package states and three reply categories per observation.
Package changes can interleave with verification. Stock digests are grouped
into one result. Payload verification and execution can fail independently.
A new invocation starts with fresh evidence. The two negative controls must
produce counterexamples when the final query is omitted or a read error is
accepted as EOF.

The C tests substitute fixture paths and query output at link time. They
observe program output and exit status through real pipes and processes.
The separate installed-upgrade CI test exercises Debian packages and SSH.

The guarantee ends at the final package observation. The selector holds no
dpkg lock. Changes after that observation, concurrent in-place edits to
trusted files, nonterminating calls, listener readiness and session behavior
are outside this model. The stock fallback is an execution attempt and can
itself fail. The 1.1.0 release predates the final query and EOF checks.
