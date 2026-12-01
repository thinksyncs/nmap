# Linux 版サービス偽装パッケージ

Debian 13 の `service-camouflage` は HTTP、SSH、FTP の実サービスに、それぞれ honeypot と同じ識別情報を持たせます。配布形式は amd64 用の `.deb` です。ビルド、実行、検証に Python は使いません。

| 接続先 | 構成 | アプリケーションを担当するもの |
| --- | --- | --- |
| HTTP | クライアント → HAProxy → 指定した HTTP バックエンド | 既存の Web アプリ。HAProxy は最初の SIP OPTIONS にだけ Lua の応答を返します。 |
| SSH | クライアント → 同梱の Dropbear | 起動した一般ユーザーの公開鍵認証、Unix シェル、コマンド実行、SFTP。識別文字列を鍵交換にも使用します。 |
| FTP | クライアント → 既存の ProFTPD | 現在のユーザー認証、ホーム、転送ポート、ファイル権限。設定で最初の 220 応答を変更します。 |

## インストール

リポジトリの `camouflage/downloads/service-camouflage_1.0.0_amd64.deb` をダウンロードし、保存先で実行します。

```sh
sudo apt install --no-remove ./service-camouflage_1.0.0_amd64.deb
```

APT が HAProxy、ProFTPD、OpenSSH の SFTP サブシステムなどの依存を解決します。`--no-remove` はインストールに既存パッケージの削除が必要な場合に停止します。このパッケージの設定は明示的に有効化します。依存先を新規インストールする場合のデーモン起動は、ディストリビューションのサービス管理設定に従います。

## HTTP

例ではバックエンドが `127.0.0.1:18081` で動いています。利用者が接続するリスナーとバックエンドには別々のソケットを指定します。

```sh
service-camouflage-http active 127.0.0.1:18080 127.0.0.1:18081
```

別の端末からアプリの実際のパスを開いてください。比較するには Ctrl+C で停止し、同じ引数で `active` を `normal` に替えて起動します。Web サーバーには HAProxy からの TCP 接続が届きます。接続元 IP を認可に使うアプリには個別の設計が必要です。対象は平文 HTTP です。暗号化された HTTPS の前段でそのまま適用することはできません。

## SSH

このリスナーからシェルを使わせる **対象の一般 Unix ユーザーとして** 実行します。クライアントで用意した公開鍵だけをサーバーに渡します。

```sh
service-camouflage-ssh init /path/to/client.pub
service-camouflage-ssh active 127.0.0.1:2222
```

`init` は専用ディレクトリ `~/.config/service-camouflage/` にホスト鍵と `authorized_keys` を作り、ホスト公開鍵と指紋を表示します。クライアントは接続時にこの指紋を照合します。同じリスナーで通常の識別に戻すには Ctrl+C の後、`service-camouflage-ssh normal 127.0.0.1:2222` を実行します。ホスト鍵は共通です。

OpenSSH の `sshd_config`、PAM、既存の 22 番のログインは独立しています。標準ポートで運用する場合は、対象ユーザーの認可、ホスト鍵、ポートの割り当てを決め、このリスナーをクライアントの接続先として明示的に配備してください。パッケージは既存の管理用 SSH 接続先を切り替えません。

### 同じ SSH 接続先を 22 番で提供する場合

systemd のソケットアクティベーションを使うと、systemd がポートを開き、接続済みソケットを一般ユーザーの Dropbear に渡します。鍵交換とシェルはそのユーザーの権限で動きます。例は次の場所にあります。

```sh
sudo cp /usr/share/doc/service-camouflage/examples/service-camouflage-ssh* /etc/systemd/system/
sudoedit /etc/systemd/system/service-camouflage-ssh@.service
sudoedit /etc/systemd/system/service-camouflage-ssh.socket
```

テンプレートの `User=example` を鍵を初期化した実ユーザー名に変更します。ソケットの `ListenStream=` を、そのホストが所有する IP アドレスと空いているポートに設定します。最初に空きポートでログインと SFTP を確認してください。同じ IP の 22 番を引き継ぐ場合は、別の管理接続を確保して既存リスナーの移行を済ませてから、ポートを 22 に変更します。

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now service-camouflage-ssh.socket
```

ソケットのアドレスやポートを変更した後は、`daemon-reload` に続けて `sudo systemctl restart service-camouflage-ssh.socket` を実行します。識別だけ通常に戻す場合は、テンプレートの `socket-active` を `socket-normal` に替えて `daemon-reload` を実行すると、以後の新規接続に反映されます。

SSH バイナリには Dropbear 2026.94 と識別文字列を選ぶ小さな変更を同梱しています。SSH 本体のセキュリティ更新時は、このパッケージも更新が必要です。SFTP はディストリビューションの `/usr/lib/openssh/sftp-server` を使用します。

## FTP

対象の ProFTPD サーバーまたは `<VirtualHost>` の設定に次の行を追加します。同じ範囲に既存の `ServerIdent` があれば、その設定を置き換えます。

```apache
Include /usr/share/service-camouflage/proftpd.conf
```

Debian の標準構成なら、構文を確認してから設定を再読み込みします。

```sh
sudo proftpd -t && sudo systemctl reload proftpd
```

同じ FTP ポートで `220 Welcome to the ftp service` が返ります。無効化するには追加した行を外し、元の設定を同じ手順で再読み込みします。平文 FTP の認証とパッシブ転送を検証しました。暗黙の FTPS の外側からは暗号化前の挨拶を観測できません。

## 検証した範囲

同じループバックの3ポートで、直接接続、偽装無効、有効、解除後の順に測定します。3サービスを同時に動かし、同じ Nmap と同じプローブデータベースで評価しました。

| サービス | 有効時の Nmap 製品名 | 各スキャンの前後で確認する機能 |
| --- | --- | --- |
| HTTP | `Dionaea Honeypot httpd` | 認証付き PUT/GET、401、HEAD、OPTIONS/CORS |
| SSH | `SSHTroll ssh honeypot` | ホスト鍵照合、未登録鍵の拒否、コマンド実行、64 KiB の SFTP 往復 |
| FTP | `Dionaea honeypot ftpd` | ログイン、誤ったパスワードの拒否、64 KiB のパッシブ転送と再読込 |

Nmap の製品名は検証したアプリケーションとスキャン条件での観測です。HTTP でバックエンドがバージョン付きの既知の識別情報を返すと、Nmap が SIP プローブへ進む前に別製品として確定する場合があります。攻撃者の行動や他の検出器の判定は測っていません。

## ソースからビルドする

リポジトリルートで実行します。ビルドに使う Dropbear のリリースアーカイブは SHA-256 を検証します。`DROPBEAR_TARBALL` に取得済みアーカイブの絶対パスを指定することもできます。

```sh
sudo apt install build-essential dpkg-dev libcrypt-dev patch bzip2 curl ca-certificates
sh camouflage/native/build-deb.sh ./dist
```

実通信の再検証には Node.js、OpenSSL、curl、C コンパイラ、libssh2 の開発ヘッダー、Nmap とこのブランチのプローブデータベースが必要です。インストール済みのパッケージに対して一般ユーザーとしてリポジトリルートで実行します。結果ディレクトリにはまだ存在しない名前を指定します。検証用の一時鍵と認証ファイルもそのディレクトリに作成されます。

```sh
PATH="$PATH:/usr/sbin" node camouflage/native/tests/verify.mjs \
  /usr "$HOME/service-camouflage-check" "$(command -v nmap)" "$PWD"
```

`summary.json` と各条件の Nmap XML が保存されます。検証プログラムの接続先は自身で起動したループバックのリスナーです。
