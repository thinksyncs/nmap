# ProFTPD for the Windows FTP demo

This directory supplies ProFTPD 1.3.9f for Cygwin x86_64. `build.json` records the upstream commit, source and binary SHA-256 values, the exact FTP profiles, and the DLLs linked by the packaged executable. The upstream source archive and its GPLv2 license are included. `LICENSE.profiles` covers the profile files. Install Cygwin separately to supply its runtime and tools. [ProFTPD release](https://github.com/proftpd/proftpd/releases/tag/v1.3.9f) · [Cygwin installer](https://cygwin.com/install.html) · [Cygwin runtime license](https://cygwin.com/licensing.html)

## Rebuild from the included source

Use Windows CPython 3.9 or later and install the `gcc-core`, `make`, `libcrypt-devel` and `openssl` packages in Cygwin. Run PowerShell in this directory. Set `C:\cygwin64` to the location of your Cygwin installation and choose an unused destination.

```powershell
py -3 -I -B .\check.py --cygwin-root 'C:\cygwin64' --source-tarball '.\proftpd-1.3.9f-source.tar.gz' --build-payload '.\rebuilt-ftp'
```

`foreground.sh` builds the unmodified source with `./configure --prefix=<temporary>/install --localstatedir=<temporary>/state --disable-nls --disable-auth-pam` and `make -j4 proftpd.exe`. It uses GNU libtool to install the linked daemon to a temporary directory outside the source tree. If the generated installer leaves a launcher, the build selects the linked executable from `.libs`. The build checks the compiled version string and runs `proftpd.exe -v` from the installation directory before exporting it. The Cygwin toolchain and build location can affect the executable hash.

## Test the installed executable

Use Cygwin x86_64 with its base tools and the `openssl` and `libcrypt2` packages. The test copies `bin/proftpd.exe` into a private Cygwin work directory and verifies its SHA-256. It uses the included FTP profiles, opens a temporary IPv4 loopback listener, tests authentication and transfer both during and after reloading the configuration, and removes the temporary files when done.

```powershell
py -3 -I -B .\check.py --cygwin-root 'C:\cygwin64' --self-test
```
