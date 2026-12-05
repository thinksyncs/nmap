# Honeypot camouflage for HTTP, SSH and FTP

> **Managed OpenSSH 1.0.0 for Debian 13 amd64.** The optional client and server packages give a dedicated OpenSSH listener the SSHTroll identity while it serves SSH and SFTP. Enroll the clients first so they request OpenSSH's additional-session restriction. [Install and roll back (English)](camouflage/native/managed-openssh/README.md) · [導入と復元（日本語）](camouflage/native/managed-openssh/README-ja.md) · [Debian packages, checksums and measurements](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0)

The native Linux package lets HTTP, SSH and FTP services present themselves
as honeypots while serving clients. HAProxy forwards HTTP to your application.
Existing OpenSSH servers can add a comment to their greeting, and the package
also provides a separate Dropbear endpoint for commands and SFTP. A ProFTPD
configuration changes the FTP greeting. The package includes optional origin
settings for existing WEBrick and lighttpd sites. Its runtime has no Python,
JavaScript or Rust dependency. [Supported signals and limits](camouflage/native/README.md) ·
[OpenSSH profile labels and migration](#profile-labels-in-openssh).

## Install the native Linux package

Download the Debian 13 amd64 package and run this in the download directory.

```sh
sudo apt install --no-remove ./service-camouflage_1.6.0_amd64.deb
```

Enable each profile on the intended listener. [Download the Debian package](camouflage/downloads/service-camouflage_1.6.0_amd64.deb) · [構成・設定・検証手順（日本語）](camouflage/native/README.md).

## Switch profiles on running HTTP and FTP services

**HTTP.** Version 1.6.0 includes a user systemd unit for an HAProxy relay.
This example sets up a new instance called `site` and assumes your application
already serves `127.0.0.1:18081`. Both ports are unprivileged.

```sh
instance="$HOME/.config/service-camouflage/http/site"
mkdir -p -m 700 -- "$instance"
(set -C; printf '%s\n' HTTP_LISTEN=127.0.0.1:18080 HTTP_BACKEND=127.0.0.1:18081 > "$instance/endpoints")
service-camouflage-http-profile normal "$instance"
systemctl --user daemon-reload
systemctl --user start service-camouflage-http@site
```

Selecting a profile records it on disk. Check the running process separately,
then reload the relay and verify the application through its public port.

```sh
service-camouflage-http-profile active "$instance"
service-camouflage-http-profile status "$instance"
systemctl --user reload service-camouflage-http@site
service-camouflage-http-profile status "$instance"
curl --noproxy '*' -sSI http://127.0.0.1:18080/health
```

`selected` is the requested profile and `loaded` is the one reported by the
running relay. During reload it can briefly show the previous profile or
`unavailable` while the worker cannot be queried. Check again until
`loaded` matches `selected`.
Use an application path that supports HEAD. With `active`, an
ordinary HTTP request reaches your backend. Changes to WEBrick, lighttpd or
the site's `robots.txt` each have their own activation and removal steps.
To restore ordinary forwarding, select `normal` and reload again. Stop the
instance with `systemctl --user stop service-camouflage-http@site` when you
want to close this listener.

**FTP.** On a ProFTPD site that already includes the managed presentation
file ahead of its own `ServerIdent`, select the profile, check the on-disk
state and reload the validated configuration.

```sh
ftp_dir=/etc/proftpd/shop-presentation
sudo service-camouflage-ftp nepenthes "$ftp_dir"
sudo service-camouflage-ftp status "$ftp_dir"
sudo proftpd -t && sudo systemctl reload proftpd
```

Open a new FTP connection to the intended virtual host to read its `220`
greeting. To restore the site's greeting, select `normal` and repeat the
validation and reload. [HTTP setup](camouflage/native/README.md#http-operations) · [FTP setup](camouflage/native/README.md#ftp-operations) · [1.6.0 operational checks](camouflage/downloads/service-camouflage_1.6.0_operations.zip).

In the 1.6.0 release tests, an authenticated HTTP upload completed on its
original connection after the new worker took over. An FTP client kept its
authenticated control connection across three ProFTPD reloads and read back
each newly uploaded file. Stock Nmap 7.992SVN observed the following on new
connections to the same port for each service.

| Existing service | Normal | Active configuration | Restored |
| --- | --- | --- | --- |
| lighttpd 1.4.79 | lighttpd | Dionaea Honeypot httpd with the lighttpd origin profile and active relay together | lighttpd |
| ProFTPD 1.3.8c | ProFTPD | Dionaea honeypot ftpd with `active`, Nepenthes HoneyTrap fake vulnerable ftpd with `nepenthes` | ProFTPD |
| Debian OpenSSH | OpenSSH | OpenSSH with `honeypot` appended to the version text | OpenSSH |

With the stock lighttpd origin, Nmap still identified lighttpd through the
`active` relay. The `honeyd` relay produced the Honeyd HTTP header and Nmap
reported HAProxy.
The measurements ZIP contains the XML and the client observations for each
transition, including selections made before a reload.

## Add a comment to an existing OpenSSH server

Version 1.5.0 can add `honeypot` to the end of the identification sent by
stock `sshd` before login. Clients still see the OpenSSH product and version.
The same daemon handles host keys, authentication, PAM and subsystems such as
SFTP according to the site's existing configuration.

On Debian, use the active server's config file and the directory selected by
its global `Include /etc/ssh/sshd_config.d/*.conf`. `VersionAddendum` applies
to all new connections to that daemon. OpenSSH uses its first configured
value, so an earlier setting can take precedence. The helper reports the
on-disk configuration. The last command reloads the running Debian service
only after the configuration passes validation.

```sh
config=/etc/ssh/sshd_config
dropins=/etc/ssh/sshd_config.d
sudo service-camouflage-sshd status "$config" "$dropins"
sudo service-camouflage-sshd enable "$config" "$dropins" &&
  sudo /usr/sbin/sshd -t -f "$config" &&
  sudo systemctl reload ssh.service
sudo service-camouflage-sshd status "$config" "$dropins"
```

To restore the site's previous greeting, remove the managed setting and reload.

```sh
sudo service-camouflage-sshd disable "$config" "$dropins" &&
  sudo /usr/sbin/sshd -t -f "$config" &&
  sudo systemctl reload ssh.service
```

On Debian 13, the stock `ssh` and `sftp` clients kept the same pinned host
key and client configuration before, during and after activation. Each
phase completed a command and a 64 KiB SFTP round trip. An authenticated
channel opened before the first reload still ran a command after the second.

Stock Nmap recorded `OpenSSH` as the product in all four measurements.
Only its version text gained `honeypot` during activation. Recog 3.1.38
returned no product for any of the four captured greetings.

For a separate SSH endpoint with its own host key, the packaged Dropbear
service still offers `active` (SSHTroll) and `mockssh`. The earlier Nmap
result `SSHTroll ssh honeypot` was measured on that Dropbear endpoint.
[SSH setup](camouflage/native/README.md#openssh-addendum) · [1.5.0 OpenSSH measurements](camouflage/downloads/service-camouflage_1.5.0_ssh-measurements.zip).

### Profile labels in OpenSSH

The optional Debian 13 session programs keep the real OpenSSH software
name and append a fixed label to the identification comment. For example,
`sshd-session-sshtroll` sends `SSH-2.0-OpenSSH_10.0p2 Debian-7+deb13u4 SSHTroll`
with the test configuration. `sshd-session-sshesame` appends `sshesame` in the
same position. The label follows the configured distribution suffix and any
`VersionAddendum`. If the label would push the line past 255 bytes including
CRLF, the worker sends the original identification unchanged. Every client
of that listener receives the same identification.

OpenSSH clients use the software name to recognize servers that support
`no-more-sessions@openssh.com`. With connection sharing disabled, that
request tells the server to refuse further session channels on the connection.
It also applies to `ssh -N` with sharing disabled. An explicitly enabled
multiplexing master can still serve later sessions.

**If you installed an earlier session program**, rebuild it and point
`SshdSessionPath` at the corrected executable, or return to Debian's
`/usr/lib/openssh/sshd-session`. The two custom filenames are the same as
before. Validate the configuration and reload or restart the intended
listener under your site's operating procedure. A fresh connection must
show the OpenSSH software name. Existing connections keep the identification
and behavior negotiated at their start. Reconnect them to use the correction.
[Build and migration guide (日本語)](camouflage/native/openssh-session-profiles.md).

**The current secure profiles fall short of the SSH honeypot detection goal.**
Release requires a working OpenSSH session and two positive results for the
same worker in the same active configuration. Stock Nmap must report an SSH
honeypot product before login, and SSHamble must classify the authenticated
shell as `session_known_honeypots`. An Nmap product of `OpenSSH` fails that
criterion even if host-key verification, SSH, SFTP and session controls
all pass. The Debian login notice can trigger SSHamble on its own.

The pinned Nmap database has no applicable SSH honeypot match for the
uniform, standards-compliant OpenSSH identification. Its ordinary OpenSSH
rule on line 3609 precedes the overlapping Kojoney rule on line 3669. The
other two rules require a Twisted or SSHTroll software name. [OpenSSH rule](https://github.com/nmap/nmap/blob/e8f62f2d0d392eec60c107dd46a5a37691560512/nmap-service-probes#L3609) · [Kojoney rules](https://github.com/nmap/nmap/blob/e8f62f2d0d392eec60c107dd46a5a37691560512/nmap-service-probes#L3668-L3669) · [SSHTroll rule](https://github.com/nmap/nmap/blob/e8f62f2d0d392eec60c107dd46a5a37691560512/nmap-service-probes#L3731).

The Debian 13 security-update workflow is scheduled for 04:23 UTC daily
when present on the default branch. It builds the session programs from
Debian's signed amd64 package candidate and checks host-key verification,
SSH and SFTP on loopback. Its seven detector conditions cover stock
baseline, stock with the login notice, stock after restoration, and each
worker with the notice off and on. A change to `kex.c` requires source
review. A run that misses the detection criterion retains its evidence
and produces no candidate artifact. [Workflow](.github/workflows/debian-openssh.yml) · [Run the check and find artifacts (日本語)](camouflage/native/openssh-session-profiles.md#openssh-upgrade-ci).

<a id="changing-the-software-name-in-openssh"></a>
<a id="when-two-observers-classify-the-same-openssh-service-as-a-honeypot"></a>

### Historical results with bare software names

The 3 December archives record an earlier Debian 13 experiment in which
`sshd-session` replaced the OpenSSH software name. These false-positive
observations apply to those old programs. The measured server, host key
and authentication service were OpenSSH throughout.

| Old software name | Nmap 7.992SVN | honeydet 1.7.0 greeting rules | Recog 3.1.38 |
| --- | --- | --- | --- |
| OpenSSH, including both restorations | OpenSSH | Negative | No match |
| SSHTroll | SSHTroll ssh honeypot | Negative | No match |
| sshesame | SSH, no product name | sshesame-default-version, high confidence | No match |

A second historical test combined the bare SSHTroll name and Debian's
unmodified login notice. Nmap identified SSHTroll before login. SSHamble
0.5.1 classified the captured shell as `session_known_honeypots` after login.
The notice alone produced the same SSHamble category on stock OpenSSH.
The original records include separate name-only, notice-only and restored
controls. [Archived profile measurements](camouflage/downloads/openssh-session-profiles_2026-12-03.zip) · [Archived five-condition comparison](camouflage/downloads/openssh-dual-observer_2026-12-03.zip) · [SSHamble's classification](https://github.com/runZeroInc/sshamble/blob/a5837285252b7718b947025bf48e8f83aacb7b33/cmd/cmd_analyze.go#L273-L295).

### What do detectors see with stock OpenSSH settings?

We tested seven configurations on the same Debian OpenSSH 10.0p2 listener
with its existing host key. Nmap, honeydet and Recog returned no honeypot
classification in that test.
The seven measurements include the default configuration again after restoration.
`DebianBanner` controls the distribution suffix and `VersionAddendum`
appends a comment. All seven greetings started with `SSH-2.0-OpenSSH_10.0p2`.

| OpenSSH configuration | Conditions | Nmap 7.992SVN | honeydet 1.7.0 | Recog 3.1.38 |
| --- | ---: | --- | --- | --- |
| Debian suffix, default greeting (initial and restored) | 2 | OpenSSH | Negative | No match |
| Debian suffix and `honeypot` comment, with and without an authentication notice | 2 | OpenSSH, with the comment in the version field | Negative | No match |
| Debian suffix hidden | 1 | OpenSSH | Negative | OpenSSH 10.0p2 |
| Debian suffix hidden and `honeypot` comment, with and without an authentication notice | 2 | SSH, no product name | Negative | No match |

Nmap ran ordinary service detection. honeydet evaluated 17 upstream rules
that read the server greeting, using one captured greeting per condition.
Recog classified the software field from each actual greeting. OpenSSH sends
its authentication notice after key exchange, so a greeting-only reader
never receives it.

In a separate three-phase test, we sent a plain notice before the SSH
identification line. Public-key login, command execution and SFTP still
worked. Nmap returned `unknown` while the notice was present and `OpenSSH`
after restoration. Both honeydet greeting rules used in that test were
negative and Recog found no match.

As a positive control, we ran the released sshesame v0.0.39 honeypot with its
default identification. honeydet recognized sshesame with high confidence.
Nmap identified SSH without a product name, and Recog found no match.
[Download the comparison, original detector outputs and checksums](camouflage/downloads/openssh-detector-comparison_2026-12-03.zip).

We also measured the algorithms offered during key exchange on the same
OpenSSH port before enabling the comment, while it was active, and after
restoration. All three connections produced the same server HASSH fingerprint.
The fixed catalog returned `Unknown` in each case. The genuine sshesame
control produced a different fingerprint with four candidate banners in
the catalog. None named sshesame.

Ten additional honeydet rules inspect the server's key exchange response.
They read valid responses in all three OpenSSH phases and returned a
negative result each time. Those rules also returned a negative result for
sshesame. Its positive result above came from a separate greeting rule.

The offline comparison from Nmap PR #3577 reported `no matching active
profile` for all five OpenSSH configuration changes above. It reported
`inconclusive` for the separate pre-identification notice. The same script
recognized the previously measured Dropbear profile because Nmap had
already identified that service as `SSHTroll ssh honeypot`.
[Handshake measurements and PR comparison outputs](camouflage/downloads/openssh-handshake-comparison_2026-12-03.zip)
· [PR #3577 comparison logic](https://github.com/thinksyncs/nmap/blob/dbdadeaf27f38cc21c30eef1494da21631118adf/scripts/service-camouflage-check.nse#L214-L234).

## Present an existing HTTP application as Honeyd

In 1.4.0, the web server can generate its own responses with the public name
`HoneydHTTP/0.1 Python/2.4.6`. Choose the setting for the application you
already run.

- **WEBrick** — Start the intended application process with `ruby -r/usr/share/service-camouflage/origins/webrick-honeyd.rb ./app.rb`, using your actual entry point. The preload sets a process-wide default for new WEBrick servers, including their `Server` header and generated 404 footer. Explicit server options and application response headers take precedence.
- **lighttpd** — Add `include "/usr/share/service-camouflage/origins/lighttpd-honeyd.conf"` after the site's existing `server.tag` in the configuration scope you want to change. On Debian, check and reload with `sudo lighttpd -tt -f /etc/lighttpd/lighttpd.conf && sudo systemctl reload lighttpd`. CGI can use `SERVER_SOFTWARE` to set the same name in a `103 Early Hints` response. A literal `Server` value in an application's interim response is controlled by that application.

With the origin serving `127.0.0.1:18081`, start the public relay in
`active` mode. It passes ordinary HTTP to the origin and answers the
Dionaea SIP probe on the same port.

```sh
service-camouflage-http active 127.0.0.1:18080 127.0.0.1:18081
```

The release tests kept each application's public port fixed while changing the
origin setting and relay mode. On lighttpd, all three tools observed the same
site. Each used a different input.

| Measurement | Normal | Active | Restored |
| --- | --- | --- | --- |
| Nmap 7.992SVN service detection, WEBrick site | WEBrick httpd 1.9.1 | Dionaea Honeypot httpd | WEBrick httpd 1.9.1 |
| Nmap 7.992SVN service detection, lighttpd site | lighttpd 1.4.79 | Dionaea Honeypot httpd | lighttpd 1.4.79 |
| honeydet 1.7.0, `GET /robots.txt` on lighttpd | Negative | Positive with the optional Express Honeypot file | Negative |
| Recog 3.1.38, lighttpd `Server` field | lighttpd 1.4.79 | No product match | lighttpd 1.4.79 |

Two additional WEBrick runs isolated the settings. With only the origin
name changed, Nmap reported an open port with no product. With only the
active relay, it still identified WEBrick. The combination yielded the
Dionaea classification on this application.

In the lighttpd test, the CGI used its supplied `SERVER_SOFTWARE` value in
both the interim `103 Early Hints` and final `200`. Both carried the Honeyd
name when active. An application that writes its own literal header still
controls that value. Authenticated writes and reads succeeded in every phase.

To restore service, restart WEBrick
with its original command or remove the lighttpd include and reload. Stop the
public relay with Ctrl+C and restart it on the same addresses in `normal` mode.
[Origin setup and tests](camouflage/native/README.md#origin-http) · [1.4.0 HTTP measurements](camouflage/downloads/service-camouflage_1.4.0_http-measurements.zip).

### Set the final response header at the proxy

Version 1.3.0 introduced `honeyd` mode. With your HTTP application already running
on `127.0.0.1:18081`, start the HAProxy listener in one terminal.

```sh
service-camouflage-http honeyd 127.0.0.1:18080 127.0.0.1:18081
```

In a second terminal, request an existing application path through the frontend.
For an application with a `/health` endpoint, run the following.

```sh
curl --noproxy '*' -sSI http://127.0.0.1:18080/health
```

The final HTTP response carries `Server: HoneydHTTP/0.1 Python/2.4.6`.
An interim `103 Early Hints` response retains any `Server` header supplied by the application.
HAProxy sets that historical identification. Your backend handles application
requests and authentication. To restore its own headers, stop the listener
with Ctrl+C, then restart it on the same port.

```sh
service-camouflage-http normal 127.0.0.1:18080 127.0.0.1:18081
```

Both `active` and `honeyd` answer the existing Dionaea SIP probe.
`active` forwards ordinary HTTP bytes directly to the backend.
The loopback test checks both the final HTTP header and application behavior
through activation and restoration. [Run the HTTP checks](camouflage/native/README.md#honeyd-check).

On a WEBrick 1.9.1 site, the home page, the site's own robots.txt and a 404
all carried the Honeyd header while this profile was enabled. Each page kept
its original status and body, including WEBrick's signature in the default
404 page footer. Stock Recog 3.1.38 reported WEBrick before activation and
after restoration, and no product match for the Honeyd header. In a separate
ordinary service scan against the C test application, Nmap 7.992SVN identified
the `honeyd` listener as `HAProxy http proxy`.
[1.3.0 HTTP responses and detector results](camouflage/downloads/service-camouflage_1.3.0_http-measurements.zip).

## Earlier package measurements

On the same three loopback ports, Nmap reported `Dionaea Honeypot httpd`
for HTTP, `SSHTroll ssh honeypot` for Dropbear and `Dionaea honeypot ftpd`
for FTP with all three profiles active.
Authenticated HTTP reads and writes, SSH commands and SFTP, and FTP transfers
passed before and after each scan. The included `service-camouflage-check.nse`
compares those three presentations with an earlier scan of the same local ports.
It can also read the normal, active and restored XML reports together to verify
that each original identity returned. [Run the comparison](camouflage/native/README.md#3サービスの判定を読む).

To compare two package versions, run the same four-phase test several times for
each version. The runner records application checks and detector counts for each
round, including failed rounds. [Repeat the experiment](camouflage/native/README.md#修正前後を繰り返し比較する).

FTP also has a `nepenthes` profile. Rapid7 Recog 3.1.38 identified its FTP
greeting message as **Nepenthes honeypot** while ProFTPD continued to accept
logins and file transfers. The `active` profile still selects Dionaea.
[Select the FTP profile and reproduce the independent measurement](camouflage/native/README.md#rapid7-recog-での製品判定).

Version 1.2.0 added an optional Express Honeypot `robots.txt` for a site's
document root and a `mockssh` identity for the authenticated SSH endpoint.
In two loopback runs, honeydet 1.7.0 reported `IsHoneypot: true` only while
each option was enabled, using its published rule for that file or greeting.
We supplied the HTTP `Server` header value and the SSH identification to stock Rapid7 Recog.
Across both runs, its full set of matches contained only WEBrick for HTTP and
no entry for the active MockSSH greeting. [Recog inputs, results and offline replay](camouflage/native/README.md#recog-replay).

After removing the HTTP file, check the public URL for a cached copy. [Settings](camouflage/native/README.md#http-ssh-independent-results) · [Download the 1.2.0 measurements](camouflage/downloads/service-camouflage_1.2.0_measurements.zip).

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

The [earlier reference implementation](camouflage/README.md) and
[SSH example](camouflage/SSH.md) remain available in the repository. The
[Mac demo files](camouflage/macos/) and the
[recovered HTTP baseline](review/honeypot-signals-v0.1.0/README.md) document
their original workflows. The [project roadmap](docs/honeypot-camouflage-roadmap.md)
records the measured results and open work.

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
