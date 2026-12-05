# Debian 13 amd64 向け Managed OpenSSH 1.0.0

専用の SSH 接続先に `SSH-2.0-SSHTroll` という識別名を持たせ、Debian の OpenSSH でコマンド実行と SFTP を提供するためのパッケージです。クライアント側には専用コマンド `ssh-managed`、サーバー側には接続を処理するセッションプログラムを追加します。Debian 標準の SSH コマンドと管理用の接続先は引き続き使えます。[English](README.md) · [バージョン 1.0.0 の配布先](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0)

**先にクライアントを登録してください。** 標準の OpenSSH クライアントは、この識別名のサーバーにログインできても、同じ接続で追加のセッションを開かせないための要求を省略します。専用のアドレスまたはポートを設け、そこに接続する人と自動ジョブの両方で `ssh-managed` を使ってください。登録できない端末には標準の OpenSSH 接続先を提供します。

## 対応バージョンとダウンロード

対象は Debian 13 amd64、Debian 版 OpenSSH `1:10.0p1-7+deb13u4` です。実行ファイルの表示は `OpenSSH_10.0p2` です。`dpkg --print-architecture`、クライアントでは `dpkg-query -W openssh-client`、サーバーでは `dpkg-query -W openssh-server` で確認できます。セッションプログラムと親プロセスの内部インターフェイスは Debian のビルドに依存します。

配布タグ `managed-openssh-v1.0.0` から次の 4 ファイルを同じディレクトリにダウンロードし、そこで `sha256sum -c SHA256SUMS` を実行してください。[リリースとダウンロード](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.0.0)

- [service-camouflage-openssh-client_1.0.0-1_amd64.deb](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-client_1.0.0-1_amd64.deb)
- [service-camouflage-openssh-server_1.0.0-1_amd64.deb](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-server_1.0.0-1_amd64.deb)
- [managed-openssh-evidence-1.0.0.zip](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip)
- [SHA256SUMS](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/SHA256SUMS)

## 1. クライアントを登録する

専用の接続先を使う端末やジョブ実行機にクライアントを追加します。

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.0.0-1_amd64.deb
```

管理用コンソールや認証済みの資産台帳からサーバーの**ホスト公開鍵**を取得し、その SHA-256 指紋を照合します。例の接続先なら `/etc/service-camouflage/managed-known-hosts` に `[managed.example.net]:2222` と照合済みの公開鍵を登録します。次の設定を別ファイル（例 `/etc/service-camouflage/managed-ssh.conf`）に置き、ホスト名、ポート、ユーザー名、クライアント鍵の絶対パスを実環境の値に置き換えてください。

```sshconfig
Host managed-site
    HostName managed.example.net
    Port 2222
    User site-user
    IdentityFile /absolute/path/to/provisioned-client-key
    IdentitiesOnly yes
    StrictHostKeyChecking yes
    UserKnownHostsFile /etc/service-camouflage/managed-known-hosts
    GlobalKnownHostsFile /dev/null
    ControlMaster no
    ControlPath none
    RequestNoMoreSessions yes
```

サーバーがまだ標準の OpenSSH を使っている段階で、各端末から有効な設定、コマンド実行、SFTP 転送を確認します。`sftp` には `-S` で専用クライアントを指定します。定期転送やポート転送専用のジョブも対象です。

```sh
config=/etc/service-camouflage/managed-ssh.conf
/usr/bin/ssh-managed -F "$config" -G managed-site |
  grep -E '^(hostname|port|requestnomoresessions|stricthostkeychecking|userknownhostsfile) '
/usr/bin/ssh-managed -F "$config" managed-site id
/usr/bin/sftp -F "$config" -S /usr/bin/ssh-managed managed-site
```

この設定の `ssh-managed` は最初のセッションを開いた後、サーバーに `no-more-sessions@openssh.com` を送ります。`-N` でも、セッションを一つも開かずに同じ要求を送ります。明示的に接続を共有するマスターは、後から別のセッションを開けるよう、この要求を省略します。今回扱うのはこの要求だけです。クライアント側の出力終了時に送る `eow@openssh.com` には従来どおり相手のソフトウェア識別名による条件があります。

## 2. 専用の接続先で有効にする

クライアント登録後、対象のサーバーにセッションプログラムを追加します。通常の管理接続を確保したまま、別のポートまたはアドレスで試してください。専用リスナーのホスト鍵、アカウント認証、SFTP を設定し、その構成を退避します。

```sh
sudo apt install --no-remove ./service-camouflage-openssh-server_1.0.0-1_amd64.deb
```

専用リスナーの `sshd_config` のグローバル設定に次を指定します。検証時は PAM を無効にし、標準の `/etc/motd` を変更せずに認証済みの対話ログインで表示しました。PAM を使う環境では、その環境で既に表示しているログインメッセージも確認してください。

```text
SshdSessionPath /usr/lib/service-camouflage/openssh/sshd-session-managed
VersionAddendum none
PrintMotd yes
```

リスナーは Debian 標準の `/usr/sbin/sshd`、認証は `/usr/lib/openssh/sshd-auth` を使います。次の例のパスを専用リスナーの設定ファイルに置き換え、接続先と有効な設定を確認してください。

```sh
config=/absolute/path/to/dedicated/sshd_config
sudo /usr/sbin/sshd -t -f "$config" &&
  sudo /usr/sbin/sshd -T -f "$config" |
  grep -E '^(listenaddress|port|sshdsessionpath|sshdauthpath|versionaddendum|printmotd) '
```

確認した専用リスナーを、そのサービスの手順で起動または再読み込みします。登録済みの端末から新しい接続を開き、ホスト鍵、コマンド実行、対話ログイン、SFTP を確認してから利用を広げます。接続中のセッションには接続時の動作が引き続き適用されます。

## 検証結果と復元

同じループバック接続先で、Nmap は専用セッションプログラムが有効なときに `SSHTroll ssh honeypot` と判定しました。SSHamble 0.5.1 の `analyze` には、ホスト鍵を照合してログインした実際の対話端末の出力を渡し、オフラインで分類しました。Debian 標準の MOTD を表示すると `session_known_honeypots` になり、両方を有効にした条件では二つの判定が同時に得られました。MOTD だけを表示した標準の OpenSSH でも SSHamble の判定は同じでした。対照・復元を含む 5 条件、異なる鍵の拒否、コマンド実行、SFTP 転送の記録を確認できます。[検証結果 ZIP](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip)

**復元はサーバー側が先です。** 専用リスナーに保存しておいた設定を戻すか、`SshdSessionPath /usr/lib/openssh/sshd-session` と従来の MOTD 設定に戻します。設定を検証して専用リスナーを再読み込みし、新しい接続で標準の識別名、ホスト鍵、コマンド実行、SFTP を確認します。既存のセッションを終了または再接続し、標準への復元を確認してから、専用クライアントの指定とパッケージを外してください。

Debian のセキュリティ更新でも、先に標準セッションプログラムへ戻し、新規ログインを確認してから、専用パッケージの取り外しと Debian 側の更新を進めます。更新後の Debian ビルドに対応する専用パッケージが検証されるまでは標準の OpenSSH を使ってください。

GitHub Actions は毎日、Debian の署名済み索引で対象版を確認します。版やソースが変わるとレビューを要求して停止します。対応版ではソースから両方をビルドし、5条件の試験を通った実行ファイルと、実際の `.deb` に入ったバイト列が一致することを検証します。[ビルドと試験](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
