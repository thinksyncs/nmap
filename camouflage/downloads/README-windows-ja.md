# Windows x64 用の HTTP・SSH デモ

デモは `127.0.0.1` で待ち受けます。Windows PowerShell 5.1 または PowerShell 7 と、x64 版の CPython 3.9 以降を用意してください。SSH には Python 3.10 以降が必要で、インストール時に PyPI から依存パッケージを取得します。Windows 用の Lua は同梱しています。検証環境は Windows Server 2022 x64 です。

## インストール

GitHub にサインインし、成功した **Windows demo** の実行から `basehttp-demo-windows-x64` をダウンロードします。外側の ZIP を展開して、`install.ps1` と `basehttp-demo-windows-x64.zip` を同じフォルダーに置きます。[Windows デモの実行一覧](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

そのフォルダーで PowerShell を開きます。上記のワークフローから取得したことを確認してから、インストーラーのブロックを解除してください。インストーラーは ZIP の SHA-256 を照合し、両方のデモを `%LOCALAPPDATA%\basehttp-demo` に入れます。HTTP だけなら `-WithSsh` を省略してください。別の場所に入れるには `-InstallDirectory` で新しいフォルダーを指定します。

```powershell
Unblock-File -LiteralPath .\install.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\install.ps1 -WithSsh
```

## HTTP を確認する

1 つ目の PowerShell でアプリを起動します。Python の起動に `python.exe` を使う環境では、`py -3` を `python` に読み替えてください。

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
py -3 -B .\camouflage\reference_app.py --port 18081 --presentation basehttp
```

2 つ目の PowerShell でアダプターを起動します。

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
py -3 -B .\camouflage\adapter.py --listen-port 18080 --backend-port 18081 --lua .\liblua\lua.exe
```

ブラウザーで `http://127.0.0.1:18080/health` を開き、本文に `ok` が表示されれば成功です。終了するときは、両方の PowerShell で Ctrl+C を押します。

## SSH と SFTP を確認する

インストール先で付属テストを実行すると、SSH のコマンド処理と SFTP のサンプルファイルの読み書きを確認できます。

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
& .\.ssh-venv\Scripts\python.exe -B -m unittest camouflage.tests.test_ssh_service
```

SFTP を手動で試すときは、ローカル固定ドライブ上のユーザープロファイル内に専用フォルダーを用意してください。Windows のワークフローでは、専用鍵で SSH にログインし、SFTP 転送も確認します。[Windows デモの実行一覧](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

## Nginx で HTTPS を使う

HTTP アダプターをポート 18080 で起動したまま、公式の Windows 用 Nginx ZIP を展開します。デモに同梱した `nginx-windows.conf` を `nginx.exe` と同じフォルダーへコピーし、TLS 証明書を `leaf.pem`、秘密鍵を `leaf-key.pem` として置きます。証明書はクライアントが信頼するものを使い、SAN に `127.0.0.1` を含めてください。[Windows 版 Nginx](https://github.com/nginx/nginx/releases/tag/release-1.31.10)

Nginx のフォルダーで `./nginx.exe -c nginx-windows.conf` を実行し、`https://127.0.0.1:39443/health` を開きます。検証では、正しい証明書で接続でき、ホスト名の不一致は拒否されることを確認しました。終了は `./nginx.exe -c nginx-windows.conf -s quit` です。[Windows の HTTPS 検証](https://github.com/thinksyncs/nmap/actions/runs/47664337450)

## FTP

FTP を試す場合は、WSL 1 の Debian 13 で Debian パッケージを使います。Cygwin のワークフローでは、Windows 上で ProFTPD 1.3.9f をソースからビルドして動作を確認します。[Debian パッケージの手順](https://github.com/thinksyncs/nmap/blob/feat/native-service-package/camouflage/native/README.md) · [Cygwin の FTP 検証](https://github.com/thinksyncs/nmap/actions/workflows/windows-ftp.yml)
