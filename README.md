# Honeypot camouflage for HTTP, SSH and FTP

These packages let a working service look like a honeypot to a network scanner. The application still handles real requests. For SSH, that includes key authentication, shell access and SFTP.

| What do you want to do? | Start here |
| --- | --- |
| Use a real OpenSSH server with clients you manage on Debian 13 amd64 | [Managed OpenSSH 1.0.0 downloads](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0) · [Setup](camouflage/native/managed-openssh/README.md) · [日本語の導入・復元手順](camouflage/native/managed-openssh/README-ja.md) |
| Configure an HTTP proxy, an SSH profile or an FTP service on Debian 13 amd64 | [Native package 1.6.0](https://raw.githubusercontent.com/thinksyncs/nmap/ec950189098c1d0a80d59f267a31c94169a9edf9/camouflage/downloads/service-camouflage_1.6.0_amd64.deb) · [English overview](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/README.md) · [日本語の設定手順](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/camouflage/native/README.md) |
| Try camouflage locally on Linux or macOS | [HTTP and SSH demo](#try-the-local-demo) · [日本語のデモ手順](camouflage/downloads/README-ja.md) |
| Run the HTTP, HTTPS, SSH and FTP demos on Windows x64 | [Windows x64 ZIP](https://github.com/thinksyncs/nmap/releases/download/windows-demo/basehttp-demo-windows-x64-bundle.zip) · [Windows setup](camouflage/downloads/README-windows.md) · [日本語のデモ手順](camouflage/downloads/README-windows-ja.md) |

## Managed OpenSSH

Use the managed client on every device or job that connects to the dedicated listener. Install and test `ssh-managed` **before** enabling the server profile. Stock clients can omit the request that prevents additional sessions when the server identifies itself as `SSHTroll`. Version 1.0.0 requires Debian's `openssh-client` or `openssh-server` package at `1:10.0p1-7+deb13u4`.

In the release test, Nmap identified the active server as `SSHTroll ssh honeypot` and identified it as `OpenSSH` after rollback. SSH, SFTP and the additional-session protection worked with the enrolled client in all five configurations. [Measurements](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip)

## Try the local demo

<a id="install-on-linux"></a>
<a id="try-the-http-demo-on-mac"></a>

The demo runs on your own machine. You need Python 3.9+ for HTTP, or Python 3.10+ with `venv` to include SSH. On Debian or Ubuntu, install `build-essential`, `unzip`, `curl` and `python3-venv`. On macOS, install the Xcode Command Line Tools.

1. Download [install.sh](https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads/install.sh) and [basehttp-demo.zip](https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads/basehttp-demo.zip) into the **same folder**.
2. Open a terminal in that folder. Run `bash ./install.sh "$HOME/honeypot-demo"` with a new destination. To include SSH, use `bash ./install.sh --with-ssh "$HOME/honeypot-demo"`.
3. Start the application and adapter in separate terminals using the commands printed by the installer. For the SSH example, follow the key setup and login steps. [SSH demo](camouflage/SSH.md#start-the-service-yourself)

<a id="http-scan-results"></a>

With the bundled BaseHTTP app, Nmap reported `Dionaea Honeypot httpd` only while camouflage was active. The full-version BaseHTTP banner still identifies the app. [HTTP comparison](camouflage/README.md#reproduce-the-comparison)

## Watch the demo

<details>
<summary>Play the captioned HTTP walkthrough in this README (English, 1 min 9 sec)</summary>

![English walkthrough of Mac installation, HTTP forwarding and the Nmap result](camouflage/media/basehttp-walkthrough.gif)

</details>

[MP4 with English narration](https://github.com/thinksyncs/nmap/raw/0cb329f437f17e66bec60430e5763ab27c088446/camouflage/media/basehttp-walkthrough.mp4)

## Development

[HTTP reference implementation](camouflage/README.md) · [Project roadmap](docs/honeypot-camouflage-roadmap.md) · [Development instructions](AGENTS.md)

This repository is a fork of Nmap. Upstream maintains the scanner, its documentation and its licensing terms. [Nmap downloads](https://nmap.org/download.html) · [Nmap manual](https://nmap.org/book/man.html) · [License](LICENSE) · [Contributing](CONTRIBUTING.md)
