# Honeypot camouflage for HTTP, SSH and FTP

This fork lets a real service identify itself as a honeypot while people continue to use its application, SSH sessions or file transfers. The project uses Nmap and other independent tools to check what they report about the same service before activation, while the profile is active and after restoration. The tests measure identification and application behavior. Whether the change deters attackers is untested.

| What do you want to run? | Where to start |
| --- | --- |
| A dedicated OpenSSH listener for clients you manage | [Managed OpenSSH guide](camouflage/native/managed-openssh/README.md) · [導入・更新・復元（日本語）](camouflage/native/managed-openssh/README-ja.md) |
| An existing HTTP or FTP service, stock OpenSSH, or a separate Dropbear SSH service on Debian 13 amd64 | [Native package 1.6.0](camouflage/downloads/service-camouflage_1.6.0_amd64.deb?raw=1) · [サービス別の設定手順（日本語）](camouflage/native/README.md) |
| A local HTTP or SSH demonstration on macOS or Linux | [English walkthrough](#watch-the-earlier-http-walkthrough) · [デモのインストールと使い方（日本語）](camouflage/downloads/README-ja.md) |

## Managed OpenSSH for a dedicated listener

Version 1.0.0 provides a client and a server session worker for the exact Debian 13 amd64 OpenSSH build `1:10.0p1-7+deb13u4`. **Enroll the clients first.** A stock client can log in successfully yet omit OpenSSH’s request to prevent additional sessions on the connection when it sees the SSHTroll identification. Use the managed client for both SSH and SFTP, and keep an ordinary OpenSSH endpoint for other clients. The guide covers host-key verification, update compatibility and restoring the stock service. [Installation guide](camouflage/native/managed-openssh/README.md) · [Packages, checksums and evidence](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0)

In the loopback test, Nmap reported `SSHTroll ssh honeypot` before login. SSHamble classified a saved **authenticated interactive session** as a known honeypot when the server displayed Debian’s standard login notice. The same notice also triggered that classification on stock OpenSSH. The test checked SSH commands, SFTP transfers and rejection of the wrong host pin and client key. [Five-condition measurement ZIP](camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip?raw=1)

<a id="install-the-native-linux-package"></a>

## Native HTTP, SSH and FTP package

Download the Debian 13 amd64 package, then run the command in the download directory. You choose which profiles to enable. [Download version 1.6.0](camouflage/downloads/service-camouflage_1.6.0_amd64.deb?raw=1)

```sh
sudo apt install --no-remove ./service-camouflage_1.6.0_amd64.deb
```

| Service | What clients and Nmap saw in the release tests |
| --- | --- |
| HTTP | HAProxy forwarded requests to lighttpd. With both the origin profile and the active relay, Nmap reported `Dionaea Honeypot httpd`. With the stock origin and the same relay, it reported lighttpd. [HTTP setup](camouflage/native/README.md#http-operations) · [Origin settings](camouflage/native/reference-ja.md#origin-http) |
| FTP | ProFTPD kept serving authenticated uploads and downloads. After a reload, new connections saw the selected greeting and Nmap identified Dionaea or Nepenthes. An existing FTP session continued to read the uploaded files. [FTP setup](camouflage/native/README.md#ftp-operations) |
| SSH | Adding a comment to an existing OpenSSH server kept its host key and Nmap’s `OpenSSH` product label. The separate Dropbear endpoint received the `SSHTroll ssh honeypot` label and served SSH commands and SFTP using its own host key. [OpenSSH setup](camouflage/native/README.md#openssh-addendum) · [Dropbear setup](camouflage/native/README.md#dropbear) |

<a id="profile-labels-in-openssh"></a>

If you used an earlier custom OpenSSH session worker on an endpoint serving stock clients, follow the migration guide. It explains how to keep the OpenSSH software name and the stock client’s additional-session protection. [Migration guide（日本語）](camouflage/native/openssh-session-profiles.md)

The operations archive includes original Nmap XML, application checks and observations taken between selecting a profile on disk and reloading the service. Earlier archives cover HTTP responses and stock OpenSSH separately. [1.6.0 operations](camouflage/downloads/service-camouflage_1.6.0_operations.zip?raw=1) · [1.4.0 HTTP](camouflage/downloads/service-camouflage_1.4.0_http-measurements.zip?raw=1) · [1.5.0 SSH](camouflage/downloads/service-camouflage_1.5.0_ssh-measurements.zip?raw=1) · [Earlier packages and measurements](camouflage/downloads/)

<a id="install-on-linux"></a>

## Earlier HTTP and SSH reference demos

Download the matching installer and ZIP into one directory. On macOS, install Xcode Command Line Tools. On Linux, install Bash, a C compiler, make and unzip. The HTTP demo needs Python 3.9 or later. Add `--with-ssh` for the optional SSH demo, which also needs Python 3.10 or later with venv. Run the installer as your regular user and choose a new destination directory. [install.sh](camouflage/downloads/install.sh?raw=1) · [basehttp-demo.zip](camouflage/downloads/basehttp-demo.zip?raw=1) · [インストール例（日本語）](camouflage/downloads/README-ja.md)

```sh
bash ./install.sh "$HOME/honeypot-demo"
cd "$HOME/honeypot-demo"
```

The HTTP demo checks sign-in, writes and ordinary HTTP OPTIONS. Its generic and product-only BaseHTTP configurations received the Dionaea label in active mode. The full-version BaseHTTP control remained identifiable as `BaseHTTPServer`. The SSH demo uses an isolated key-authenticated service with a built-in `status` command and SFTP. [HTTP reference](camouflage/README.md) · [SSH reference](camouflage/SSH.md)

## Watch the earlier HTTP walkthrough

The English walkthrough shows the macOS demo, follows a request through the adapter and compares the observed labels (1 min 9 sec).

<details>
<summary>Play the captioned walkthrough here (silent)</summary>

![Animated English walkthrough of installation, HTTP forwarding and detector results](camouflage/media/basehttp-walkthrough.gif)

</details>

[Download the MP4 with English narration](https://github.com/thinksyncs/nmap/raw/0cb329f437f17e66bec60430e5763ab27c088446/camouflage/media/basehttp-walkthrough.mp4)

## Upstream and licensing

The Nmap Project develops the scanner used for the service-identification measurements. This fork includes Nmap under the Nmap Public Source License. The Lua reference runtime and its profile tests are available under the BSD 2-Clause license. [Upstream Nmap](https://github.com/nmap/nmap) · [Nmap downloads](https://nmap.org/download.html) · [Nmap documentation](https://nmap.org/docs.html) · [Nmap license](LICENSE) · [Reference code license](camouflage/LICENSE)
