# HTTP, HTTPS, SSH and FTP demos for Windows x64

The demos listen on `127.0.0.1`. Use Windows PowerShell 5.1 or PowerShell 7 and x64 CPython 3.9 or later. The SSH demo requires Python 3.10 or later and downloads its dependencies from PyPI. The package includes native Lua and Nginx. The optional FTP demo uses the Cygwin runtime.

## Install

Sign in to GitHub, open a successful **Windows demo** workflow run, and download the `basehttp-demo-windows-x64` artifact. Extract the outer archive so that `install.ps1` and `basehttp-demo-windows-x64.zip` are in the same folder. [Windows demo workflow](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

Open PowerShell in that folder. Unblock the downloaded installer after checking that it came from the workflow above. The installer checks the ZIP's SHA-256. Use `-WithSsh` to install the SSH dependencies. The examples use the default `%LOCALAPPDATA%\basehttp-demo` folder. If you choose another folder with `-InstallDirectory`, use its path in the commands below.

```powershell
Unblock-File -LiteralPath .\install.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\install.ps1 -WithSsh
```

## Check HTTP

In the first PowerShell window, start the app. If your Python installer provides `python.exe`, you can use `python` in place of `py -3`.

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
py -3 -B .\camouflage\reference_app.py --port 18081 --presentation basehttp
```

In a second window, start the adapter.

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
py -3 -B .\camouflage\adapter.py --listen-port 18080 --backend-port 18081 --lua .\liblua\lua.exe
```

Open `http://127.0.0.1:18080/health` in your browser. Expect the body `ok`. Stop both processes with Ctrl+C.

## Check SSH and SFTP

From the installation folder, run the bundled tests for the SSH commands and the SFTP sample file.

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
& .\.ssh-venv\Scripts\python.exe -B -m unittest camouflage.tests.test_ssh_service
```

For your own SFTP test, keep the sample directory on a fixed local drive in your user profile. The Windows workflow uses dedicated test keys to verify a real SSH login and SFTP transfer. [Windows demo workflow](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

## Use HTTPS with Nginx

Keep the HTTP adapter running on port 18080. Windows Nginx needs a path made of ASCII characters. The demo, HTTP adapter and SSH service support Unicode installation paths. From the demo folder, prepare a new HTTPS directory under a private location you can write to. Replace `C:\work` with that location. [Nginx 1.31.10](https://github.com/nginx/nginx/releases/tag/release-1.31.10)

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
$https = 'C:\work\basehttp-https'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\prepare-https.ps1 -Directory $https
```

Save your TLS certificate as `leaf.pem` and its private key as `leaf-key.pem` in that HTTPS directory. Use a certificate your client trusts with `127.0.0.1` in its subject alternative names. Start Nginx in the same PowerShell window.

```powershell
Set-Location -LiteralPath $https
& .\nginx.exe -c nginx-windows.conf
```

Open `https://127.0.0.1:39443/health` and look for `ok`. To stop Nginx, run `& .\nginx.exe -c nginx-windows.conf -s quit` from the same directory. The Windows workflow checks HTTPS with a trusted certificate and verifies that a hostname mismatch is rejected. [Windows demo workflow](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

## FTP

Install x86-64 Cygwin with its default Base packages, plus `openssl` and `libcrypt2`. The demo includes a prebuilt ProFTPD 1.3.9f executable. Use your actual Cygwin installation folder as `--cygwin-root`. [Cygwin installation](https://cygwin.com/install.html)

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
py -3 -I -B .\ftp-demo\check.py --cygwin-root 'C:\cygwin64' --self-test
```

The test uses an available high port on `127.0.0.1` and temporary credentials. It checks login, password rejection, and a 64 KiB passive upload and download across four configurations. It stops the server and cleans up at the end. [Windows demo workflow](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)
