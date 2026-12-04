# Linux 版サービス偽装パッケージ

Debian 13 の `service-camouflage` は HTTP、SSH、FTP の実サービスに、それぞれ honeypot と同じ識別情報を持たせます。配布形式は amd64 用の `.deb` です。ビルド、実行、検証に Python、JavaScript、Rust は使いません。

1.6.0 では、HTTP 中継と FTP の設定をサイトごとに選択し、稼働中のサービスに反映できます。HTTP には WEBrick・lighttpd 向けの Honeyd 設定、FTP には Dionaea・Nepenthes の挨拶があります。SSH は既存 OpenSSH の識別行にコメントを設定する方法と、別の Dropbear サービスを起動する方法から選べます。

| 接続先 | 構成 | アプリケーションを担当するもの |
| --- | --- | --- |
| HTTP | クライアント → HAProxy → 指定した HTTP バックエンド | 認証、コンテンツ、読み書きは既存の Web アプリが担当します。製品名は WEBrick・lighttpd の設定で変更でき、HAProxy で最終応答ヘッダーを変更する方法もあります。 |
| SSH（OpenSSH） | クライアント → 運用中の `sshd` | 既存のホスト鍵、ユーザー認証、PAM、シェル、SFTP を使います。接続時の識別行にコメントを設定します。 |
| SSH（Dropbear） | クライアント → 同梱の Dropbear | 専用のホスト鍵と公開鍵認証を使い、起動した一般ユーザーのシェル、コマンド実行、SFTP を提供します。 |
| FTP | クライアント → 既存の ProFTPD | 現在のユーザー認証、ホーム、転送ポート、ファイル権限。設定で最初の 220 応答を変更します。 |

## インストール

Debian 13 amd64 用のパッケージをダウンロードし、保存先で実行します。[1.6.0 の Debian パッケージ](../downloads/service-camouflage_1.6.0_amd64.deb)

```sh
sudo apt install --no-remove ./service-camouflage_1.6.0_amd64.deb
```

APT が HAProxy、ProFTPD、OpenSSH の SFTP サブシステムなどの依存を解決します。`--no-remove` はインストールに既存パッケージの削除が必要な場合に停止します。このパッケージの設定は明示的に有効化します。依存先を新規インストールする場合のデーモン起動は、ディストリビューションのサービス管理設定に従います。

実行時の直接依存は `libc6`（同梱の Dropbear が使用）、`haproxy`（HTTP プロキシ、TCP 中継と Lua）、`proftpd-core`（FTP サーバー）、`openssh-sftp-server`（SSH の SFTP サブシステム）です。公開鍵認証のみをビルド時に有効化し、不要になった `libcrypt1` へのバイナリ依存を除きました。Node.js、Rust、Python は `.deb` の依存にありません。

## HTTP

平文 HTTP の中継には次の3つのモードがあります。固定モードで直接起動する書式は `service-camouflage-http MODE LISTEN BACKEND` です。

| モード | 利用者がそのポートに接続すると |
| --- | --- |
| `normal` | バックエンドまで TCP で中継し、アプリ自身の応答を返します。 |
| `active` | 通常の HTTP は TCP でそのまま中継します。接続先頭の対応する SIP OPTIONS にだけ Dionaea 形式で応答します。 |
| `honeyd` | HAProxy が HTTP を解釈し、アプリの最終応答の `Server` を `HoneydHTTP/0.1 Python/2.4.6` に設定します。対応する SIP OPTIONS には `active` と同じ応答を返します。 |

<a id="http-operations"></a>

### 稼働中の HTTP 中継を切り替える（1.6.0）

次の例では既存のアプリが `127.0.0.1:18081` で稼働しています。一般ユーザーの systemd に `site` という中継を作り、同じホストの `127.0.0.1:18080` で受け付けます。新しいインスタンス用のディレクトリで実行してください。

```sh
instance="$HOME/.config/service-camouflage/http/site"
mkdir -p -m 700 -- "$instance"
(set -C; printf '%s\n' HTTP_LISTEN=127.0.0.1:18080 HTTP_BACKEND=127.0.0.1:18081 > "$instance/endpoints")
service-camouflage-http-profile normal "$instance"
systemctl --user daemon-reload
systemctl --user start service-camouflage-http@site
```

モードを選ぶと、まずディスクに保存されます。`status` の `selected` は保存したモード、`loaded` は稼働中の中継が読み込んだモードです。`selected=unset` は未設定、`loaded=unavailable` は稼働中のワーカーから値を取得できなかったことを表します。`socket` はインスタンス内の `status.sock` の状態です。この UNIX ソケットは所有者だけがアクセスでき、HTTP の `GET /profile` で読み込み済みのモードを返します。再読み込み中は `loaded` に直前の値や `unavailable` が一時的に出るため、`selected` と一致するまで再度確認してください。

```sh
service-camouflage-http-profile active "$instance"
service-camouflage-http-profile status "$instance"
systemctl --user reload service-camouflage-http@site
service-camouflage-http-profile status "$instance"
curl --noproxy '*' -sSI http://127.0.0.1:18080/health
```

`/health` はアプリが HEAD に対応するパスに置き換えます。`active` ではアプリ自身の HTTP 応答が届きます。最終応答の `Server` を中継で設定する場合は `honeyd` を選んで同様に再読み込みします。WEBrick・lighttpd 側の製品名や `robots.txt` はサイト側で個別に設定・解除します。中継を通常に戻すには同じインスタンスで次を実行してください。

```sh
service-camouflage-http-profile normal "$instance"
systemctl --user reload service-camouflage-http@site
service-camouflage-http-profile status "$instance"
```

リスナーを停止するコマンドは `systemctl --user stop service-camouflage-http@site` です。systemd を使わず運用する場合は、空いているポートを指定して中継を起動できます。次の例では上で初期化したディレクトリを使うため、先に `site` を停止します。

```sh
service-camouflage-http run "$instance" 127.0.0.1:18080 127.0.0.1:18081 &
relay_pid=$!
curl --noproxy '*' --retry 5 --retry-connrefused --retry-delay 1 -sSI http://127.0.0.1:18080/health &&
  service-camouflage-http-profile active "$instance" &&
  kill -USR2 "$relay_pid"
```

この `relay_pid` は自分が起動した HAProxy マスタープロセスの PID です。通常に戻す場合も `normal` を選んで同じ PID に `USR2` を送り、状態と新規接続を確認します。[1.6.0 の運用試験結果](../downloads/service-camouflage_1.6.0_operations.zip)

<a id="origin-http"></a>

### WEBrick・lighttpd 自身の応答に Honeyd の製品名を使う（1.4.0）

対象サイトの Web サーバーに合わせて、以下のどちらかを設定します。Ruby・WEBrick と lighttpd はそれぞれの設定を使うサイトだけで必要です。

**WEBrick** を使う場合は、普段の起動コマンドに `-r` を加えてアプリを再起動します。以下はエントリーポイントが `./app.rb` の場合です。

```sh
ruby -r/usr/share/service-camouflage/origins/webrick-honeyd.rb ./app.rb
```

このファイルを読み込んだプロセスでは、その後に起動するすべての WEBrick サーバーの `ServerSoftware` の既定値が変わります。通常の `Server` ヘッダーと、WEBrick が生成する 404 ページのフッターに `HoneydHTTP/0.1 Python/2.4.6` が出ます。アプリがサーバーの起動オプションや個別の応答で製品名を明示した場合は、その指定が優先されます。1 プロセス内の特定のサーバーだけに適用する場合は、その `WEBrick::HTTPServer` の生成時に `ServerSoftware` で同じ文字列を指定します。

**lighttpd** を使う場合は、運用者が管理する設定ファイルを開き、対象のサーバーまたは仮想ホストの範囲内で、既存の `server.tag` の後に次の行を加えます。

```lighttpd
include "/usr/share/service-camouflage/origins/lighttpd-honeyd.conf"
```

同梱ファイルは `server.tag := "HoneydHTTP/0.1 Python/2.4.6"` を設定します。Debian の構成をチェックし、成功したら再読み込みします。

```sh
sudo lighttpd -tt -f /etc/lighttpd/lighttpd.conf && sudo systemctl reload lighttpd
```

lighttpd が返す通常の最終応答と 404 の `Server` にこの値が出ます。CGI にも `SERVER_SOFTWARE` として渡されます。実機の `mod_cgi` では、CGI がその変数を途中応答と最終応答の両方に使うと、`103 Early Hints` と 200 の `Server` が一致しました。CGI が途中応答の `Server` を省略すると、103 にはこのヘッダーが付きません。途中応答に固定値を書く場合は、その値もアプリ側で管理してください。

**公開ポート** には `active` を指定します。例では設定済みの Web アプリが `127.0.0.1:18081` で動いています。別の端末で中継を起動します。

```sh
service-camouflage-http active 127.0.0.1:18080 127.0.0.1:18081
```

利用者向けの `127.0.0.1:18080` を通して、既存ページと 404 を確認してください。`active` は HTTP をそのまま中継し、対応する SIP OPTIONS には同じポートで Dionaea 形式の応答を返します。Nmap はこの公開リスナーを `Dionaea Honeypot httpd` と判定しました。HTTP で利用者に見える `HoneydHTTP` は Web サーバーが設定する名前です。通常時と復元後には、WEBrick のサイトは WEBrick、lighttpd のサイトは lighttpd と判定されました。[1.4.0 の HTTP 測定結果](../downloads/service-camouflage_1.4.0_http-measurements.zip)

**復元** するには、WEBrick は `-r` を外して元の起動コマンドで再起動します。lighttpd は追加した `include` を外し、同じ構文チェックと再読み込みを行います。公開リスナーを Ctrl+C で停止し、同じポート・バックエンドで中継も通常に戻します。

```sh
service-camouflage-http normal 127.0.0.1:18080 127.0.0.1:18081
```

手元で検証するには、パッケージをインストールした環境で、対象の Web サーバーに対応するテストを選びます。リポジトリルートから一般ユーザーとして実行し、保存先には新しいディレクトリ名を指定します。WEBrick のテストは Ruby と WEBrick、lighttpd のテストは lighttpd と `mod_cgi` を使います。

```sh
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/webrick-origin.sh /usr "$HOME/webrick-origin-check"
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/lighttpd-origin.sh /usr "$HOME/lighttpd-origin-check"
```

各テストの `observations.tsv` と保存された HTTP 応答で、設定切り替え前後の値を確認できます。

WEBrick 1.9.1 の試験では、各段階で HTTP 認証と 64 KiB の書き込み・読み戻しが成功し、設定切り替え後も前のデータを読み戻せました。lighttpd 1.4.79 の試験では、同じ公開ポートに任意の Express Honeypot ファイルも配置しました。honeydet 1.7.0 の対象ルールは `GET /robots.txt` に対し、ファイルの公開時だけ陽性でした。このファイルを使う場合の配置・解除手順は本ページの「既存サイトに Express Honeypot の robots.txt を置く」にあります。

### HAProxy で最終応答の Server を設定する（1.3.0 から）

Web アプリに変更を加えず、HAProxy で最終応答ヘッダーを設定する場合は `honeyd` を選びます。例では既存のアプリが `127.0.0.1:18081` で稼働しています。

```sh
service-camouflage-http honeyd 127.0.0.1:18080 127.0.0.1:18081
```

別の端末からリスナーを通してアプリのヘッダーを確認します。以下はアプリに `/health` がある場合の例です。実際に提供しているパスに置き換えてください。

```sh
curl --noproxy '*' -sSI http://127.0.0.1:18080/health
```

`Server` の値は `HoneydHTTP/0.1 Python/2.4.6` になります。Honeyd 1.5c の内蔵 Web サーバーの製品名に、当時の Python 2.4.6 が付ける版表記を組み合わせています。HAProxy がこの値を返すので、Python のインストールは不要です。[Honeyd の元実装](https://github.com/provos/honeyd/blob/536259d842769e53520c141aa491176576288204/honeyd/webserver/server.py#L16-L48) · [CPython 2.4.6 のヘッダー生成](https://github.com/python/cpython/blob/v2.4.6/Lib/BaseHTTPServer.py#L435-L437)

書き換えの対象は最終応答です。アプリが途中で送る `103 Early Hints` に `Server` がある場合、その途中応答にはアプリ側の値が出ます。

アプリ自身のヘッダーに戻すには、リスナーを起動した端末で Ctrl+C を押し、同じアドレス・ポートとバックエンドを使って再起動します。上の `curl` でもう一度確認できます。

```sh
service-camouflage-http normal 127.0.0.1:18080 127.0.0.1:18081
```

どのモードでも、バックエンドには HAProxy からの接続が届きます。接続元 IP を認可に使うアプリには個別の設計が必要です。HTTPS を使うサイトでは TLS を終端する構成が別途必要です。

<a id="honeyd-check"></a>

### HTTP ヘッダーとアプリの動作を検証する

1.3.0 をインストールした Debian 環境で、Bash、C コンパイラ、curl、Perl、OpenSSL、GNU coreutils を使います。リポジトリルートで一般ユーザーとして実行し、保存先にはまだ存在しないディレクトリを指定してください。

```sh
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/http-server-header.sh /usr "$HOME/http-server-header-check"
```

同じポートで `normal` → `honeyd` → `normal` と切り替え、GET と HEAD の 200、認証失敗時の 401、認証付き PUT の 204 とその後の読み戻し、OPTIONS の 204 と CORS ヘッダーを確認します。`observations.tsv` には各要求のステータスと最終応答の `Server` 値が残ります。さらに `honeyd` では別の接続で HTTP 以外の SIP OPTIONS 開始行を送り、従来の応答とのバイト一致を確認します。

### 既存サイトに Express Honeypot の robots.txt を置く

対象サイトで `GET /robots.txt` が 404 を返し、ドキュメントルートの静的ファイルを公開できる場合に使えます。配布ファイルはすべてのクローラーに `/hive/` の巡回を控えるよう指示します。このポリシーを使いたいサイトで、下の `site_root` を実際のドキュメントルートに合わせてください。動的に生成するものも含め、既存のクロールポリシーがあるサイトではそちらを維持してください。[Express Honeypot の元実装](https://github.com/christophe77/express-honeypot/blob/0b0ea5aa2470a305a5613b8099f7a4d5172dfb20/express/seo/router.js#L17-L19)

```sh
site_root=/var/www/example/public
asset=/usr/share/service-camouflage/express-robots.txt
sudo ln -sT -- "$asset" "$site_root/robots.txt"
```

`ln` は既存のファイルやリンクがあると停止します。サイトの通常の URL から `/robots.txt` を取得して内容を確認してください。この設定はバックエンド側で有効になり、HAProxy の `active` モードとは個別に切り替えられます。元に戻すには上と同じ変数を設定した端末で、リンク先を確認して解除します。

```sh
[ "$(readlink -- "$site_root/robots.txt")" = "$asset" ] && sudo unlink -- "$site_root/robots.txt"
```

## SSH

Debian OpenSSH のソース実験では、製品名 `OpenSSH` を保ったまま識別行のコメントに `SSHTroll` または `sshesame` を付けます。製品名を置き換えていた旧セッションプログラムを使用中なら、修正版への切り替えか Debian 標準への復元が必要です。[ビルド、旧版からの切り替え、過去の測定記録](openssh-session-profiles.md)

<a id="openssh-addendum"></a>

### 既存の OpenSSH サーバーにコメントを付ける（1.5.0）

`service-camouflage-sshd` は、既に動いている OpenSSH サーバーの `VersionAddendum` を `honeypot` に設定します。新しく接続したクライアントには、OpenSSH の製品名・バージョンを含む識別行の末尾にこの文字列が見えます。同じ `sshd` が従来のホスト鍵、認証方式、PAM 設定、SFTP などのサブシステムを使います。[OpenSSH の VersionAddendum](https://github.com/openssh/openssh-portable/blob/V_10_0_P2/sshd_config.5#L2053-L2058)

書式は `service-camouflage-sshd {enable|status|disable} CONFIG DROPIN_DIR` です。運用中の `sshd` の設定ファイルと、そこからグローバルに読み込まれる設定ディレクトリを指定してください。Debian の標準例では、`/etc/ssh/sshd_config` の `Match` 節より前に `Include /etc/ssh/sshd_config.d/*.conf` があります。`VersionAddendum` はサーバー全体に適用され、最初に設定された値が優先されます。

次の例は Debian の `ssh.service` を使う場合です。まずディスク上の設定を確認し、有効化に成功して設定検査も通ったら、サービスに再読み込みさせます。再読み込みは運用者が行います。

```sh
config=/etc/ssh/sshd_config
dropins=/etc/ssh/sshd_config.d
sudo service-camouflage-sshd status "$config" "$dropins"
sudo service-camouflage-sshd enable "$config" "$dropins" &&
  sudo /usr/sbin/sshd -t -f "$config" &&
  sudo systemctl reload ssh.service
sudo service-camouflage-sshd status "$config" "$dropins"
```

`status` が示すのはディスク上の設定です。再読み込み後の実際の識別は、新しい接続で確認できます。以前のコメントに戻すには、同じ端末で管理対象の設定を解除し、再び検査してから再読み込みします。

```sh
sudo service-camouflage-sshd disable "$config" "$dropins" &&
  sudo /usr/sbin/sshd -t -f "$config" &&
  sudo systemctl reload ssh.service
sudo service-camouflage-sshd status "$config" "$dropins"
```

管理用ファイル名は `00-service-camouflage.conf` です。同名の既存ファイルや、管理者が編集したファイルに遭遇すると、ヘルパーは変更を中断します。独自の起動オプション（例えば `sshd -o VersionAddendum=...`）を使っている場合は、それも実際の設定値に影響します。アンインストール時に設定も片付ける場合は、先に上の解除手順を実行してください。有効のまま削除すると、次の再読み込みでサイトの元の表示に戻り、再インストール後の再読み込みで設定が再び有効になります。

リポジトリルートで次を実行すると、設定の切り替えと、ローカルの専用ポートでの鍵認証・SFTP・既存セッションの維持を検証できます。実通信テストは一般ユーザーで実行し、新しい保存先を指定します。Debian の `openssh-server`、`libnss-wrapper`、`libssh2-1-dev`、C コンパイラ、OpenSSL、Perl が必要です。

```sh
bash camouflage/native/tests/openssh-profile.sh /usr
bash camouflage/native/tests/openssh-origin.sh /usr "$HOME/openssh-origin-check"
```

1.5.0 の実測では、通常・有効・復元を含む全 4 条件で Nmap が返した製品名は `OpenSSH` でした。有効時にはバージョン欄の末尾に `honeypot` が加わり、Recog 3.1.38 は全条件で製品一致なしでした。[1.5.0 の OpenSSH 測定資料](../downloads/service-camouflage_1.5.0_ssh-measurements.zip)

### 独立した Dropbear サービスで SSHTroll の識別を使う

このリスナーからシェルを使わせる **対象の一般 Unix ユーザーとして** 実行します。クライアントで用意した公開鍵だけをサーバーに渡します。

```sh
service-camouflage-ssh init /path/to/client.pub
service-camouflage-ssh active 127.0.0.1:2222
```

`init` は専用ディレクトリ `~/.config/service-camouflage/` にホスト鍵と `authorized_keys` を作り、ホスト公開鍵と指紋を表示します。クライアントは接続時にこの指紋を照合します。同じリスナーで通常の識別に戻すには Ctrl+C の後、`service-camouflage-ssh normal 127.0.0.1:2222` を実行します。ホスト鍵は共通です。

この Dropbear リスナーには専用の認証設定と接続先があります。標準ポートで運用する場合は、対象ユーザーの認可、ホスト鍵、ポートの割り当てを決め、このリスナーをクライアントの接続先として明示的に配備してください。以前の試験で Nmap が `SSHTroll ssh honeypot` と判定したのは、このリスナーの `active` モードです。

### MockSSH の識別を使う

同じユーザーと初期化済みの鍵を使い、リスナーを停止してから `service-camouflage-ssh mockssh 127.0.0.1:2222` で再起動します。クライアントに返す最初の行は `SSH-2.0-OpenSSH_Mock MockSSH.py` です。この識別文字列を署名対象の鍵交換にも使います。`normal` で再起動すると Dropbear 本来の識別に戻ります。systemd のソケット経由では `socket-mockssh` を選べます。[MockSSH の元実装](https://github.com/ncouture/MockSSH/blob/0e2a40a9afc1668d21981fbb173a2685e1fe76db/MockSSH.py#L388)

### Dropbear の接続先を 22 番で提供する場合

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

<a id="ftp-operations"></a>

## FTP

対象の仮想ホスト専用のディレクトリを用意し、通常モードで初期化します。管理用ディレクトリは ProFTPD が自動で読み込む `conf.d` の外に置きます。

```sh
ftp_dir=/etc/proftpd/shop-presentation
sudo service-camouflage-ftp normal "$ftp_dir"
sudo service-camouflage-ftp status "$ftp_dir"
```

対象のサーバーまたは `<VirtualHost>` に次の行を加えます。ProFTPD は同じ範囲で先に現れる `ServerIdent` を採用するため、この行を既存の `ServerIdent` より前に置きます。既存の設定は通常モードに戻す際に使います。

```apache
Include /etc/proftpd/shop-presentation/presentation.conf
```

有効化するときは専用の include を切り替え、構文を確認してから ProFTPD に再読み込みさせます。以降は同じ端末で実行します。

```sh
sudo service-camouflage-ftp active "$ftp_dir"
sudo service-camouflage-ftp status "$ftp_dir"
sudo proftpd -t && sudo systemctl reload proftpd
```

1.6.0 の `status` はディスク上のリンクと設定ファイルを検査し、`scope=on-disk` と `state` を表示します。`normal`・`active`・`nepenthes` は選択済み、`unconfigured` は未設定、`conflict` は管理対象の設定を確認できない状態です。実際の挨拶は再読み込み後に対象の平文 FTP サイトへ新しく接続して確認します。例えば対象が `127.0.0.1:2121` なら、次のコマンドでログイン前の1行を読めます。

```sh
timeout 5 bash -c 'exec 3<>/dev/tcp/127.0.0.1/2121 && IFS= read -r line <&3 && printf "%s\n" "$line"'
```

`active` の挨拶は `220 Welcome to the ftp service` です。元の挨拶に戻す場合は以下を実行し、新規接続で確認します。パッケージ自体を削除する場合は、先にサイトに加えた `Include` も外し、同じ構文検査と再読み込みを済ませます。

```sh
sudo service-camouflage-ftp normal "$ftp_dir"
sudo proftpd -t && sudo systemctl reload proftpd
```

ProFTPD 1.3.8c の2つの仮想ホストで、対象だけが切り替わり、既に認証済みの接続は再読み込み後も転送を続けられることを確認しました。手元で再読み込みを検証するには ProFTPD、Bash、OpenSSL、Perl の Net::FTP と Digest::SHA を用意し、一般ユーザーとしてリポジトリルートで次を実行します。`observations.tsv` に選択状態、再読み込み前後でクライアントが受け取った挨拶、転送結果が残ります。新しい保存先を指定してください。

```sh
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/ftp-reload.sh /usr "$HOME/ftp-reload-check"
```

### Rapid7 Recog での製品判定

`nepenthes` は、Nepenthes 0.2.2 の FTP モジュールが接続直後に返した挨拶を、対象の仮想ホストで使う設定です。`active` は Dionaea、`normal` はサイト自身の設定を選びます。前節の `Include` を設定済みのホストでは次のように切り替えます。[元の FTP 実装](https://github.com/honeypotarchive/nepenthes/blob/b8d8a4a841964145e8a000b123804d470fa2f28d/modules/vuln-ftpd/vuln-ftpd.cpp#L181-L182)

```sh
sudo service-camouflage-ftp nepenthes /etc/proftpd/shop-presentation
sudo proftpd -t && sudo systemctl reload proftpd
```

同じループバックポートで、Nmap を使わずに採取した FTP の応答を Rapid7 Recog 3.1.38 の公式辞書に入力しました。辞書が対象とするのは FTP の数値応答コードに続くメッセージです。[固定した FTP 辞書](https://github.com/rapid7/recog/blob/f1191e24332c51d6a3d98457f64fba8dec340784/xml/ftp_banners.xml#L3-L6)

| FTP の設定 | 応答本文に対する Recog の判定 | ログイン・64 KiB の送受信 |
| --- | --- | --- |
| 通常 | ProFTPD | 成功 |
| Dionaea (`active`) | 一致なし | 成功 |
| Nepenthes | **Nepenthes honeypot** | 成功 |
| 通常に復元 | ProFTPD | 成功 |

対照として、`220` を含む行全体を同じ辞書に渡すと4段階とも一致しませんでした。以前の 1.1.0 試験で使った HTTP の参照バックエンドは、有効・無効ともに `Server: legitimate-service` を返し、Recog はどちらも一致なしでした。同じ試験で SSH は通常時に Dropbear と識別され、SSHTroll 有効時は一致なしでした。以下の 1.2.0 試験では HTTP に WEBrick、SSH の有効時に MockSSH の識別文字列を使っています。

再現にはテスト用の `recog_match`（Ruby gem `recog` 3.1.38）、固定した `ftp_banners.xml`、curl、Perl の Net::FTP、jq、ProFTPD と OpenSSL を使います。Recog は検証する端末で実行します。次の例では、ダウンロードした辞書がカレントディレクトリにあります。

```sh
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/ftp-recog.sh \
  /usr "$HOME/ftp-recog-check" "$(command -v recog_match)" "$PWD/ftp_banners.xml"
```

`recognition.tsv` に応答本文・応答行の判定と照合エラー、`transfers.tsv` に実際の転送サイズと SHA-256 が残ります。サーバーの通常動作と製品判定を個別に確認できます。

<a id="http-ssh-independent-results"></a>

## 1.2.0 で測定した HTTP・SSH の判定

1.2.0 の公開ファイルと SSH 識別を、honeydet 1.7.0 の公式バイナリで検証しました。対象としたのは HTTP の `GET /robots.txt` と、SSH の認証前の識別行です。各サービスにつき公開ルールを1件選び、同じループバックポートで通常・有効・復元の3段階を測りました。両方とも有効時だけ JSON で `IsHoneypot: true` と `Confidence: High` が返りました。[HTTP のルール 213](https://github.com/referefref/honeydet/blob/2366d8c17b7db3b88e8c9f12d5d0536e8e881c12/signatures.yaml#L2115-L2126) · [SSH のルール 1090](https://github.com/referefref/honeydet/blob/2366d8c17b7db3b88e8c9f12d5d0536e8e881c12/signatures.yaml#L9476-L9487)

| 観測したサービス | 通常 | 有効 | 復元 |
| --- | --- | --- | --- |
| HTTP（WEBrick 1.9.1） | 404・陰性 | 200・`express-honeypot-robots-hive` | 404・陰性 |
| SSH（Dropbear 2026.94） | 陰性 | `mockssh-ssh-default-banner` | 陰性 |

HTTP のトップページは全段階で同じ内容を返しました。HTTP の陽性は `/robots.txt` を調べたときの結果です。SSH のアプリケーション検査では、同じホスト鍵でコマンドを実行し、未知の鍵を拒否し、MockSSH の識別を有効にした状態で 64 KiB の SFTP 転送内容を照合しました。

<a id="recog-replay"></a>

### Recog 3.1.38 がこの結果を返した理由

honeydet の試験と同じポート・設定で HTTP と SSH に別途接続し、保存した応答から各辞書が指定する値を取り出しました。配布版で採取した2周・計12件を公式 CLI の `--multi-match` で再照合し、該当する規則をすべて確認しました。

| 対象 | Recog に渡した値 | 各回の照合結果 |
| --- | --- | --- |
| HTTP・全段階 | `WEBrick/1.9.1 (Ruby/3.3.8/2025-04-09)` | `WEBrick default setup` の1件。製品は WEBrick、バージョンは 1.9.1 |
| SSH・通常と復元後 | `dropbear_2026.94` | Dropbear の規則1件。製品は Dropbear SSH、バージョンは 2026.94 |
| SSH・MockSSH 有効時 | `OpenSSH_Mock MockSSH.py` | 0件。CLI の出力は `match_failure: true` |

HTTP の `http_servers.xml` が読むのは `Server` ヘッダーの値です。WEBrick の規則は先頭の `WEBrick/` に続く数字から版を読み取ります。公開した `/robots.txt` の本文はこの辞書の入力に入りません。SSH は検証側で識別行から `SSH-2.0-` と行末を除き、コメントを含む残りの文字列を `ssh_banners.xml` に渡しました。MockSSH の識別文字列はどの規則にも一致しませんでした。[HTTP の規則](https://github.com/rapid7/recog/blob/f1191e24332c51d6a3d98457f64fba8dec340784/xml/http_servers.xml#L3008-L3015) · [SSH の入力仕様](https://github.com/rapid7/recog/blob/f1191e24332c51d6a3d98457f64fba8dec340784/xml/ssh_banners.xml#L2-L7) · [Dropbear の規則](https://github.com/rapid7/recog/blob/f1191e24332c51d6a3d98457f64fba8dec340784/xml/ssh_banners.xml#L2096-L2105)

固定版で `Nepenthes honeypot` を返す規則は FTP バナーと X.509 証明書用です。今回の HTTP のヘッダーと SSH の識別行を受け取る辞書には、対象の honeypot 製品を返す規則がありません。平文 HTTP・SSH に対する Recog の honeypot 判定は未達です。[FTP の規則](https://github.com/rapid7/recog/blob/f1191e24332c51d6a3d98457f64fba8dec340784/xml/ftp_banners.xml#L601-L606) · [証明書の規則](https://github.com/rapid7/recog/blob/f1191e24332c51d6a3d98457f64fba8dec340784/xml/x509_subjects.xml#L129-L134)

各回の入力・一致数・製品名は測定 ZIP の `recog-replay.tsv` で確認できます。手元で再照合するには、Recog 3.1.38、Bash、unzip、Perl、jq と GNU coreutils のある環境で、リポジトリルートから次を実行します。スクリプトは ZIP 内の元の HTTP ヘッダーと SSH 識別行を読み、保存した JSON と照合します。[測定 ZIP](../downloads/service-camouflage_1.2.0_measurements.zip)

```sh
recog_dir=$(ruby -rrubygems -e 'puts Gem::Specification.find_by_name("recog", "3.1.38").full_gem_path')
RUBYLIB="$recog_dir/lib" bash camouflage/native/tests/replay-http-ssh-recog.sh \
  "$recog_dir/recog/bin/recog_match" "$recog_dir/recog/xml"
```

## 検証した範囲

以下は従来の `active` モードを使った3サービスの測定です。同じループバックの3ポートで、直接接続、偽装無効、有効、解除後の順に測定します。3サービスを同時に動かし、同じ Nmap と同じプローブデータベースで評価しました。

| サービス | 有効時の Nmap 製品名 | 各スキャンの前後で確認する機能 |
| --- | --- | --- |
| HTTP | `Dionaea Honeypot httpd` | 認証付き PUT/GET、401、HEAD、OPTIONS/CORS |
| SSH | `SSHTroll ssh honeypot` | ホスト鍵照合、未登録鍵の拒否、コマンド実行、64 KiB の SFTP 往復 |
| FTP | `Dionaea honeypot ftpd` | ログイン、誤ったパスワードの拒否、64 KiB のパッシブ転送と再読込 |

Nmap の製品名は検証したアプリケーションとスキャン条件での観測です。HTTP でバックエンドがバージョン付きの既知の識別情報を返すと、Nmap が SIP プローブへ進む前に別製品として確定する場合があります。攻撃者の行動は測っていません。

修正版の `banner.nse` も独立して試しました。PR #3555 の固定コミット `9d2eaa0f` で `--version-all` を指定すると、Nmap のサービス判定は3つとも honeypot のままでした。一方、この PR の複数ポート比較は、HTTP が接続直後に応答しないため `INCONCLUSIVE: insufficient usable responses` を返しました。この比較はサービスの製品名を判定材料に含めません。SSH と FTP はそれぞれのプロトコルに従う異なる挨拶を返します。したがって、PR の「同一バナー」判定で陽性になるという検証結果は得ていません。[対象 PR](https://github.com/nmap/nmap/pull/3555)

## ソースからビルドする

リポジトリルートで実行します。ビルドに使う Dropbear のリリースアーカイブは SHA-256 を検証します。`DROPBEAR_TARBALL` に取得済みアーカイブの絶対パスを指定することもできます。

```sh
sudo apt install build-essential dpkg-dev libcrypt-dev patch bzip2 curl ca-certificates
sh camouflage/native/build-deb.sh ./dist
```

実通信の再検証には Bash、Perl、OpenSSL、curl、C コンパイラ、libssh2 の開発ヘッダー、OpenSSH の `ssh-keygen`、Nmap とこのブランチのプローブデータベースが必要です。インストール済みのパッケージに対して一般ユーザーとしてリポジトリルートで実行します。結果ディレクトリにはまだ存在しない名前を指定します。検証用の一時鍵と認証ファイルもそのディレクトリに作成されます。

```sh
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/verify.sh \
  /usr "$HOME/service-camouflage-check" "$(command -v nmap)" "$PWD"
```

`summary.tsv` にサービス別の製品名とアプリケーション検査結果を保存します。HTTP・SFTP・FTP には各段階で異なる内容を送信し、65,536 バイトのファイルを 1,021 バイトで上書きした後の内容と長さ、および次の段階に移った後の内容を照合します。

### 修正前後を繰り返し比較する

パッケージを検証する端末で次を実行すると、直接接続・偽装無効・有効・解除後を順番に3周測定します。各周は新しいループバックのポートとテスト用の鍵で開始し、その周の4段階では同じポート、鍵、保存データを使います。

```sh
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/repeat.sh \
  3 /usr "$HOME/service-camouflage-series-before" "$(command -v nmap)" "$PWD"
```

`rounds.tsv` には各周の合否、アプリケーション検査が通った回数（各段階のスキャン前後で計8回）、偽装有効時と解除後の検出ポート数が残ります。期待値は順に **8、3、0** です。最後の2列は、偽装無効・直接接続のそれぞれを基準にして、3段階の比較で確認できた変化の数です。両方が 3 なら、3サービスとも設定を戻すと元の表示に復帰しています。

未測定の検出値は `NA` と表示します。失敗した周はそのまま保存し、残りの周も実行します。原因を追うときは該当する `round-N.log` と `round-N/observations.tsv`、スキャン XML を確認してください。各周のディレクトリには試験用の鍵と認証情報も含まれます。

修正後は同じ検査・同じ周数で、別の新規ディレクトリに結果を保存して比較します。`inputs.sha256` に Nmap 本体、プローブデータベース、判定スクリプト、パッケージ内のプロファイルと検査コードのハッシュが残ります。各周の前後でこれらのファイルが変わった場合は停止します。

## 3サービスの判定を読む

パッケージ同梱の `service-camouflage-check.nse` は、管理者が切り替えたループバック上のサービスを調べます。通常時の同じアドレス・TCP ポートを記録した XML を指定すると、Nmap のサービス検出が今回観測した製品名を通常時と比較できます。下記は上の実通信テストが自動で行う比較です。

| 読むファイル | 見る項目 | 意味 |
| --- | --- | --- |
| `active.xml` | `observed_ports` | 通常時から切り替わり、対象プロファイルの製品名を表示したポート数 |
| `restored.xml` | `observed_ports` | 設定を戻した後も対象プロファイルを表示したポート数。期待値は 0 |
| `presentation-check.xml` | `changed_ports` とポート別の結果 | 通常時と解除後の識別情報が一致し、有効時だけ対象プロファイルになったポート数 |

手動で測る場合は、偽装無効時に管理下のリスナーを指定して `normal.xml` を保存します。次の例では HTTP が 18080、SSH が 2222、FTP が 2121 です。偽装を有効にしてから、同じポートと同じ Nmap 設定で2つ目のコマンドを実行します。

```sh
nmap -n -sV -p 18080,2222,2121 -oX normal.xml 127.0.0.1
nmap -n -sV -p 18080,2222,2121 --script /usr/share/service-camouflage/service-camouflage-check.nse \
  --script-args 'service-camouflage-check.live=1,service-camouflage-check.normal=normal.xml' \
  -oX active.xml 127.0.0.1
```

同梱の NSE は Nmap の製品判定を読み取ります。本物の honeypot と同じ応答を返すサービスを区別するには、管理下で行った設定変更の記録が必要です。上の自動テストで保存した3回の結果は、測定ディレクトリから通信せずに再比較できます。

```sh
nmap -n --script /usr/share/service-camouflage/service-camouflage-check.nse \
  --script-args 'service-camouflage-check.normal=passthrough.xml,service-camouflage-check.active=active.xml,service-camouflage-check.restored=restored.xml'
```

PR のバナー比較も再現する場合は、当該コミットの `banner.nse` を取得し、SHA-256 を確認してから5番目の引数に指定します。通常の4条件のあと、有効状態で別途 `--version-all` を実行し、`banner-pr.xml` と `banner-pr-verdict.txt` を保存します。評価対象のスクリプトは変更しません。

```sh
curl -fsSL https://raw.githubusercontent.com/nmap/nmap/9d2eaa0fceafb0d918237018e1a193fbbdc009c0/scripts/banner.nse -o ./banner-pr.nse
printf '%s  %s\n' d0feb28bb904b29cd4d781de64689a60ee2d65617ed4ba1470647ccc53c9dc95 ./banner-pr.nse | sha256sum -c -
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/verify.sh \
  /usr "$HOME/service-camouflage-pr-check" "$(command -v nmap)" "$PWD" ./banner-pr.nse
```
