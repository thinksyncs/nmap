# Linux・macOS 用の HTTP / SSH デモ

Windows x64 では PowerShell 版を使えます。[Windows での手順](README-windows-ja.md)

自分の PC の `127.0.0.1` で、ハニーポットの特徴を再現しながら、HTTP アプリや SSH のログインが動く様子を試せます。すでに運用している Debian の OpenSSH に導入する場合は、対応バージョンとクライアントの登録手順を確認してください。[既存の OpenSSH 向けガイド](../native/managed-openssh/README-ja.md)

## インストール

HTTP には Python 3.9 以降、SSH も試すには Python 3.10 以降と `venv` が必要です。macOS では Xcode Command Line Tools を使います。Linux では Bash、make、GCC、標準 C ヘッダー、unzip、curl を使います。Debian / Ubuntu では次のコマンドで準備できます。

```sh
sudo apt install build-essential unzip curl python3 python3-venv
```

一般ユーザーで次を実行すると、`~/honeypot-demo` にインストールされます。未使用のディレクトリを選び、別の場所に入れる場合は以降のコマンドもそのパスに読み替えてください。インストーラーは同じフォルダーの ZIP を照合し、Lua をビルドします。[install.sh](https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads/install.sh) · [basehttp-demo.zip](https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads/basehttp-demo.zip)

```sh
release=https://raw.githubusercontent.com/thinksyncs/nmap/master/camouflage/downloads
mkdir -p "$HOME/Downloads/honeypot-demo" &&
  cd "$HOME/Downloads/honeypot-demo" &&
  curl -fLO "$release/install.sh" &&
  curl -fLO "$release/basehttp-demo.zip" &&
  bash ./install.sh --with-ssh "$HOME/honeypot-demo"
```

`--with-ssh` はデモ専用の仮想環境に AsyncSSH をダウンロードします。HTTP だけを試す場合はこのオプションを外してください。2ファイルが手元にあれば、HTTP 版のインストールはオフラインで実行できます。

## HTTP を確認する

**ターミナル1**で HTTP アプリを起動します。

```sh
cd "$HOME/honeypot-demo" &&
  python3 camouflage/reference_app.py --port 18081 --presentation basehttp
```

**ターミナル2**で、アプリの手前にアダプターを起動します。

```sh
cd "$HOME/honeypot-demo" &&
  python3 camouflage/adapter.py --listen-port 18080 --backend-port 18081 \
    --mode dionaea-sip --lua "$PWD/liblua/lua"
```

**ターミナル3**からアダプター経由でアクセスします。`200 OK`、ヘッダー `Server: BaseHTTP`、本文 `ok` が返れば、通常のリクエストがアプリに届いています。終了するときはターミナル1と2で Ctrl+C を押します。[HTTP の検出結果と比較手順](../README.md)

```sh
curl --noproxy '*' -i http://127.0.0.1:18080/health
```

## SSH を確認する

`--with-ssh` を選んだら、まず SSH のコマンド処理と SFTP のファイル操作を確認できます。最後に `OK` と表示されます。

```sh
cd "$HOME/honeypot-demo" &&
  .ssh-venv/bin/python -B -m unittest camouflage.tests.test_ssh_service
```

<details>
<summary>SSH サービスを起動し、専用鍵でログインする手順</summary>

次のコマンドを**初回だけ**実行します。ホスト鍵、ログイン用の鍵、SFTP 用のディレクトリをすべてデモ内の `ssh-demo/` に作ります。

```sh
cd "$HOME/honeypot-demo" && .ssh-venv/bin/python -B - <<'PY'
import os
from pathlib import Path
import asyncssh

os.umask(0o077)
root = Path("ssh-demo")
root.mkdir()
(root / "files").mkdir()
for name in ("host", "client"):
    key = asyncssh.generate_private_key("ssh-ed25519")
    key.write_private_key(root / name)
    key.write_public_key(root / (name + ".pub"))
PY
```

同じターミナルで SSH サービスを起動します。`active` では接続時に `SSHTroll` と名乗ります。

```sh
.ssh-venv/bin/python -B camouflage/ssh_service.py --port 2222 --mode active \
  --host-key ssh-demo/host --authorized-key ssh-demo/client.pub --directory ssh-demo/files
```

別のターミナルで接続します。デモのホスト公開鍵を照合し、専用鍵でユーザー `demo` としてログインします。`status` の応答が `ready` なら成功です。

```sh
cd "$HOME/honeypot-demo" && .ssh-venv/bin/python -B - <<'PY'
import asyncio
import asyncssh

async def check():
    host = asyncssh.read_public_key("ssh-demo/host.pub")
    key = asyncssh.read_private_key("ssh-demo/client")
    async with asyncssh.connect(
        "127.0.0.1", port=2222, username="demo", config=None,
        known_hosts=([host], [], []), client_keys=[key], client_certs=[],
        agent_path=None, x509_trusted_certs=None, x509_trusted_cert_paths=[],
        gss_auth=False, gss_kex=False, preferred_auth="publickey",
    ) as connection:
        result = await connection.run("status", check=True)
        print(result.stdout, end="")

asyncio.run(check())
PY
```

サービス側で Ctrl+C を押すと停止します。同じ鍵とポートで `--mode normal` に変えて起動すると、通常の識別名に戻ります。対話セッションは `status` と `exit`、SFTP は `sample.bin` 1ファイルの読み書きに対応しています。[SSH の検出結果と転送テスト](../SSH.md)

</details>

ライセンスは `camouflage/LICENSE` と `liblua/lua.h` の末尾にあります。
