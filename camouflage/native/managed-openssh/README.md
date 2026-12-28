# Managed OpenSSH 1.1.1 for Debian 13 amd64

[日本語](README-ja.md)

With these packages, users can run commands and transfer files over SFTP while Nmap identifies the OpenSSH server as `SSHTroll ssh honeypot`. **Enroll every client before enabling camouflage on the dedicated listener.** A stock client can log in but omit OpenSSH’s request to block additional sessions on that connection.

## Check the version and download

Run `dpkg --print-architecture` on both machines, `dpkg-query -W openssh-client` on clients and `dpkg-query -W openssh-server` on the server. This release supports Debian 13 on `amd64`. Its managed programs are qualified for Debian OpenSSH `1:10.0p1-7+deb13u4` (OpenSSH reports `10.0p2`). You can keep applying Debian security updates when that version changes.

Download all five files from [Managed OpenSSH 1.1.1](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.1.1) into one directory. Run `sha256sum -c SHA256SUMS` there and check that all entries report `OK`.

- [Client package (.deb)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-client_1.1.1-1_amd64.deb)
- [Server package (.deb)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-server_1.1.1-1_amd64.deb)
- [Verification results (.zip)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/managed-openssh-evidence-1.1.1.zip)
- [Installed upgrade test log](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log)
- [Checksums (SHA256SUMS)](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/SHA256SUMS)

## Upgrade an existing installation

You can upgrade directly from 1.1.0 or 1.0.0. Version 1.1.1 rechecks the Debian package version after verifying the files. It also rejects a package query if a read fails, even after all expected bytes arrive.

[Service Camouflage MCP 0.1.0](../../mcp/README.md) recognizes only the 1.1.0 package hashes, so it reports `unknown` for the `next_session` prediction on 1.1.1.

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

Start with a working stock OpenSSH listener on a dedicated address or port. Keep the usual administrative endpoint available. Install the client on every workstation and runner that will use the dedicated listener, including SFTP and forwarding jobs.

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

After migrating to 1.1.1, leave both managed packages installed and apply OpenSSH updates through your usual Debian update process. Each new connection uses the dedicated listener’s existing address, port, keys and authentication settings. When the server detects an unqualified Debian build, it starts Debian’s stock session program. The old managed binary stays unused.

When the client’s own Debian build changes, `ssh-managed` exits before connecting. This protects against connecting to a still-camouflaged server with a client that omits the additional-session safeguard. Use stock SSH or SFTP with your regular, host-key-verified administrative endpoint and its usual client configuration. Jobs using `ssh-managed` need the newly qualified client package to resume. When a managed release covers the updated Debian version, install it on enrolled clients first, then on the server. Verify a fresh login and SFTP transfer.

## Remove the managed profile

Remove this listener’s config path from `/etc/service-camouflage/managed-sshd-listeners` when retiring the profile. Debian will then skip this listener on future updates. Restore the saved server config, including its MOTD policy and stock session program `/usr/lib/openssh/sshd-session`. Repeat the config checks, reload the dedicated listener and verify a **fresh** pinned SSH login and SFTP transfer. Existing connections retain the behavior negotiated when they opened. Drain them before removing the managed packages or retiring the client settings.

## What the tests showed

The installed-upgrade test uses Debian’s signed packages to move from stable OpenSSH `1:10.0p1-7+deb13u4` to the newer `trixie-backports` build on the same endpoint. This tests a real change of OpenSSH version. Future stable security revisions still need individual qualification before camouflage can resume. [Installed upgrade log](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log)

On one loopback port, Nmap reported `SSHTroll ssh honeypot` with the managed session program. In the same condition with `PrintMotd yes`, SSHamble 0.5.1 `analyze` classified a recorded, **authenticated interactive login** as `session_known_honeypots` offline. Stock OpenSSH displaying the same unmodified Debian `/etc/motd` received the same SSHamble label. The test used PAM disabled. Sites using PAM may already display that notice.

The enrolled client sent `no-more-sessions@openssh.com` for a single command and for `-N` with zero sessions open. A deliberately shared multiplexing connection permits additional sessions. The separate `eow@openssh.com` output-close extension still depends on the peer’s software name. The evidence ZIP includes all five conditions, SSH and SFTP results, and wrong-key and wrong-pin rejection. [Debian build and test runs](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
