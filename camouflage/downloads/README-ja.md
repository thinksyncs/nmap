# Linux・macOS 用の HTTP / SSH デモ

## インストール

新しいディレクトリに、実行するユーザーの権限でインストールします。HTTP には
Python 3.9 以降、SSH も使う場合は Python 3.10 以降と venv が必要です。
Linux では Bash、make、GCC、標準 C ヘッダー、unzip を用意してください。macOS では
Xcode Command Line Tools を使用します。Debian / Ubuntu の依存パッケージの例です。

```sh
sudo apt install build-essential unzip curl python3 python3-venv
```

次の 2 ファイルを同じフォルダにダウンロードし、そのフォルダで実行します。
[install.sh](https://raw.githubusercontent.com/thinksyncs/nmap/codex/cloud-netbus-dev/camouflage/downloads/install.sh) · [basehttp-demo.zip](https://raw.githubusercontent.com/thinksyncs/nmap/codex/cloud-netbus-dev/camouflage/downloads/basehttp-demo.zip)
SSH を追加すると、インストーラが専用の仮想環境に Python パッケージをダウンロードします。

```sh
bash ./install.sh --with-ssh "$HOME/honeypot-demo"
cd "$HOME/honeypot-demo"
```

HTTP だけを使う場合は `--with-ssh` を省略してください。ZIP が手元にあれば
HTTP のインストールはオフラインでも実行できます。

## HTTP を確認する

1 つ目のターミナルでアプリを起動します。

```sh
cd ~/honeypot-demo
python3 camouflage/reference_app.py --port 18081 --presentation basehttp
```

2 つ目のターミナルでアダプターを起動します。

```sh
cd ~/honeypot-demo
python3 camouflage/adapter.py --listen-port 18080 --backend-port 18081 --mode dionaea-sip --lua "$PWD/liblua/lua"
```

3 つ目のターミナルで応答を確認します。

```sh
curl --noproxy '*' -i http://127.0.0.1:18080/health
```

成功すると `200 OK`、`Server: BaseHTTP`、本文 `ok` が返ります。
停止は各サーバーのターミナルで Ctrl+C を押します。

## SSH を確認する

インストール先 `~/honeypot-demo` から始めます。
次のコマンドを一度実行して、このデモのホスト鍵・クライアント鍵と転送用の作業ディレクトリを作ります。
既存の個人鍵を読み込む必要はありません。

```sh
.ssh-venv/bin/python -B - <<'PY'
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

SSH サービスを起動します。待ち受けは 127.0.0.1 に限定されます。

```sh
.ssh-venv/bin/python -B camouflage/ssh_service.py --port 2222 --mode active --host-key ssh-demo/host --authorized-key ssh-demo/client.pub --directory ssh-demo/files
```

別のターミナルで次を実行します。専用のホスト公開鍵を照合し、ユーザー demo で認証して
組み込みコマンド status を実行します。成功すると ready が表示されます。

```sh
cd ~/honeypot-demo
.ssh-venv/bin/python -B - <<'PY'
import asyncio
import asyncssh

async def check():
    host = asyncssh.read_public_key("ssh-demo/host.pub")
    client = asyncssh.read_private_key("ssh-demo/client")
    async with asyncssh.connect(
        "127.0.0.1", port=2222, username="demo", config=None,
        known_hosts=([host], [], []), client_keys=[client], client_certs=[],
        agent_path=None, x509_trusted_certs=None, x509_trusted_cert_paths=[],
        gss_auth=False, gss_kex=False, preferred_auth="publickey",
    ) as connection:
        result = await connection.run("status", check=True)
        print(result.stdout, end="")

asyncio.run(check())
PY
```

SSH セッションには status と exit、SFTP には sample.bin の転送機能があります。
停止はサービス側で Ctrl+C を押します。同じ鍵とポートで --mode normal に変更して再起動すると、
偽装を無効にした状態と比較できます。

同梱の回帰テストは、インストール先で次を実行します。

```sh
.ssh-venv/bin/python -B -m unittest camouflage.tests.test_ssh_service
```

参照実装のライセンスは `camouflage/LICENSE`、Lua は `liblua/lua.h` の末尾にあります。
