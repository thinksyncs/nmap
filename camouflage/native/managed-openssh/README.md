# Managed OpenSSH 1.0.0 for Debian 13 amd64

[日本語](README-ja.md)

With these packages, users can run commands and transfer files over SFTP while Nmap identifies the OpenSSH server as `SSHTroll ssh honeypot`. **Enroll every client before enabling camouflage on the dedicated listener.** A stock client can log in but omit OpenSSH’s request to block additional sessions on that connection.

## Check the version and download

Run `dpkg --print-architecture` on both machines, `dpkg-query -W openssh-client` on clients and `dpkg-query -W openssh-server` on the server. This pair requires `amd64` and Debian package version `1:10.0p1-7+deb13u4` (OpenSSH reports `10.0p2`).

Download all four files from tag `managed-openssh-v1.0.0` into one directory. Run `sha256sum -c SHA256SUMS` there and check that all three entries report `OK`.

- [Client package (.deb)](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-client_1.0.0-1_amd64.deb)
- [Server package (.deb)](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-server_1.0.0-1_amd64.deb)
- [Verification results (.zip)](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip)
- [Checksums (SHA256SUMS)](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/SHA256SUMS)

## 1. Enroll each client

Start with a working stock OpenSSH listener on a dedicated address or port. Keep the usual administrative endpoint available. Install the client on every workstation and runner that will use the dedicated listener, including SFTP and forwarding jobs.

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.0.0-1_amd64.deb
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
sudo apt install --no-remove ./service-camouflage-openssh-server_1.0.0-1_amd64.deb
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
  grep -E '^(listenaddress|port|sshdsessionpath|sshdauthpath|versionaddendum|printmotd) '
```

## 3. Roll back or update Debian

Restore the saved server config, including its MOTD policy and stock session program `/usr/lib/openssh/sshd-session`. Repeat the config checks, reload the dedicated listener and verify a **fresh** pinned SSH login and SFTP transfer. Existing connections retain the behavior negotiated when they opened. Drain them before removing the managed packages or retiring the client settings.

Follow the same server-first procedure before a Debian OpenSSH security update. Remove the packages tied to the old build, apply the Debian update on schedule and use stock OpenSSH until a managed pair is qualified for the new build.

## What the tests showed

On one loopback port, Nmap reported `SSHTroll ssh honeypot` with the managed session program. In the same condition with `PrintMotd yes`, SSHamble 0.5.1 `analyze` classified a recorded, **authenticated interactive login** as `session_known_honeypots` offline. Stock OpenSSH displaying the same unmodified Debian `/etc/motd` received the same SSHamble label. The test used PAM disabled. Sites using PAM may already display that notice.

The enrolled client sent `no-more-sessions@openssh.com` for a single command and for `-N` with zero sessions open. A deliberately shared multiplexing connection permits additional sessions. The separate `eow@openssh.com` output-close extension still depends on the peer’s software name. The evidence ZIP includes all five conditions, SSH and SFTP results, and wrong-key and wrong-pin rejection. [Debian build and test runs](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
