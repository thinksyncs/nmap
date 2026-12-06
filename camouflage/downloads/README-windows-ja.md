# Windows x64 用の HTTP・HTTPS・SSH・FTP デモ

デモは `127.0.0.1` で待ち受けます。Windows PowerShell 5.1 または PowerShell 7 と、x64 版の CPython 3.9 以降を用意してください。SSH には Python 3.10 以降が必要で、インストール時に PyPI から依存パッケージを取得します。Windows 用の Lua と Nginx は同梱されています。FTP デモには Cygwin ランタイムを使います。

## インストール

GitHub にサインインし、成功した **Windows demo** の実行から `basehttp-demo-windows-x64` をダウンロードします。外側の ZIP を展開して、`install.ps1` と `basehttp-demo-windows-x64.zip` を同じフォルダーに置きます。[Windows デモの実行一覧](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

そのフォルダーで PowerShell を開きます。上記のワークフローから取得したことを確認してから、インストーラーのブロックを解除してください。インストーラーは ZIP の SHA-256 を照合します。SSH の依存パッケージも入れるには `-WithSsh` を付けます。以下の例では既定の `%LOCALAPPDATA%\basehttp-demo` を使います。`-InstallDirectory` で別のフォルダーを指定した場合は、そのパスに読み替えてください。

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

HTTP アダプターをポート 18080 で起動したままにします。Windows 版 Nginx の実行先は、パス全体を ASCII 文字にしてください。デモのインストール先と HTTP・SSH の実行先には日本語を使えます。インストール先から次のコマンドを実行し、自分だけが使う書き込み可能な場所に HTTPS 用の新しいフォルダーを作成します。`C:\work` はその場所に読み替えてください。[Nginx 1.31.10](https://github.com/nginx/nginx/releases/tag/release-1.31.10)

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
$https = 'C:\work\basehttp-https'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\prepare-https.ps1 -Directory $https
```

HTTPS 用のフォルダーに TLS 証明書を `leaf.pem`、秘密鍵を `leaf-key.pem` として置きます。証明書はクライアントが信頼するものを使い、SAN に `127.0.0.1` を含めてください。同じ PowerShell で Nginx を起動します。

```powershell
Set-Location -LiteralPath $https
& .\nginx.exe -c nginx-windows.conf
```

`https://127.0.0.1:39443/health` を開き、`ok` と表示されれば成功です。終了するには、同じフォルダーで `& .\nginx.exe -c nginx-windows.conf -s quit` を実行します。Windows のワークフローでは、信頼済みの証明書による HTTPS 接続と、ホスト名が一致しない場合の拒否を確認します。[Windows デモの実行一覧](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)

## FTP

x86-64 版の Cygwin をインストールし、既定の Base パッケージに加えて `openssl` と `libcrypt2` を入れます。デモにはビルド済みの ProFTPD 1.3.9f が同梱されています。`--cygwin-root` には実際のインストール先を指定してください。[Cygwin のインストール](https://cygwin.com/install.html)

```powershell
Set-Location -LiteralPath "$env:LOCALAPPDATA\basehttp-demo"
py -3 -I -B .\ftp-demo\check.py --cygwin-root 'C:\cygwin64' --self-test
```

セルフテストは `127.0.0.1` の空いている高位ポートと一時的なログイン情報を使います。4 つの構成でログインと誤ったパスワードの拒否、64 KiB のパッシブ転送によるアップロードとダウンロードを確認します。終了時にサーバーを停止し、一時ファイルを片付けます。[Windows デモの実行一覧](https://github.com/thinksyncs/nmap/actions/workflows/windows-demo.yml)
