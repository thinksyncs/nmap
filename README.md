# Honeypot camouflage for HTTP, SSH and FTP

The native Linux package presents three working services as honeypots. HAProxy forwards HTTP to your application, a key-authenticated Dropbear endpoint runs commands and SFTP for its Unix account, and a ProFTPD configuration changes the FTP greeting. The package uses standard Linux tools, C and Lua.

## Install the native Linux package

Download the Debian 13 amd64 package and run this in the download directory.

```sh
sudo apt install --no-remove ./service-camouflage_1.0.0_amd64.deb
```

Enable each profile on the intended listener. The SSH endpoint has its own keys and account policy. The guide covers activation, switching back, and the four-condition loopback comparison. [Download the Debian package](camouflage/downloads/service-camouflage_1.0.0_amd64.deb) · [構成・設定・検証手順（日本語）](camouflage/native/README.md).

On the same three loopback ports, Nmap reported `Dionaea Honeypot httpd`,
`SSHTroll ssh honeypot` and `Dionaea honeypot ftpd` with all profiles active.
Authenticated HTTP reads and writes, SSH commands and SFTP, and FTP transfers
passed before and after each scan.

## Earlier HTTP and SSH reference demos

The HTTP demo puts an adapter in front of a working HTTP application. Clients can
still sign in, read and write data, and use ordinary HTTP OPTIONS. With the
adapter active, an independent Nmap scan can identify the service as a honeypot.
The experiment measures that label on loopback. Attacker deterrence is untested.

The SSH demo runs a key-authenticated service. In active mode, Nmap identifies
it as `SSHTroll ssh honeypot` while clients can still run `status` and transfer
a file over SFTP. [Run the SSH demo and reproduce the four scans](camouflage/SSH.md).

## Watch the earlier HTTP walkthrough

The English walkthrough follows a request through the adapter, shows how to
start the packaged Mac demo, and compares the detector results (1 min 9 sec).

<details>
<summary>Play the captioned walkthrough here (silent)</summary>

![Animated English walkthrough of installation, HTTP forwarding and detector results](camouflage/media/basehttp-walkthrough.gif)

</details>

[Download the MP4 with English narration](https://github.com/thinksyncs/nmap/raw/0cb329f437f17e66bec60430e5763ab27c088446/camouflage/media/basehttp-walkthrough.mp4)

## Install the earlier Python demo on Linux

The bundle includes the HTTP adapter, Lua source, and an optional SSH/SFTP
service. Use Python 3.9+ for HTTP, or Python 3.10+ with `venv` for SSH.
On Debian or Ubuntu, install the build tools and utilities once:

```sh
sudo apt install build-essential unzip curl python3 python3-venv
```

Run the following in a download directory as your regular user. Pick a new
installation directory. The installer checks the ZIP checksum and builds Lua.

```sh
release=https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads
curl -fLO "$release/install.sh" && curl -fLO "$release/basehttp-demo.zip" &&
  bash ./install.sh --with-ssh "$HOME/honeypot-demo"
```

Omit `--with-ssh` for an offline HTTP install after downloading both files.
The installer prints the HTTP startup commands. For SSH, follow the key
generation, startup and login example in the installed `README-ja.md`.
[ダウンロードと日本語の起動手順](camouflage/downloads/README-ja.md) · [SSH guide](camouflage/SSH.md).

## Try the HTTP demo on Mac

You need Python 3.9 or later and Xcode Command Line Tools.
Download both **install.sh** and **basehttp-demo.zip** from the
[Mac demo folder](camouflage/macos/) to Downloads. Keep the ZIP intact.

```sh
cd ~/Downloads && bash ./install.sh
```

The installer checks the ZIP, builds Lua locally, and prints two commands.
Run **Terminal 1** to start the application, then **Terminal 2** in another
terminal to start the adapter. In a third terminal, check the application:

```sh
curl --noproxy '*' -i http://127.0.0.1:8081/health
```

Expect `200 OK`, `Server: BaseHTTP`, and a body of `ok`. Press Ctrl+C in the
two server terminals to stop the demo.

## HTTP scan results

With the packaged BaseHTTP app and its product-only banner, the detector
reported `Dionaea Honeypot httpd` only when camouflage was active. Direct,
pass-through, and restored connections received no honeypot label. With the
full-version banner, the detector identified `BaseHTTPServer` in all four cases.

The earlier Linux and Mac bundles include the product-only presentation. The
[implementation guide](camouflage/README.md) covers both presentations. The
[recorded experiment](review/codex-cloud/http-camouflage-20261122/README.md)
documents the earlier full-version control. For development, see the
[project roadmap](docs/honeypot-camouflage-roadmap.md).
The [recovered HTTP baseline](review/honeypot-signals-v0.1.0/README.md) preserves
the original experiment.

<details>
<summary>Upstream Nmap downloads, documentation and licensing</summary>

### Nmap [![Build Status](https://github.com/nmap/nmap/actions/workflows/build.yml/badge.svg)](https://github.com/nmap/nmap/actions/workflows/build.yml)

Nmap is released under a custom license, which is based on (but not compatible
with) GPLv2. The Nmap license allows free usage by end users, and we also offer
a commercial license for companies that wish to redistribute Nmap technology
with their products. See [Nmap Copyright and Licensing](https://nmap.org/book/man-legal.html)
for full details.

The latest version of this software as well as binary installers for Windows,
macOS, and Linux (RPM) are available from
[Nmap.org](https://nmap.org/download.html)

Full documentation is also available
[on the Nmap.org website](https://nmap.org/docs.html).

Questions and suggestions may be sent to
[the Nmap-dev mailing list](https://nmap.org/mailman/listinfo/dev).

### Installing upstream Nmap
Ideally, you should be able to just type:

    ./configure
    make
    make install

For far more in-depth compilation, installation, and removal notes, read the
[Nmap Install Guide](https://nmap.org/book/install.html) on Nmap.org.

### Using Nmap
Nmap has a lot of features, but getting started is as easy as running `nmap
scanme.nmap.org`. Running `nmap` without any parameters will give a helpful
list of the most common options, which are discussed in depth in [the man
page](https://nmap.org/book/man.html). Users who prefer a graphical interface
can use the included [Zenmap front-end](https://nmap.org/zenmap/).

### Contributing to Nmap
Information about filing bug reports and contributing to the Nmap project can
be found in the [HACKING](HACKING) and [CONTRIBUTING.md](CONTRIBUTING.md)
files.

</details>
