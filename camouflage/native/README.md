# Linux 版サービス偽装パッケージ

Debian 13 の `service-camouflage` は HTTP、SSH、FTP の実サービスに、それぞれ honeypot と同じ識別情報を持たせます。配布形式は amd64 用の `.deb` です。ビルド、実行、検証に Python、JavaScript、Rust は使いません。

現在実装したのは、3サービスの**特定の識別・プローブ応答**です。SSH は SSHTroll の識別文字列、FTP は Dionaea または Nepenthes の 220 応答、HTTP は Dionaea に一致する SIP OPTIONS 応答を使います。実際の SSHTroll や Dionaea が提供する全機能を再現する仕様ではありません。固定した Nmap の判定と、通常のアプリケーション機能が共存することを確認しています。

| 接続先 | 構成 | アプリケーションを担当するもの |
| --- | --- | --- |
| HTTP | クライアント → HAProxy → 指定した HTTP バックエンド | 既存の Web アプリ。HAProxy は最初の SIP OPTIONS にだけ Lua の応答を返します。 |
| SSH | クライアント → 同梱の Dropbear | 起動した一般ユーザーの公開鍵認証、Unix シェル、コマンド実行、SFTP。識別文字列を鍵交換にも使用します。 |
| FTP | クライアント → 既存の ProFTPD | 現在のユーザー認証、ホーム、転送ポート、ファイル権限。設定で最初の 220 応答を変更します。 |

## インストール

リポジトリの `camouflage/downloads/service-camouflage_1.1.0_amd64.deb` をダウンロードし、保存先で実行します。

```sh
sudo apt install --no-remove ./service-camouflage_1.1.0_amd64.deb
```

APT が HAProxy、ProFTPD、OpenSSH の SFTP サブシステムなどの依存を解決します。`--no-remove` はインストールに既存パッケージの削除が必要な場合に停止します。このパッケージの設定は明示的に有効化します。依存先を新規インストールする場合のデーモン起動は、ディストリビューションのサービス管理設定に従います。

実行時の直接依存は `libc6`（同梱の Dropbear が使用）、`haproxy`（HTTP の TCP 中継と Lua）、`proftpd-core`（FTP サーバー）、`openssh-sftp-server`（SSH の SFTP サブシステム）です。公開鍵認証のみをビルド時に有効化し、不要になった `libcrypt1` へのバイナリ依存を除きました。Node.js、Rust、Python は `.deb` の依存にありません。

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

対象の仮想ホスト専用のディレクトリを用意し、通常モードで初期化します。管理用ディレクトリは ProFTPD が自動で読み込む `conf.d` の外に置きます。

```sh
sudo service-camouflage-ftp normal /etc/proftpd/shop-presentation
```

対象のサーバーまたは `<VirtualHost>` に次の行を加えます。ProFTPD は同じ範囲で先に現れる `ServerIdent` を採用するため、この行を既存の `ServerIdent` より前に置きます。既存の設定は通常モードに戻す際に使います。

```apache
Include /etc/proftpd/shop-presentation/presentation.conf
```

有効化するときは専用の include を切り替え、構文を確認してから ProFTPD に再読み込みさせます。

```sh
sudo service-camouflage-ftp active /etc/proftpd/shop-presentation
sudo proftpd -t && sudo systemctl reload proftpd
```

新しい接続には `220 Welcome to the ftp service` が返ります。元の挨拶に戻すときは `active` を `normal` に替えて同じ手順を実行します。ProFTPD 1.3.8c の2つの仮想ホストで、対象だけが切り替わり、既に認証済みの接続は再読み込み後も転送を続けられることを確認しました。対象は平文 FTP です。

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

対照として、`220` を含む行全体を同じ辞書に渡すと4段階とも一致しませんでした。HTTP の `Server` ヘッダーと SSH の識別文字列も、それぞれの公式辞書で別に確認しました。通常の SSH は Dropbear と判定され、偽装有効時の SSHTroll は一致なしでした。HTTP の参照バックエンドは有効・無効とも同じ `Server` ヘッダーを返し、どちらも一致なしでした。

再現にはテスト用の `recog_match`（Ruby gem `recog` 3.1.38）、固定した `ftp_banners.xml`、curl、Perl の Net::FTP、jq、ProFTPD と OpenSSL を使います。Recog は検証する端末で実行します。次の例では、ダウンロードした辞書がカレントディレクトリにあります。

```sh
PATH="$PATH:/usr/sbin" bash camouflage/native/tests/ftp-recog.sh \
  /usr "$HOME/ftp-recog-check" "$(command -v recog_match)" "$PWD/ftp_banners.xml"
```

`recognition.tsv` に応答本文・応答行の判定と照合エラー、`transfers.tsv` に実際の転送サイズと SHA-256 が残ります。サーバーの通常動作と製品判定を個別に確認できます。

## 検証した範囲

同じループバックの3ポートで、直接接続、偽装無効、有効、解除後の順に測定します。3サービスを同時に動かし、同じ Nmap と同じプローブデータベースで評価しました。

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
