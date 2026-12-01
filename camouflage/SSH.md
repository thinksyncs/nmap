# SSH camouflage on loopback

This demo runs an AsyncSSH application on `127.0.0.1`. The user `demo`
authenticates with a dedicated public key. The application answers `status`
with `ready` both as a remote command and in an interactive session. Its SFTP
subsystem reads and writes one file, `sample.bin`, up to 1 MiB.

Active mode sets the server's native SSH identification to `SSHTroll` before
key exchange. Every connecting client sees the same identification. The
application handles authentication, commands and transfers in both modes.
The installer places this application in its own directory. It listens on its
own port, separately from the operating system's SSH daemon. Its interactive
session accepts just `status` and `exit`.

For an existing AsyncSSH service, merge the dictionary returned by
`presentation_options("active")` into the options passed to its own
`asyncssh.listen()` or `asyncssh.create_server()` call. This sets
`server_version` for that listener. Keep the service's own host keys,
authentication and session handlers. [Profile implementation](ssh_service.py).

## Reproduce the comparison from a checkout

Start in the repository root, the directory containing both `camouflage/` and
`tools/`. Use Python 3.10 or later with `venv` and the project's Linux build
tools. Install the SSH dependency into a local virtual environment.

```sh
python3 -m venv .codex-cache/ssh-venv
.codex-cache/ssh-venv/bin/python -m pip install -r camouflage/requirements-ssh.txt
```

Build the repository's Nmap engine and run the comparison. The build uses
local Git data with global and system settings, hooks, fsmonitor and SSH
disabled. The test generates temporary Ed25519 keys in memory.

```sh
env -u SSH_AUTH_SOCK -u GIT_CONFIG_PARAMETERS \
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_GLOBAL=/dev/null \
  GIT_ATTR_NOSYSTEM=1 GIT_SSH_COMMAND=/bin/false GIT_ALLOW_PROTOCOL=file \
  GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null \
  GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false \
  bash tools/codex-cloud/setup.sh --jobs 4
.codex-cache/ssh-venv/bin/python -B tools/codex-cloud/test_ssh_camouflage.py
```

The test restarts the same service four times using one loopback port, host
key and file directory. Each scan uses the same Nmap binary, probe database
and version detection settings. The Linux run produced these product labels.

| Condition | Server identification setting | Nmap product |
| --- | --- | --- |
| Direct | AsyncSSH default | `AsyncSSH sshd` |
| Pass-through | Profile in normal mode | `AsyncSSH sshd` |
| Active | Profile in active mode | `SSHTroll ssh honeypot` |
| Restored | AsyncSSH default | `AsyncSSH sshd` |

Before and after each scan, a client pins the host key, authenticates, runs
`status` both ways, and verifies a 65,536-byte SFTP round trip. The checks also
require rejection of an unauthorized client key and refusal to connect with a
mismatched host key. The final line gives the path to
`.codex-cache/ssh-camouflage-*/summary.json`. The report includes each product
label, application results, file digest and engine source commit. The measured
label describes this AsyncSSH service's presentation to Nmap. Cowrie emulation
and attacker behavior are outside this experiment.

## Start the service yourself

**From the checkout**, use the virtual environment created above and stay in
the repository root.

```sh
demo_python=.codex-cache/ssh-venv/bin/python
demo_dir=.codex-cache/ssh-demo
```

**From the Linux bundle**, follow the [Linux installation steps](../README.md#install-on-linux)
with `--with-ssh`, then set the following in your terminal.

```sh
cd ~/honeypot-demo
demo_python=.ssh-venv/bin/python
demo_dir=ssh-demo
```

**From the Mac bundle**, place the matching `install.sh` and `basehttp-demo.zip`
in Downloads. Use Python 3.10 or later, Xcode Command Line Tools, and an unused
installation directory. The optional flag installs the SSH dependencies. The
bundle includes the service and a Japanese client example in `README-ja.md`.
The Nmap comparison above runs from the full checkout. [Mac demo files](macos/).

```sh
cd ~/Downloads && bash ./install.sh --with-ssh ~/local-ssh-demo
cd ~/local-ssh-demo
demo_python=.ssh-venv/bin/python
demo_dir=ssh-demo
```

In the same terminal, run this once to create a private directory with fresh
keys for this service. Keep it when comparing modes.

```sh
"$demo_python" - "$demo_dir" <<'PY'
import os
import sys
from pathlib import Path

import asyncssh

os.umask(0o077)
root = Path(sys.argv[1])
root.mkdir()
(root / "files").mkdir()
for name in ("host", "client"):
    key = asyncssh.generate_private_key("ssh-ed25519")
    key.write_private_key(root / name)
    key.write_public_key(root / (name + ".pub"))
PY
```

Start the service in that terminal.

```sh
"$demo_python" -B camouflage/ssh_service.py --port 2222 --mode active \
  --host-key "$demo_dir/host" --authorized-key "$demo_dir/client.pub" \
  --directory "$demo_dir/files"
```

The service prints its listening address. Stop it with Ctrl+C. To restore the
ordinary identification, rerun the last command with `--mode normal` in the
same terminal. For a client example that checks the host key and supplies the
dedicated client key explicitly, see the [application checks](../tools/codex-cloud/ssh_application_checks.py).
