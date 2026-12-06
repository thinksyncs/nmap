# HTTP and SSH demo for Windows x64

The demo listens on `127.0.0.1`. Use Windows PowerShell 5.1 or PowerShell 7 and install x64 CPython 3.9 or later. The SSH demo requires Python 3.10 or later and downloads its dependencies from PyPI. The package includes the native Lua executable and was tested on Windows Server 2022 x64.

## Install

Sign in to GitHub, open a successful **Windows demo** workflow run, and download the `basehttp-demo-windows-x64` artifact. Extract the outer archive so that `install.ps1` and `basehttp-demo-windows-x64.zip` are in the same folder. [Windows demo workflow](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

Open PowerShell in that folder. Unblock the downloaded installer after checking that it came from the workflow above. The installer checks the ZIP's SHA-256 and installs both demos into `%LOCALAPPDATA%\basehttp-demo`. Omit `-WithSsh` for HTTP alone. Use `-InstallDirectory` to choose a new folder.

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

Keep the HTTP adapter running on port 18080. Unpack the official Windows Nginx ZIP and copy the demo's `nginx-windows.conf` into the folder with `nginx.exe`. Add your TLS certificate as `leaf.pem` and its private key as `leaf-key.pem` in that folder. Use a certificate your client trusts with `127.0.0.1` in its subject alternative names. [Windows Nginx](https://github.com/nginx/nginx/releases/tag/release-1.31.10)

From the Nginx folder, run `./nginx.exe -c nginx-windows.conf` and open `https://127.0.0.1:39443/health`. The test verified that a trusted certificate works and that the client refuses a different hostname. Stop Nginx with `./nginx.exe -c nginx-windows.conf -s quit`. [Windows HTTPS test](https://github.com/thinksyncs/nmap/actions/runs/47664337450)

## FTP

For FTP, use the Debian package in a Debian 13 WSL 1 guest. The separate Cygwin workflow builds and tests upstream ProFTPD 1.3.9f on Windows. [Debian package instructions](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/camouflage/native/README.md) · [Cygwin FTP workflow](https://github.com/thinksyncs/nmap/actions/workflows/windows-ftp.yml)
