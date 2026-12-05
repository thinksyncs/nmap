# Managed OpenSSH 1.0.0 for Debian 13 amd64

This optional client and server pair lets a dedicated Debian OpenSSH listener identify itself as `SSH-2.0-SSHTroll` while serving real SSH and SFTP sessions. Enrolled clients use `ssh-managed` to request OpenSSH's additional-session restriction for this host. Debian's ordinary `ssh`, `sshd` and authentication program keep their usual paths. [日本語](README-ja.md) · [Version 1.0.0 release](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0)

**Enroll the clients first.** A stock OpenSSH client can authenticate and run commands on this listener while silently omitting `no-more-sessions@openssh.com` because it sees the SSHTroll name. Each SSH and SFTP invocation to the listener must use the managed executable with the host-specific setting. For a mixed client population, use a dedicated address or port for enrolled clients and keep the ordinary OpenSSH endpoint available for everyone else.

## Verify the release

Version 1.0.0 targets Debian 13 amd64 with Debian OpenSSH `1:10.0p1-7+deb13u4` (the executable reports `OpenSSH_10.0p2`). Check `dpkg --print-architecture` and `dpkg-query -W openssh-client` on clients, and `dpkg-query -W openssh-server` on the server. If the Debian build differs, use a release tested for that build. OpenSSH's internal interface between the listener, session and authentication programs is version-specific.

Download these four files from tag `managed-openssh-v1.0.0` into one directory. Run `sha256sum -c SHA256SUMS` in that directory before installation. [Release page](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0)

- [service-camouflage-openssh-client_1.0.0-1_amd64.deb](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-client_1.0.0-1_amd64.deb)
- [service-camouflage-openssh-server_1.0.0-1_amd64.deb](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-server_1.0.0-1_amd64.deb)
- [managed-openssh-evidence-1.0.0.zip](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip)
- [SHA256SUMS](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/SHA256SUMS)

## 1. Enroll and check each client

Install the client on each authorized workstation or automation runner. This adds `/usr/bin/ssh-managed`, backed by `/usr/lib/service-camouflage/openssh/ssh-managed`.

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.0.0-1_amd64.deb
```

Provision the server's host **public** key from a trusted console or an existing authenticated inventory. Verify its SHA-256 fingerprint through that channel. For the example endpoint, the dedicated known-hosts file at `/etc/service-camouflage/managed-known-hosts` must contain an entry for `[managed.example.net]:2222` with that verified public key. Use your own hostname, port, login and client identity file in this separate client configuration, for example `/etc/service-camouflage/managed-ssh.conf`.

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

With the server still using its ordinary session program, check the effective settings, run an authorized command, and check an SFTP transfer. Pass the same executable to Debian's SFTP client. Include file-transfer jobs, scheduled commands and forwarding-only clients in this enrollment.

```sh
config=/etc/service-camouflage/managed-ssh.conf
/usr/bin/ssh-managed -F "$config" -G managed-site |
  grep -E '^(hostname|port|requestnomoresessions|stricthostkeychecking|userknownhostsfile) '
/usr/bin/ssh-managed -F "$config" managed-site id
/usr/bin/sftp -F "$config" -S /usr/bin/ssh-managed managed-site
```

With `ControlMaster no`, the managed client sends `no-more-sessions@openssh.com` after opening its initial session. With `ssh-managed -N` it sends the request with zero session channels open. A deliberately enabled multiplexing master omits the request so that it can serve subsequent sessions. The option restores this particular restriction for enrolled clients. Other extensions retain their existing behavior. For example, sending `eow@openssh.com` when local session output closes still depends on the peer's software identification.

## 2. Enable an isolated server listener

After client enrollment, install the worker on the intended Debian server. Keep an independent administrative connection available. Start with a separately configured listener on an unused port or address, using its own explicitly configured host key, user authorization and SFTP settings.

```sh
sudo apt install --no-remove ./service-camouflage-openssh-server_1.0.0-1_amd64.deb
```

Preserve a copy of the dedicated listener's configuration. In its **global** section select the managed session worker. The measured profile also enabled the distribution's unmodified `/etc/motd` for authenticated interactive logins. PAM was disabled in the fixture. On a site using PAM, check how that site already displays the notice.

```text
SshdSessionPath /usr/lib/service-camouflage/openssh/sshd-session-managed
VersionAddendum none
PrintMotd yes
```

Keep the stock Debian `/usr/sbin/sshd` and `/usr/lib/openssh/sshd-auth`. Validate the dedicated configuration, then inspect its effective listener, session worker, authentication program and MOTD settings. Replace the example path below with the dedicated listener's config.

```sh
config=/absolute/path/to/dedicated/sshd_config
sudo /usr/sbin/sshd -t -f "$config" &&
  sudo /usr/sbin/sshd -T -f "$config" |
  grep -E '^(listenaddress|port|sshdsessionpath|sshdauthpath|versionaddendum|printmotd) '
```

Start or reload **that listener** using its own service management procedure. Open a fresh pinned connection and verify command execution, an interactive login with a PTY and SFTP from an enrolled client before sending other clients to it. Established connections keep the behavior negotiated at login.

## Observations and rollback

On one loopback endpoint, stock Nmap reported `SSHTroll ssh honeypot` when the worker was enabled. SSHamble 0.5.1 `analyze` put a captured **authenticated PTY shell** in `session_known_honeypots` when Debian's ordinary MOTD was displayed. Both outcomes occurred in the same combined condition. The notice by itself produced the same SSHamble category on ordinary Debian OpenSSH. The evidence records the five conditions, wrong-key and wrong-pin rejection, SSH commands, SFTP transfers, and session requests with connection sharing on and off. [Versioned evidence ZIP](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip)

To roll back, **restore the server first**. Restore the saved settings or select Debian's `/usr/lib/openssh/sshd-session` and restore the site's previous MOTD policy. Validate and reload the dedicated listener. Verify the stock OpenSSH identification, pin, commands and SFTP on a fresh connection. Drain or reconnect existing sessions before retiring the custom worker. Once all affected endpoints use stock OpenSSH, revert the client commands/configuration and remove the optional packages according to site policy.

For Debian security updates, switch the dedicated listener back to the stock session program and verify a fresh login before removing the version-specific packages or upgrading Debian OpenSSH. Apply the Debian update on its normal schedule. Keep the stock worker active until a managed pair is qualified for the updated Debian build.

GitHub Actions checks Debian's signed package indexes daily. A version or source change requires review. For a reviewed version it builds both programs, runs the five configurations and compares the binaries in the Debian packages with the exact executables used in the trial. [Build and test results](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
