# Honeypot camouflage for HTTP and SSH services

> **Managed OpenSSH 1.0.0 for Debian 13 amd64.** The optional client and server packages give a dedicated OpenSSH listener the SSHTroll identity while it serves SSH and SFTP. Enroll the clients first so they request OpenSSH's additional-session restriction. [Install and roll back (English)](camouflage/native/managed-openssh/README.md) · [導入と復元（日本語）](camouflage/native/managed-openssh/README-ja.md) · [Debian packages, checksums and measurements](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0)

The HTTP demo puts an adapter in front of a working HTTP application. Clients can
still sign in, read and write data, and use ordinary HTTP OPTIONS. With the
adapter active, an independent Nmap scan can identify the service as a honeypot.
The experiment measures that label on loopback. Attacker deterrence is untested.

The SSH demo runs a key-authenticated service. In active mode, Nmap identifies
it as `SSHTroll ssh honeypot` while clients can still run `status` and transfer
a file over SFTP. [Run the SSH demo and reproduce the four scans](camouflage/SSH.md).

For endpoints serving stock OpenSSH clients, the two comment-only profiles keep the actual OpenSSH
identification and append `SSHTroll` or `sshesame` when the comment fits
within the 255-byte SSH identification line. This preserves
the stock client's `no-more-sessions@openssh.com` protection, including for
nonmultiplexed `ssh -N` connections. In the Debian tests, stock Nmap reported
OpenSSH with either profile enabled. This misses the project's SSH honeypot
false-positive goal. CI records the compatibility results and withholds the
camouflage candidate unless a working profile actually receives both the
pre-login Nmap honeypot verdict and the post-login SSHamble verdict in the
same active configuration. If an endpoint serving stock clients
uses a worker that advertises just `SSH-2.0-SSHTroll` or
`SSH-2.0-sshesame`, replace it with the matching fixed build or select Debian's
stock `sshd-session`. Reconnect to apply the protection to an existing client
connection. [Debian compatibility CI and build artifacts](https://github.com/thinksyncs/nmap/actions/workflows/debian-openssh.yml)

## Watch the demo

The English walkthrough follows a request through the adapter, shows how to
start the packaged Mac demo, and compares the detector results (1 min 9 sec).

<details>
<summary>Play the captioned walkthrough here (silent)</summary>

![Animated English walkthrough of installation, HTTP forwarding and detector results](camouflage/media/basehttp-walkthrough.gif)

</details>

[Download the MP4 with English narration](https://github.com/thinksyncs/nmap/raw/0cb329f437f17e66bec60430e5763ab27c088446/camouflage/media/basehttp-walkthrough.mp4)

## Install on Linux

The bundle includes the HTTP adapter, Lua source, and an optional SSH/SFTP
service. Use Python 3.9+ for HTTP, or Python 3.10+ with `venv` for SSH.
On Debian or Ubuntu, install the build tools and utilities once:

```sh
sudo apt install build-essential unzip curl python3 python3-venv
```

Run the following in a download directory as your regular user. Pick a new
installation directory. The installer checks the ZIP checksum and builds Lua.

```sh
release=https://raw.githubusercontent.com/thinksyncs/nmap/codex/cloud-netbus-dev/camouflage/downloads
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

The Linux and Mac bundles include the product-only presentation. The
[implementation guide](camouflage/README.md) covers both presentations. The
[recorded experiment](review/codex-cloud/http-camouflage-20261122/README.md)
documents the earlier full-version control. For development, see the
[Cloud workflow](AGENTS.md) and [project roadmap](docs/honeypot-camouflage-roadmap.md).
The [recovered HTTP baseline](review/honeypot-signals-v0.1.0/README.md) preserves
the original experiment. The development branch name, `codex/cloud-netbus-dev`,
comes from earlier detector work.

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
