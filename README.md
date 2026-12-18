# Honeypot camouflage for HTTP, HTTPS, SSH and FTP

Service Camouflage lets a web, SSH or FTP service appear to Nmap as a honeypot while it handles real requests.

## Four-protocol verification

| Protocol | Application tests on Debian 13 amd64 (all passed) | Stock Nmap observations from separate tests |
| --- | --- | --- |
| HTTP | Wrong password returned 401. Authenticated GET returned 200 and the expected 4,096 bytes. | With camouflage active, Debian’s default lighttpd settings gave `lighttpd`. Adding the packaged lighttpd profile gave `Dionaea Honeypot httpd`. |
| HTTPS | HAProxy terminated TLS 1.2 and 1.3. The payload matched over both. The client rejected a wrong hostname and an untrusted CA. | On Apple Silicon, Apache forwarding HTTP after TLS termination gave `ssl/unknown`. HAProxy forwarding decrypted bytes in TCP mode gave `Dionaea Honeypot httpd`. |
| SSH | Managed OpenSSH accepted an enrolled key for command execution and a 4,096-byte SFTP round trip. It rejected an unregistered key. | Managed OpenSSH 1.1.0 gave `SSHTroll ssh honeypot`, then `OpenSSH` after rollback. The comment-only profile in native package 1.6.0 gave `OpenSSH` throughout. |
| FTP | ProFTPD rejected a wrong password (530). An authenticated upload and download matched byte for byte (65,536 bytes). | The two Debian profiles gave `Dionaea honeypot ftpd` and `Nepenthes HoneyTrap fake vulnerable ftpd`. Restoring the default gave `ProFTPD`. |

All four protocols also passed application tests on GitHub-hosted macOS (Apple Silicon and Intel) and Windows Server 2022 and 2025. The Mac tests used an external TLS endpoint and a separate ProFTPD installation. The Windows bundle used Nginx for TLS. [Verification logs and CI runs](review/four-protocols/README.md) · [Download the logs and Nmap XML](review/four-protocols/published-four-protocols-verification.zip?raw=true)

**Physical Mac hardware remains unverified for both application traffic and Nmap classification.** The macOS results above come from GitHub-hosted virtual machines. [Self-hosted Mac test status](review/four-protocols/README.md#physical-mac)

## Watch the demo

[Watch the HTTP and SSH walkthrough on GitHub Pages](https://thinksyncs.github.io/nmap/) with English narration and captions. It follows an HTTP request and an authenticated SSH session, compares Nmap’s results with camouflage on and off, and explains how the managed SSH server handles a Debian update.

<details>
<summary>Play the captioned walkthrough in this README (English, silent)</summary>

![A web app serves an HTTP request and an OpenSSH user transfers a file while Nmap classifies both services.](camouflage/media/service-camouflage.gif)

</details>

## Choose a package

| What do you want to do? | Start here |
| --- | --- |
| Check service status and verification results with a local MCP client on Debian 13 amd64 | [Read-only MCP setup](camouflage/mcp/README.md) · [日本語の設定手順](camouflage/mcp/README-ja.md) |
| Use a real OpenSSH server with clients you manage on Debian 13 amd64 | [Managed OpenSSH 1.1.0 downloads](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.1.0) · [Setup](camouflage/native/managed-openssh/README.md) · [日本語の導入・復元手順](camouflage/native/managed-openssh/README-ja.md) |
| Try the HTTP, HTTPS, SSH and FTP demos on Windows x64 | [Windows demo download and setup](https://github.com/thinksyncs/nmap/releases/tag/windows-demo) |
| Configure an HTTP proxy, an SSH profile or an FTP service on Debian 13 amd64 | [Native package 1.6.0](https://raw.githubusercontent.com/thinksyncs/nmap/ec950189098c1d0a80d59f267a31c94169a9edf9/camouflage/downloads/service-camouflage_1.6.0_amd64.deb) · [English overview](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/README.md) · [日本語の設定手順](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/camouflage/native/README.md) |
| Try camouflage locally on Linux or macOS | [HTTP and SSH demo](#try-the-local-demo) · [日本語のデモ手順](camouflage/downloads/README-ja.md) |

## Managed OpenSSH

Use the managed client on every device or job that connects to the dedicated listener. Install and test `ssh-managed` **before** enabling the server profile. Stock clients can omit the request that prevents additional sessions when the server identifies itself as `SSHTroll`. Upgrade the managed packages to 1.1.0 and register the dedicated listener once so Debian can update OpenSSH independently. A server on an unqualified build uses Debian’s stock session program. A managed client on an unqualified build stops before connecting. [Upgrade an existing 1.0.0 installation](camouflage/native/managed-openssh/README.md#upgrade-an-existing-100-installation)

In the release test, Nmap identified the active server as `SSHTroll ssh honeypot` and identified it as `OpenSSH` after rollback. SSH, SFTP and the additional-session protection worked with the enrolled client in all five configurations. [Measurements](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.0/managed-openssh-evidence-1.1.0.zip)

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
