# Managed OpenSSH 1.1.1 for Debian 13 amd64

[日本語](README-ja.md)

In the 1.1.1 tests, SSH commands and SFTP worked while Nmap identified the server as `SSHTroll ssh honeypot`. The tests did not measure attack deterrence.

## Before you start

- **Keep a way back in.** Open a fresh login to your usual administrative endpoint and leave it unchanged. Use a separate address or port for the managed listener. If you have only one way in and cannot keep it available, defer installation.
- **List every workstation and automated job** that will use the dedicated listener, including SFTP and forwarding jobs. Save their existing settings. Enroll them all first. A stock client can log in but omit the request to block additional sessions.
- **Plan for missed runs.** A Debian client update can stop new `ssh-managed` jobs until a compatible release is available. If a backup cannot wait, keep it on a separate verified route. Keep applying Debian security updates.

## Check the version and download

On Debian 13, check `dpkg --print-architecture` on both ends, `dpkg-query -W openssh-client` on clients and `dpkg-query -W openssh-server` on the server. Enable this profile only on `amd64` with package version `1:10.0p1-7+deb13u4` (OpenSSH reports `10.0p2`). For a different revision, see [Debian updates](#apply-future-debian-updates).

Download all five files from [Managed OpenSSH 1.1.1](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.1.1) into one directory. Run `sha256sum -c SHA256SUMS` there and check that all entries report `OK`.

- [Client package (.deb)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-client_1.1.1-1_amd64.deb)
- [Server package (.deb)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-server_1.1.1-1_amd64.deb)
- [Verification results (.zip)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/managed-openssh-evidence-1.1.1.zip)
- [Installed upgrade test log](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log)
- [Checksums (SHA256SUMS)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/SHA256SUMS)

For a new installation, start with [client enrollment](#1-enroll-each-client).

## Upgrade an existing installation

You can upgrade directly from 1.1.0 or 1.0.0. Version 1.1.1 rechecks the Debian package version after verifying the files. It also rejects a package query if a read fails, even after all expected bytes arrive.

MCP 0.1.0 reports `unknown` for `next_session` on 1.1.1. The [MCP 0.2.0 source build](../../mcp/README.md#check-the-job-runner-after-a-debian-update) recognizes both releases and adds `service-camouflage-mcp --check-ssh-client` for job runners.

Confirm that you can open a fresh connection to your usual administrative endpoint. Upgrade the enrolled clients first, then the dedicated server. If both packages are installed on one machine, upgrade them in the same APT transaction.

**Client**

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.1.1-1_amd64.deb
```

**Server**

```sh
sudo apt install --no-remove ./service-camouflage-openssh-server_1.1.1-1_amd64.deb
```

**Both roles on one machine**

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.1.1-1_amd64.deb \
  ./service-camouflage-openssh-server_1.1.1-1_amd64.deb
```

Keep your existing `ssh-managed` command, `SshdSessionPath` and host-key pins. If you have not already done so, [register the dedicated listener](#register-the-dedicated-listener-for-updates) so it reloads when Debian replaces `sshd`. Open a fresh SSH connection and transfer a file over SFTP. If Debian has already updated OpenSSH, see [Apply future Debian updates](#apply-future-debian-updates).

## 1. Enroll each client

Start with a working stock OpenSSH listener on the dedicated address or port. Check its [config and PID file requirements](#register-the-dedicated-listener-for-updates) before switching. Install the client on each workstation and runner.

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.1.1-1_amd64.deb
sudo mkdir -p /etc/service-camouflage
```

Obtain the server’s host public key and verify its SHA-256 fingerprint through a trusted console or authenticated inventory. For this example, put `[managed.example.net]:2222` followed by the verified public key on one line in `/etc/service-camouflage/managed-known-hosts`.

Save the following as `/etc/service-camouflage/managed-ssh.conf`. Substitute the endpoint, login name and absolute path to the client’s private key.

```sshconfig
Host managed-site
    HostName managed.example.net
    Port 2222
    User site-user
    IdentityFile /absolute/path/to/provisioned-client-key
    IdentitiesOnly yes
    StrictHostKeyChecking yes
    UserKnownHostsFile /etc/service-camouflage/managed-known-hosts
    GlobalKnownHostsFile /dev/null
    ControlMaster no
    ControlPath none
    RequestNoMoreSessions yes
```

While the server still uses stock OpenSSH, check that `-G` shows `requestnomoresessions yes`. Run `id`, then use `get` on a readable file in SFTP. Use these same client commands for the dedicated endpoint after activation.

```sh
config=/etc/service-camouflage/managed-ssh.conf
ssh-managed -F "$config" -G managed-site | grep '^requestnomoresessions '
ssh-managed -F "$config" managed-site id
sftp -F "$config" -S /usr/bin/ssh-managed managed-site
```

## 2. Activate the dedicated listener

On the server, save the dedicated listener’s working config and install the session program. The listener and authentication program remain Debian’s `/usr/sbin/sshd` and `/usr/lib/openssh/sshd-auth`.

```sh
sudo apt install --no-remove ./service-camouflage-openssh-server_1.1.1-1_amd64.deb
```

Set these options in the global section of the dedicated listener’s `sshd_config`.

```text
SshdSessionPath /usr/lib/service-camouflage/openssh/sshd-session-managed
VersionAddendum none
PrintMotd yes
```

Substitute the dedicated config path below. Check the address, port and both program paths. If validation succeeds, reload **only that listener** with its usual service command. Open a new connection to verify `id`, an interactive login and SFTP.

```sh
config=/absolute/path/to/dedicated/sshd_config
sudo /usr/sbin/sshd -t -f "$config" &&
  sudo /usr/sbin/sshd -T -f "$config" |
  grep -Ei '^(listenaddress|port|sshdsessionpath|sshdauthpath|versionaddendum|printmotd) '
```

## Register the dedicated listener for updates

Register each dedicated listener once. Use a separate, root-owned config under `/etc` and start that listener with its absolute config path, for example `/usr/sbin/sshd -f /etc/service-camouflage/sshd_config`. Put service options in the config file. The registration tool supports `-4`, `-6`, `-D`, `-e` and `-q` alongside `-f`. Give the listener its own PID file under `/run`. Keep the usual administrative listener on its own config and PID file.

1. Set `PidFile /run/service-camouflage-sshd.pid` in the dedicated config. An existing dedicated PID file is also suitable. Check the config and its effective PID file. Substitute your actual config path.

   ```sh
   config=/etc/service-camouflage/sshd_config
   sudo /usr/sbin/sshd -t -f "$config" &&
     sudo /usr/sbin/sshd -T -f "$config" | grep -i '^pidfile '
   ```

2. If you changed the PID file, reload that listener through its existing service manager. Check that its PID file exists, then open a fresh SSH connection.
3. Use `sudo mkdir -p /etc/service-camouflage`, then `sudoedit /etc/service-camouflage/managed-sshd-listeners`. Enter the absolute config path on its own line for each dedicated listener. The list, config, PID file and their parent directories must be root-owned, writable only by root and free of symlinks.
4. Run the following commands once. The first refreshes any registered listener that is still running an older Debian binary, including when you installed a Debian SSH update during migration. The second checks the registered listeners.

   ```sh
   sudo /usr/lib/service-camouflage/openssh/refresh-listeners --reload &&
     sudo /usr/lib/service-camouflage/openssh/refresh-listeners --check
   ```

During an OpenSSH package update, the Debian trigger reloads each registered, running listener so new sessions use the updated Debian listener and worker together. A stopped listener stays stopped. If its PID file is missing, `--check` reports it. Check the listener with its service manager before retrying. If the update reports a reload error, correct the reported entry, then repeat the two commands above. Debian can finish installing its update while you restore the dedicated listener.

## Apply future Debian updates

Leave the managed packages installed and apply Debian updates as usual. Check both ends independently.

For a scheduled job, run [the local client check](../../mcp/README.md#check-the-job-runner-after-a-debian-update) as the job user. To block a run when the client is unverified, a systemd service running as an ordinary user can use `ExecStartPre=/usr/bin/service-camouflage-mcp --check-ssh-client` in its `[Service]` section. Test on a noncritical job first. Monitor service failures and the last successful transfer separately.

| What changed? | What to check |
| --- | --- |
| Server OpenSSH version | The selector tries Debian’s stock session program. Check the [registered listener](#register-the-dedicated-listener-for-updates) and open a new connection. An existing session can stay connected even when a new login fails. |
| Client OpenSSH version | `ssh-managed` stops before connecting if it cannot verify the installation. Alert on failed or overdue jobs. Look for `no qualified managed client` in stderr. Other errors can also return exit code 255. |

**Do not automatically retry with stock SSH on the dedicated endpoint.** The server may still require the managed client. For administration, use your usual endpoint with its verified host key and normal client configuration.

1. Record the last successful run and any missed backups. Check both Debian package versions. If a version changed, install a release qualified for that version when available, clients first.
2. Verify a fresh login and SFTP transfer. Run a test job under the scheduled account and check the resulting file at the destination.
3. Reconcile missed runs before retrying to avoid duplicates. Confirm the next scheduled run finishes and produces the expected output.

## Remove the managed profile

1. Confirm administrative access. Remove only this listener’s path from `/etc/service-camouflage/managed-sshd-listeners`. Restore its saved config, including MOTD policy and `/usr/lib/openssh/sshd-session`. Validate the config and reload the dedicated listener.
2. Restore the original client and job settings. Open a **new** connection with host key verification enabled. Check SFTP and the scheduled job. Let existing managed sessions finish.
3. Once no listener or job on the machine needs a managed package, preview its removal with `apt-get -s remove service-camouflage-openssh-client` or `apt-get -s remove service-camouflage-openssh-server`. If only the intended package would be removed, repeat with `sudo` and without `-s`. Recheck the administrative login and the next job’s output.

## What the tests showed

In the [installed upgrade test](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log), an existing session survived the move from Debian stable to `trixie-backports`. The managed client stopped as expected. New SSH and SFTP tests used Debian’s stock client. Each new Debian revision needs separate qualification.

On one loopback port, Nmap reported `SSHTroll ssh honeypot` with the managed session program. In the same condition with `PrintMotd yes`, SSHamble 0.5.1 `analyze` classified a recorded, **authenticated interactive login** as `session_known_honeypots` offline. Stock OpenSSH displaying the same unmodified Debian `/etc/motd` received the same SSHamble label. The test used PAM disabled. Sites using PAM may already display that notice.

Logs confirmed that the enrolled client sent `no-more-sessions@openssh.com` and the server received it for a single command and for `-N` with zero sessions open. The test did not attempt a second session after that request. Explicit multiplexing permits additional sessions. The separate `eow@openssh.com` output-close extension still depends on the peer’s software name. The ZIP covers all five conditions, SSH, SFTP and rejection of incorrect keys and host-key pins. [Debian build and test runs](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
