# Debian 13 で使う service-camouflage 1.6.0

Web アプリ、SSH、FTP の運用を続けながら、接続した相手に見える応答や製品名を変えるパッケージです。サービスごとに有効化できます。

| 使いたいサービス | 変更する場所 | 利用者の接続先 |
| --- | --- | --- |
| [HTTP](#http-operations) | HAProxy を既存の Web アプリの前に置く | HAProxy の待受ポート |
| [既存の OpenSSH](#openssh-addendum) | 稼働中の `sshd` の識別行にコメントを加える | 今までの SSH ポートとホスト鍵 |
| [別ポートの SSH](#dropbear) | 同梱の Dropbear を一般ユーザーとして起動する | 新しいポートと専用のホスト鍵 |
| [FTP](#ftp-operations) | 既存の ProFTPD の対象サイトで接続時の挨拶を変える | 今までの FTP ポート |

## インストール

Debian 13 amd64 で配布ファイルをダウンロードし、保存したディレクトリで次を実行します。[Debian パッケージをダウンロード](../downloads/service-camouflage_1.6.0_amd64.deb)

```sh
sudo apt install --no-remove ./service-camouflage_1.6.0_amd64.deb
dpkg-query -W service-camouflage
```

表示されるバージョンは `1.6.0` です。APT が HAProxy、ProFTPD、OpenSSH の SFTP サーバーなどの依存を解決します。パッケージの導入後、以下から使うサービスを選んでください。

<a id="http-operations"></a>

## HTTP

次の例は、稼働中の Web アプリが `127.0.0.1:18081`、利用者向けの中継が `127.0.0.1:18080` の構成です。平文 HTTP を扱います。HTTPS には別途 TLS 終端が必要です。バックエンドから見た TCP の接続元は HAProxy です。

| モード | 同じポートで返す応答 |
| --- | --- |
| `normal` | バックエンドの応答を TCP で中継する。 |
| `active` | 通常の HTTP はそのまま中継し、対応する SIP OPTIONS で始まる接続に Dionaea 形式で応答する。 |
| `honeyd` | `active` と同じ SIP 応答に加え、HTTP の最終応答の `Server` を `HoneydHTTP/0.1 Python/2.4.6` にする。 |

まず一般ユーザーの systemd に、新しいインスタンス `site` を作ります。待受ポートは空いているものを選び、`endpoints` の値を実際の環境に合わせます。

```sh
instance="$HOME/.config/service-camouflage/http/site"
mkdir -p -m 700 -- "$instance"
(set -C; printf '%s\n' HTTP_LISTEN=127.0.0.1:18080 HTTP_BACKEND=127.0.0.1:18081 > "$instance/endpoints")
service-camouflage-http-profile normal "$instance"
systemctl --user daemon-reload
systemctl --user start service-camouflage-http@site
```

たとえば応答ヘッダーで変化を確かめるには、`honeyd` を選んで再読み込みします。`/` は自分のアプリが提供するパスに置き換えてください。

```sh
service-camouflage-http-profile honeyd "$instance" &&
  systemctl --user reload service-camouflage-http@site
service-camouflage-http-profile status "$instance"
curl --noproxy '*' -sS -D - -o /dev/null http://127.0.0.1:18080/
```

`selected=honeyd` は保存した設定、`loaded=honeyd` は稼働中のワーカーが読み込んだ設定です。再読み込み後に両方がそろい、新しい HTTP 応答に上記の `Server` が出れば反映されています。`selected=unset` は未設定、`loaded=unavailable` はワーカーの状態を取得できなかったことを示します。通常に戻す手順は次のとおりです。

```sh
service-camouflage-http-profile normal "$instance" &&
  systemctl --user reload service-camouflage-http@site
service-camouflage-http-profile status "$instance"
```

<a id="origin-http"></a><a id="honeyd-check"></a>

中継も終了する場合は `systemctl --user stop service-camouflage-http@site` を実行します。WEBrick・lighttpd 自身が生成する 404 や中間応答の設定は補足資料にあります。[Web サーバー側の設定と復元](reference-ja.md#origin-http) · [HAProxy のヘッダー試験](reference-ja.md#honeyd-check)

## SSH

<a id="openssh-addendum"></a>

### 既存の OpenSSH を使う

`service-camouflage-sshd` は識別行の末尾に `honeypot` を付けます。既存のホスト鍵、ユーザー認証、シェル、SFTP を引き続き使用します。以下は Debian の標準構成で、`sshd_config` の最初の `Match` 節より前に `Include /etc/ssh/sshd_config.d/*.conf` がある場合の例です。

```sh
config=/etc/ssh/sshd_config
dropins=/etc/ssh/sshd_config.d
sudo service-camouflage-sshd status "$config" "$dropins"
sudo service-camouflage-sshd enable "$config" "$dropins" &&
  sudo /usr/sbin/sshd -t -f "$config" &&
  sudo systemctl reload ssh.service
sudo service-camouflage-sshd status "$config" "$dropins"
```

`scope=on-disk`、`state=active`、`versionaddendum=honeypot` はディスク上の設定を示します。`unmanaged` の場合は既存のコメント、`conflict` の場合は管理ファイルや `Include` の順序を確認してください。実際の表示は、新しく接続して識別行の末尾を確認します。次の例では認証せずにローカルの22番から1行読みます。

```sh
timeout 5 bash -c 'exec 3<>/dev/tcp/127.0.0.1/22 && IFS= read -r line <&3 && printf "%s\n" "$line"'
```

元に戻すには管理設定を解除し、同じサービスに再読み込みさせます。元々コメントがなければ `state=inactive`、`versionaddendum=none` に戻ります。

```sh
sudo service-camouflage-sshd disable "$config" "$dropins" &&
  sudo /usr/sbin/sshd -t -f "$config" &&
  sudo systemctl reload ssh.service
sudo service-camouflage-sshd status "$config" "$dropins"
```

パッケージを削除する場合も、先にこの解除手順を実行すると、再インストール時に以前のコメント設定が再び有効になることを防げます。

<a id="dropbear"></a>

### 別ポートの Dropbear を使う

接続を許可する一般 Unix ユーザーとして、クライアントの**公開鍵**で初期化します。次の例で `/path/to/client.pub` を実際の公開鍵ファイルに置き換えてください。

```sh
export SERVICE_CAMOUFLAGE_KEYS="$HOME/.config/service-camouflage/dropbear-site"
service-camouflage-ssh init /path/to/client.pub
service-camouflage-ssh active 127.0.0.1:2222
```

`init` は指定した新しいディレクトリにホスト鍵と `authorized_keys` を作ります。既に初期化している場合は、その鍵ディレクトリを指定して起動します。クライアント側では表示されたホスト鍵の指紋を照合し、このポートでコマンド実行と SFTP を確認してください。`active` の識別名は `SSHTroll` です。Ctrl+C で止め、同じ端末で `service-camouflage-ssh normal 127.0.0.1:2222` を実行すると、同じ鍵で Dropbear の通常表示に戻ります。[MockSSH と systemd のソケット運用](reference-ja.md#dropbear-socket)

クライアントとサーバーの両方を管理できる場合の **Managed OpenSSH 1.0.0** は別の配布物です。専用クライアントの登録、対応する Debian パッケージの版、復元手順は専用ガイドで確認できます。[Managed OpenSSH の日本語ガイド](managed-openssh/README-ja.md) · [標準の OpenSSH 製品名を保つソース版](openssh-session-profiles.md)

<a id="ftp-operations"></a>

## FTP

対象の ProFTPD サーバーまたは仮想ホストに専用の設定を追加します。ユーザー認証、ホームディレクトリ、ファイル権限、転送ポートは既存サイトのものを使います。まず自動読み込み対象の `conf.d` の外で初期化します。

```sh
ftp_dir=/etc/proftpd/shop-presentation
sudo service-camouflage-ftp normal "$ftp_dir"
```

対象サイトの設定で、既存の `ServerIdent` より前に次の1行を追加します。

```apache
Include /etc/proftpd/shop-presentation/presentation.conf
```

```sh
sudo service-camouflage-ftp active "$ftp_dir" &&
  sudo proftpd -t && sudo systemctl reload proftpd
sudo service-camouflage-ftp status "$ftp_dir"
```

`scope=on-disk`、`state=active` が保存状態です。実際の挨拶は新しい接続で確認します。`active` は `220 Welcome to the ftp service`、`nepenthes` は `220 ---freeFTPd 1.0---warFTPd 1.65---` を返します。`unconfigured` は未設定、`conflict` は管理対象の設定を確認できない状態です。以下の `2121` はサイトの平文 FTP ポートに置き換えます。

```sh
timeout 5 bash -c 'exec 3<>/dev/tcp/127.0.0.1/2121 && IFS= read -r line <&3 && printf "%s\n" "$line"'
```

元の挨拶に戻すには以下を実行し、新しく接続して確認します。パッケージを削除する場合は、その前にサイトに追加した `Include` も外して再度構文検査と再読み込みを行います。

```sh
sudo service-camouflage-ftp normal "$ftp_dir" &&
  sudo proftpd -t && sudo systemctl reload proftpd
sudo service-camouflage-ftp status "$ftp_dir"
```

<a id="rapid7-recog-での製品判定"></a>

固定版の Recog による FTP 判定では、`nepenthes` の挨拶だけが `Nepenthes honeypot` に一致しました。[設定別の FTP 判定と再現手順](reference-ja.md#rapid7-recog-での製品判定)

<a id="evidence"></a>

## 実測結果と補足資料

| 対象 | 固定した試験環境での結果 | 記録 |
| --- | --- | --- |
| HTTP・FTP の切り替え | HTTP の保存状態と稼働状態を比較。FTP では仮想ホストを切り替え、認証済み接続で転送を継続。 | [1.6.0 運用試験 ZIP](../downloads/service-camouflage_1.6.0_operations.zip) |
| HTTP | HAProxy で最終応答のヘッダーを確認。WEBrick・lighttpd を使ったサイトでは `active` 時に Nmap が `Dionaea Honeypot httpd` と判定。 | [1.3.0 ヘッダー試験](../downloads/service-camouflage_1.3.0_http-measurements.zip) · [1.4.0 サイト試験](../downloads/service-camouflage_1.4.0_http-measurements.zip) |
| 既存の OpenSSH | コメントが表示されても、Nmap の製品名は有効化前・有効時・復元後ともに `OpenSSH`。 | [1.5.0 OpenSSH 試験 ZIP](../downloads/service-camouflage_1.5.0_ssh-measurements.zip) |
| HTTP の追加ファイル・Dropbear | honeydet は配布版の `robots.txt` と MockSSH の識別行をそれぞれ有効時だけ検出。 | [1.2.0 独立測定 ZIP](../downloads/service-camouflage_1.2.0_measurements.zip) |

<a id="http-ssh-independent-results"></a><a id="recog-replay"></a><a id="3サービスの判定を読む"></a><a id="修正前後を繰り返し比較する"></a>

バックエンドの識別情報によって検出結果は変わります。例えばバージョン付き BaseHTTP の既知の応答では Nmap が先に HTTP 製品を特定し、Dionaea と判定しない場合があります。[honeydet の記録](reference-ja.md#http-ssh-independent-results) · [Recog の再照合](reference-ja.md#recog-replay) · [ソースビルドと再現試験](reference-ja.md#ソースからビルドする) · [GitHub で資料を開く](https://github.com/thinksyncs/nmap/tree/feat/native-service-package/camouflage/native)
