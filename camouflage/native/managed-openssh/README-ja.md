# Debian 13 amd64 向け Managed OpenSSH 1.1.1

[English](README.md)

OpenSSH でコマンド実行と SFTP を使いながら、Nmap には `SSHTroll ssh honeypot` と判定させるためのパッケージです。**偽装を有効にする前に、その接続先を使うすべての端末とジョブに専用クライアントを導入してください。** 標準の SSH クライアントはログインできても、同じ接続で追加セッションを禁止する要求を送りません。

## 対応版を確認してダウンロードする

両端で `dpkg --print-architecture`、クライアントで `dpkg-query -W openssh-client`、サーバーで `dpkg-query -W openssh-server` を実行します。対象は Debian 13 の `amd64` です。このリリースで専用プログラムを検証した Debian 版は `1:10.0p1-7+deb13u4`（OpenSSH の表示は `10.0p2`）です。版が変わっても Debian のセキュリティ更新を適用できます。

[Managed OpenSSH 1.1.1](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.1.1) の次の 5 ファイルを同じディレクトリに保存します。そこで `sha256sum -c SHA256SUMS` を実行し、すべて `OK` になることを確認してください。

- [クライアント用パッケージ（.deb）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-client_1.1.1-1_amd64.deb)
- [サーバー用パッケージ（.deb）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-server_1.1.1-1_amd64.deb)
- [検証結果（.zip）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/managed-openssh-evidence-1.1.1.zip)
- [導入済みサーバーの更新テスト記録](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log)
- [チェックサム（SHA256SUMS）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/SHA256SUMS)

## 導入済みのパッケージを更新する

1.1.0 と 1.0.0 のどちらからでも直接更新できます。1.1.1 では、ファイルの検証後に Debian パッケージの版を再確認します。また、照会結果を予定の長さまで受け取っても、末尾で読み取りエラーが起きた場合は検証失敗として扱います。

[Service Camouflage MCP 0.1.0](../../mcp/README-ja.md) は 1.1.0 のハッシュ値だけを登録しているため、1.1.1 では `next_session` の予測が `unknown` になります。

まず、普段の管理用接続先に新規ログインできることを確認してください。登録済みの各クライアントを先に、次に専用サーバーを更新します。両方のパッケージを入れているマシンでは、2 ファイルを同じ APT コマンドに指定してください。

**クライアント**

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.1.1-1_amd64.deb
```

**サーバー**

```sh
sudo apt install --no-remove ./service-camouflage-openssh-server_1.1.1-1_amd64.deb
```

**クライアントとサーバーを兼ねるマシン**

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.1.1-1_amd64.deb \
  ./service-camouflage-openssh-server_1.1.1-1_amd64.deb
```

これまでの `ssh-managed`、`SshdSessionPath`、ホスト鍵の設定を引き続き使います。未登録の場合は、Debian が `sshd` を更新したときに自動で再読み込みできるよう、[専用リスナーを登録](#専用リスナーを更新対象に登録する)します。専用の接続先に新しくログインし、SFTP でファイルを転送してください。Debian の OpenSSH がすでに更新されている場合は、[次回からの Debian 更新](#次回からの-debian-更新)を確認してください。

## 1. クライアントを登録する

まず専用のアドレスまたはポートで、標準の OpenSSH に接続できる状態を用意します。普段の管理用接続先は確保してください。専用の接続先を使うすべての端末にクライアントを追加します。SFTP やポート転送の自動ジョブも対象です。

```sh
sudo apt install --no-remove ./service-camouflage-openssh-client_1.1.1-1_amd64.deb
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
sudo apt install --no-remove ./service-camouflage-openssh-server_1.1.1-1_amd64.deb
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
  grep -Ei '^(listenaddress|port|sshdsessionpath|sshdauthpath|versionaddendum|printmotd) '
```

## 専用リスナーを更新対象に登録する

専用リスナーごとに一度だけ登録します。`/etc` 以下に root 所有の専用設定を用意し、リスナーの起動時に絶対パスで指定します（例は `/usr/sbin/sshd -f /etc/service-camouflage/sshd_config`）。ポートや鍵などの設定は専用設定ファイルに記入します。更新時に認識できる起動オプションは `-f` のほか `-4`、`-6`、`-D`、`-e`、`-q` です。専用リスナーには `/run` 以下の固有の PID ファイルを割り当てます。普段の管理用 SSH は、独自の設定と PID ファイルで実行します。

1. 専用設定に `PidFile /run/service-camouflage-sshd.pid` を指定します。既に専用の PID ファイルを使っていれば、そのまま使えます。次の設定パスを実環境に合わせ、設定が有効で、意図した PID ファイルが表示されることを確認します。

   ```sh
   config=/etc/service-camouflage/sshd_config
   sudo /usr/sbin/sshd -t -f "$config" &&
     sudo /usr/sbin/sshd -T -f "$config" | grep -i '^pidfile '
   ```

2. PID ファイルを変更した場合は、普段のサービス管理手順で専用リスナーを再読み込みします。PID ファイルができたことを確認し、新規接続を試します。
3. `sudo mkdir -p /etc/service-camouflage` を実行し、`sudoedit /etc/service-camouflage/managed-sshd-listeners` で専用設定の絶対パスを 1 行に 1 つ記入します。一覧、設定、PID ファイルとそれぞれの親ディレクトリには、シンボリックリンクを含まない実体のパスを使い、root 所有で root だけが書き込めるようにします。
4. 登録後に次のコマンドを一度実行します。1 行目は、移行と同時に Debian の SSH も更新した場合など、旧版が動き続けているリスナーを再読み込みします。2 行目で登録状態を確認します。

   ```sh
   sudo /usr/lib/service-camouflage/openssh/refresh-listeners --reload &&
     sudo /usr/lib/service-camouflage/openssh/refresh-listeners --check
   ```

OpenSSH の更新時に Debian のトリガーが登録済みの稼働中のリスナーを再読み込みし、新規接続に使うリスナーとセッションプログラムの版がそろいます。停止中のリスナーは停止したままです。PID ファイルが見つからないと `--check` が報告するため、サービス管理ツールで稼働状態を確認してください。再読み込みでエラーが出ても Debian の更新は完了できます。表示された登録内容を修正し、上記の 2 コマンドを再実行してください。

## 次回からの Debian 更新

1.1.1 への移行後は、専用パッケージをインストールしたまま、普段の方法で Debian の OpenSSH を更新できます。新しい接続には専用の接続先のアドレス、ポート、鍵、認証設定が使われます。サーバー側の Debian 版が検証済みのものと異なると、標準のセッションプログラムが起動し、古い専用プログラムの使用が止まります。

クライアント側の Debian 版が変わると、`ssh-managed` は接続前に終了します。相手がまだ偽装中の場合に、追加セッションを禁止する保護を維持するためです。管理作業には、普段の管理用接続先とそのホスト鍵を検証する設定で、標準の SSH・SFTP を使えます。`ssh-managed` を使うジョブの再開には、新しい Debian 版に対応したクライアントが必要です。対応版が公開されたら各クライアントを先に、次にサーバーを更新し、新規ログインと SFTP 転送を確認します。

## 専用設定を解除する

専用設定を解除するときは、`/etc/service-camouflage/managed-sshd-listeners` から対象の設定パスの行を削除します。以降の Debian 更新で、このリスナーが自動再読み込みの対象から外れます。退避したサーバー設定を戻し、MOTD と標準のセッションプログラム `/usr/lib/openssh/sshd-session` を復元します。設定を検証し、専用リスナーを再読み込みします。ホスト鍵を照合して**新規に**ログインし、SFTP 転送を確認してください。接続中のセッションには開始時の設定が適用されるため、それらを終了してから専用パッケージとクライアント設定を外します。

## 検証で確認したこと

導入済みサーバーの更新テストには、Debian が署名して配布するパッケージを使用します。同じ接続先で安定版の OpenSSH `1:10.0p1-7+deb13u4` から、より新しい `trixie-backports` 版に更新します。これで実際の版変更を検証できます。今後提供される安定版のセキュリティ更新では、版ごとに専用プログラムを検証してから偽装を再開します。[更新テスト記録](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log)

同じループバック接続先で、Nmap は専用セッションプログラムを `SSHTroll ssh honeypot` と判定しました。さらに `PrintMotd yes` を設定し、**認証済みの対話ログイン**の記録を SSHamble 0.5.1 の `analyze` に渡すと、オフラインで `session_known_honeypots` に分類されました。同じ Debian 標準の `/etc/motd` を表示した標準の OpenSSH でも、SSHamble の分類は同じでした。検証時は PAM を無効にしています。PAM を使う環境では既にこのメッセージが表示される場合があります。

登録済みクライアントは、通常のコマンド実行時とセッションを開かない `-N` 接続時に `no-more-sessions@openssh.com` を送信しました。明示的に多重化した接続は追加セッションを許可します。出力終了を通知する別の拡張 `eow@openssh.com` は従来どおり相手の識別名に依存します。検証 ZIP には 5 条件の結果、SSH・SFTP の記録、不正なクライアント鍵と不一致のホスト鍵の拒否結果があります。 [Debian 版のビルド・検証履歴](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
