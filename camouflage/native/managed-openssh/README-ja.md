# Debian 13 amd64 向け Managed OpenSSH 1.0.0

[English](README.md)

OpenSSH でコマンド実行と SFTP を使いながら、Nmap には `SSHTroll ssh honeypot` と判定させるためのパッケージです。**偽装を有効にする前に、その接続先を使うすべての端末とジョブに専用クライアントを導入してください。** 標準の SSH クライアントはログインできても、同じ接続で追加セッションを禁止する要求を送りません。

## 対応版を確認してダウンロードする

両端で `dpkg --print-architecture`、クライアントで `dpkg-query -W openssh-client`、サーバーで `dpkg-query -W openssh-server` を実行します。対象は `amd64`、Debian パッケージ版 `1:10.0p1-7+deb13u4`（OpenSSH の表示は `10.0p2`）です。

タグ `managed-openssh-v1.0.0` の次の 4 ファイルを同じディレクトリに保存します。そこで `sha256sum -c SHA256SUMS` を実行し、3 件とも `OK` になることを確認してください。

- [クライアント用パッケージ（.deb）](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-client_1.0.0-1_amd64.deb)
- [サーバー用パッケージ（.deb）](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/service-camouflage-openssh-server_1.0.0-1_amd64.deb)
- [検証結果（.zip）](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/managed-openssh-evidence-1.0.0.zip)
- [チェックサム（SHA256SUMS）](https://raw.githubusercontent.com/thinksyncs/nmap/managed-openssh-v1.0.0/camouflage/downloads/managed-openssh-1.0.0/SHA256SUMS)

## 1. クライアントを登録する

まず専用のアドレスまたはポートで、標準の OpenSSH に接続できる状態を用意します。普段の管理用接続先は確保してください。専用の接続先を使うすべての端末にクライアントを追加します。SFTP やポート転送の自動ジョブも対象です。

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.0.0-1_amd64.deb
sudo mkdir -p /etc/service-camouflage
```

管理コンソールや認証済みの資産台帳からサーバーのホスト公開鍵を取得し、SHA-256 指紋を照合します。例の接続先なら `/etc/service-camouflage/managed-known-hosts` に `[managed.example.net]:2222` と照合済み公開鍵を空白で区切って 1 行で記入します。

次を `/etc/service-camouflage/managed-ssh.conf` に保存します。接続先、ユーザー名、クライアント秘密鍵の絶対パスを実環境に合わせてください。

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

サーバーが標準の OpenSSH を使っている間に、`-G` の出力が `requestnomoresessions yes` であることを確認します。`id` を実行し、SFTP の `get` で読み取り可能なファイルを取得します。切り替え後も同じコマンドで接続します。

```sh
config=/etc/service-camouflage/managed-ssh.conf
ssh-managed -F "$config" -G managed-site | grep '^requestnomoresessions '
ssh-managed -F "$config" managed-site id
sftp -F "$config" -S /usr/bin/ssh-managed managed-site
```

## 2. 専用の接続先を切り替える

サーバーで専用リスナーの設定を退避し、セッションプログラムを追加します。リスナーと認証には Debian 標準の `/usr/sbin/sshd` と `/usr/lib/openssh/sshd-auth` を使います。

```sh
sudo apt install --no-remove ./service-camouflage-openssh-server_1.0.0-1_amd64.deb
```

専用リスナーの `sshd_config` のグローバル設定に次の値を指定します。

```text
SshdSessionPath /usr/lib/service-camouflage/openssh/sshd-session-managed
VersionAddendum none
PrintMotd yes
```

下のパスを専用リスナーの設定ファイルに置き換えます。アドレス、ポート、両プログラムのパスを確認し、検証が通ったら**専用リスナーだけ**を普段のサービス管理手順で再読み込みします。新しい接続で `id`、対話ログイン、SFTP を確認してください。

```sh
config=/absolute/path/to/dedicated/sshd_config
sudo /usr/sbin/sshd -t -f "$config" &&
  sudo /usr/sbin/sshd -T -f "$config" |
  grep -E '^(listenaddress|port|sshdsessionpath|sshdauthpath|versionaddendum|printmotd) '
```

## 3. 元に戻す・Debian を更新する

退避したサーバー設定を戻し、MOTD と標準のセッションプログラム `/usr/lib/openssh/sshd-session` を復元します。設定を検証し、専用リスナーを再読み込みします。ホスト鍵を照合して**新規に**ログインし、SFTP 転送を確認してください。接続中のセッションには開始時の設定が適用されるため、それらを終了してから専用パッケージとクライアント設定を外します。

Debian のセキュリティ更新時も先に同じ手順で標準の OpenSSH に戻します。旧版に依存する専用パッケージを外して予定どおり Debian を更新し、更新後の版に対応する専用パッケージが検証されるまでは標準の OpenSSH を使います。

## 検証で確認したこと

同じループバック接続先で、Nmap は専用セッションプログラムを `SSHTroll ssh honeypot` と判定しました。さらに `PrintMotd yes` を設定し、**認証済みの対話ログイン**の記録を SSHamble 0.5.1 の `analyze` に渡すと、オフラインで `session_known_honeypots` に分類されました。同じ Debian 標準の `/etc/motd` を表示した標準の OpenSSH でも、SSHamble の分類は同じでした。検証時は PAM を無効にしています。PAM を使う環境では既にこのメッセージが表示される場合があります。

登録済みクライアントは、通常のコマンド実行時とセッションを開かない `-N` 接続時に `no-more-sessions@openssh.com` を送信しました。明示的に多重化した接続は追加セッションを許可します。出力終了を通知する別の拡張 `eow@openssh.com` は従来どおり相手の識別名に依存します。検証 ZIP には 5 条件の結果、SSH・SFTP の記録、不正なクライアント鍵と不一致のホスト鍵の拒否結果があります。 [Debian 版のビルド・検証履歴](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
