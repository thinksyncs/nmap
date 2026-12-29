# Honeypot camouflage for HTTP, HTTPS, SSH and FTP

Service Camouflage lets a web, SSH or FTP service appear to Nmap as a honeypot while it handles real requests.

## Four-protocol verification

**All four application tests passed on Debian 13 amd64 and Windows Server 2022 and 2025 x64.** This earlier comparison used Managed OpenSSH 1.1.0 on Debian. [1.1.1 has separate SSH results](#managed-openssh). The last column shows Nmap’s local classifications. These tests did not measure whether attacks decreased.

| Protocol | Debian traffic | Windows traffic | Nmap product with camouflage active |
| --- | --- | --- | --- |
| HTTP | Authenticated writes persisted. Wrong passwords returned 401. | Login, 4,096-byte echo and logout passed. Reusing the session returned 401. | `Dionaea Honeypot httpd` |
| HTTPS | HAProxy served the expected bytes over TLS 1.2 and 1.3. | Bundled Nginx served the same 4,096-byte echo over TLS. | `Dionaea Honeypot httpd` |
| SSH | Managed OpenSSH 1.1.0 ran a command and transferred 4,096 bytes over SFTP. | The AsyncSSH demo verified SFTP files after reconnecting. | `SSHTroll ssh honeypot` |
| FTP | ProFTPD kept the connection open across reloads. Uploads and downloads matched. | The bundled ProFTPD transferred 65,536 bytes in each configuration. | `Dionaea honeypot ftpd` or `Nepenthes HoneyTrap fake vulnerable ftpd` by profile. Windows used a separate test build. |

On Debian, Nmap reported `lighttpd` for HTTP and HTTPS until we applied the packaged lighttpd profile. The SSH result applies to Managed OpenSSH. Earlier tests of the comment-only profile in native package 1.6.0 returned `OpenSSH`.

On Windows, we measured FTP classification on Server 2022 using a separate build of ProFTPD 1.3.9f. The bundled executable passed transfer tests on both Windows versions. Its Nmap classification remains unverified.

[Linux and Windows logs, baseline results and CI runs](review/four-protocols/README.md#linux-and-windows) · [Earlier logs and Nmap XML](review/four-protocols/published-four-protocols-verification.zip?raw=true)

Earlier macOS tests ran on GitHub-hosted virtual machines. **[Physical Mac](review/four-protocols/README.md#physical-mac) traffic and Nmap results remain unverified.**

## Watch the demo

[Watch the HTTP and SSH walkthrough on GitHub Pages](https://thinksyncs.github.io/nmap/) with English narration and captions. It follows an HTTP request and an authenticated SSH session, compares Nmap’s results with camouflage on and off, and explains how the managed SSH server handles a Debian update.

<details>
<summary>Play the captioned walkthrough in this README (English, silent)</summary>

![A web app serves an HTTP request and an OpenSSH user transfers a file while Nmap classifies both services.](camouflage/media/service-camouflage.gif)

</details>

## Choose a package

**Before downloading Managed OpenSSH 1.1.1**, check that both ends run Debian 13 amd64 with OpenSSH package `1:10.0p1-7+deb13u4`. Keep a separate administrative login and enroll every device and job that uses the dedicated listener. If a Debian update changes the client version, **new `ssh-managed` jobs stop until a compatible release is available**. Keep critical backups on a separate, verified route if they cannot wait.

| What do you want to do? | Start here |
| --- | --- |
| Check a scheduled job’s local SSH client or read service status on Debian 13 amd64 | [MCP 0.2.0 downloads](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.2.0) · [Setup and recovery](camouflage/mcp/README.md) · [日本語の導入・復旧手順](camouflage/mcp/README-ja.md) |
| Use a real OpenSSH server with clients you manage on Debian 13 amd64 | [Managed OpenSSH 1.1.1 downloads](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.1.1) · [Setup](camouflage/native/managed-openssh/README.md) · [日本語の導入・復元手順](camouflage/native/managed-openssh/README-ja.md) |
| Try the HTTP, HTTPS, SSH and FTP demos on Windows x64 | [Windows demo download and setup](https://github.com/thinksyncs/nmap/releases/tag/windows-demo) |
| Configure an HTTP proxy, an SSH profile or an FTP service on Debian 13 amd64 | [Native package 1.6.0](https://raw.githubusercontent.com/thinksyncs/nmap/ec950189098c1d0a80d59f267a31c94169a9edf9/camouflage/downloads/service-camouflage_1.6.0_amd64.deb) · [English overview](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/README.md) · [日本語の設定手順](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/camouflage/native/README.md) |
| Try camouflage locally on Linux or macOS | [HTTP and SSH demo](#try-the-local-demo) · [日本語のデモ手順](camouflage/downloads/README-ja.md) |

## Service Camouflage MCP 0.2.0

Download the [Debian package](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/service-camouflage-mcp_0.2.0-1_amd64.deb), [signed build provenance](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/provenance.jsonl), [checksums](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/SHA256SUMS) and [test record](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/verification.txt) together. [Verify the signature before installing](camouflage/mcp/README.md#install-or-upgrade-to-020).

Run `service-camouflage-mcp --check-ssh-client` as the job user. Exit 0 means local files match, 1 predicts a stop before connecting, and 2 means the check could not confirm eligibility. Monitor the actual transfer separately.

In the [release test](https://github.com/thinksyncs/nmap/actions/runs/52556384734), reinstalling a missing client restored a 16,384-byte backup. After a Debian upgrade the client stayed blocked. A separate SFTP endpoint recovered the missed file without a duplicate write. The local check took a median 6.73 ms across 21 trials on that runner.

[Support and update policy](SUPPORT.md) · [Compare operational costs with incident losses](review/operational-impact/README.md)

## Managed OpenSSH

In the [1.1.1 release test](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/managed-openssh-evidence-1.1.1.zip), SSH and SFTP passed in all five configurations. The logs confirmed that the enrolled client sent the request to block additional sessions and the server received it. Nmap reported `SSHTroll ssh honeypot` with the profile active and `OpenSSH` after rollback.

During the [Debian upgrade test](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log), an existing session stayed connected. New SSH and SFTP tests used the stock client after both ends updated. The managed client stopped before connecting. [Upgrade from 1.1.0 or 1.0.0](camouflage/native/managed-openssh/README.md#upgrade-an-existing-installation) · [Check scheduled jobs after updates](camouflage/native/managed-openssh/README.md#apply-future-debian-updates)

Check [Managed OpenSSH builds](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml) and [published packages](https://github.com/thinksyncs/nmap/releases) for supported Debian revisions. There is no guaranteed turnaround for a new compatible build.

## Try the local demo

<a id="install-on-linux"></a>
<a id="try-the-http-demo-on-mac"></a>

The demo runs on your own machine. You need Python 3.9+ for HTTP, or Python 3.10+ with `venv` to include SSH. On Debian or Ubuntu, install `build-essential`, `unzip`, `curl` and `python3-venv`. On macOS, install the Xcode Command Line Tools.

1. Download [install.sh](https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads/install.sh) and [basehttp-demo.zip](https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads/basehttp-demo.zip) into the **same folder**.
2. Open a terminal in that folder. Run `bash ./install.sh "$HOME/honeypot-demo"` with a new destination. To include SSH, use `bash ./install.sh --with-ssh "$HOME/honeypot-demo"`.
3. Start the application and adapter in separate terminals using the commands printed by the installer. For the SSH example, follow the key setup and login steps. [SSH demo](camouflage/SSH.md#start-the-service-yourself)

<a id="http-scan-results"></a>

With the bundled BaseHTTP app, Nmap reported `Dionaea Honeypot httpd` only while camouflage was active. The full-version BaseHTTP banner still identifies the app. [HTTP comparison](camouflage/README.md#reproduce-the-comparison)

## Development

[HTTP reference implementation](camouflage/README.md) · [Project roadmap](docs/honeypot-camouflage-roadmap.md) · [Development instructions](AGENTS.md)

This repository is a fork of Nmap. Upstream maintains the scanner, its documentation and its licensing terms. [Nmap downloads](https://nmap.org/download.html) · [Nmap manual](https://nmap.org/book/man.html) · [License](LICENSE) · [Contributing](CONTRIBUTING.md)
