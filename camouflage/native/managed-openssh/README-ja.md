# Debian 13 amd64 向け Managed OpenSSH 1.1.1

[English](README.md)

1.1.1 の試験では、SSH のコマンド実行と SFTP が成功し、Nmap はサーバーを `SSHTroll ssh honeypot` と判定しました。実際の攻撃が減るかは未検証です。

## 導入前の確認

- **管理用の接続先を残せますか？** 普段の接続先に新規ログインできることを確認し、その設定は維持します。専用の接続先には別のアドレスかポートを使います。唯一の管理経路を残せない場合は、導入を見送ってください。
- **すべての端末と自動ジョブを管理できますか？** 専用の接続先を使う端末とジョブを一覧にし、設定を保存します。SFTP やポート転送のジョブも含め、先に専用クライアントに切り替えます。標準クライアントはログインできても、追加セッションを禁止する要求を送らない場合があります。
- **ジョブが停止しても復旧を待てますか？** Debian の更新でクライアントの版が変わると、対応版が出るまで `ssh-managed` を使うジョブが止まります。中断できないバックアップには、検証済みの別経路を確保してください。Debian のセキュリティ更新は継続します。

## 対応版を確認してダウンロードする

Debian 13 の両端で `dpkg --print-architecture`、クライアントで `dpkg-query -W openssh-client`、サーバーで `dpkg-query -W openssh-server` を実行します。偽装を有効にできるのは `amd64` の `1:10.0p1-7+deb13u4`（OpenSSH の表示は `10.0p2`）です。版が異なる場合は[次回からの Debian 更新](#次回からの-debian-更新)を確認してください。

[Managed OpenSSH 1.1.1](https://github.com/thinksyncs/nmap/releases/tag/managed-openssh-v1.1.1) の次の 5 ファイルを同じディレクトリに保存します。そこで `sha256sum -c SHA256SUMS` を実行し、すべて `OK` になることを確認してください。

- [クライアント用パッケージ（.deb）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-client_1.1.1-1_amd64.deb)
- [サーバー用パッケージ（.deb）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/service-camouflage-openssh-server_1.1.1-1_amd64.deb)
- [検証結果（.zip）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/managed-openssh-evidence-1.1.1.zip)
- [導入済みサーバーの更新テスト記録](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log)
- [チェックサム（SHA256SUMS）](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/SHA256SUMS)

初めて導入する場合は[クライアントの登録](#1-クライアントを登録する)から始めます。

## 導入済みのパッケージを更新する

1.1.0 と 1.0.0 のどちらからでも直接更新できます。1.1.1 では、ファイルの検証後に Debian パッケージの版を再確認します。また、照会結果を予定の長さまで受け取っても、末尾で読み取りエラーが起きた場合は検証失敗として扱います。

MCP 0.1.0 は 1.1.1 で `next_session` が `unknown` になります。[MCP 0.2.0 のソース版](../../mcp/README-ja.md#debian-更新後にジョブの実行端末を確認する)は 1.1.0 と 1.1.1 の両方に対応し、ジョブの実行端末で `service-camouflage-mcp --check-ssh-client` を使えます。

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

専用のアドレスまたはポートで標準の OpenSSH に接続できる状態を用意し、[設定と PID ファイルの要件](#専用リスナーを更新対象に登録する)を確認します。専用の接続先を使う各端末で次を実行します。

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

専用パッケージは残したまま、普段の方法で Debian を更新します。更新後は両端を個別に確認してください。

定期ジョブには、実行ユーザーで[クライアントの事前確認](../../mcp/README-ja.md#debian-更新後にジョブの実行端末を確認する)を行えます。確認できないときにジョブを止める場合は、一般ユーザーで動く systemd サービスの `[Service]` に `ExecStartPre=/usr/bin/service-camouflage-mcp --check-ssh-client` を指定します。まず業務に影響しないジョブで試し、サービスの失敗と最後に転送が成功した時刻を別々に監視してください。

| OpenSSH の版が変わった場所 | 挙動と確認方法 |
| --- | --- |
| サーバー | Debian 標準のセッションプログラムの起動を試みます。[登録したリスナー](#専用リスナーを更新対象に登録する)を確認し、新規ログインを試してください。既存の接続が続いていても、新しい接続に失敗することがあります。 |
| クライアント | インストール内容を検証できないと `ssh-managed` は接続前に終了します。失敗と実行遅延の両方を監視し、標準エラーに `no qualified managed client` が出ているか確認します。終了コード 255 は他の原因でも返ります。 |

**専用の接続先に標準 SSH で自動再試行しないでください。** サーバー側が引き続き専用クライアントを必要とする場合があります。管理作業には普段の接続先と、ホスト鍵を検証する従来の設定を使います。

1. 最後に成功した日時と、作成できなかったバックアップを記録します。両端の Debian パッケージの版を確認します。版が変わった場合は、対応版の公開後にクライアントから順に更新します。
2. 新規ログインと SFTP 転送を確認します。定期実行と同じアカウントでテスト用のジョブを実行し、転送先のファイルを確認します。
3. 二重実行を避けるため、再実行前に不足分を照合します。次の定期実行が完了し、想定どおりの出力が得られることを確認します。

## 専用設定を解除する

1. 管理用の接続を確認し、`/etc/service-camouflage/managed-sshd-listeners` から対象の設定パスだけを削除します。退避したサーバー設定を戻し、MOTD と標準のセッションプログラム `/usr/lib/openssh/sshd-session` を復元します。設定を検証し、専用リスナーを再読み込みします。
2. クライアントとジョブの設定を元に戻します。ホスト鍵を照合して**新規に**ログインし、SFTP 転送と定期ジョブを確認します。既存の専用セッションが終了するのを待ちます。
3. そのマシンで他のリスナーやジョブが使っていないことを確認し、`apt-get -s remove service-camouflage-openssh-client` または `apt-get -s remove service-camouflage-openssh-server` で削除対象を確認します。意図したパッケージだけが対象なら、先頭に `sudo` を付けて `-s` を外し、実行します。管理用のログインと次のジョブの出力を再確認します。

## 検証で確認したこと

[更新テスト](https://github.com/thinksyncs/nmap/releases/download/managed-openssh-v1.1.1/installed-upgrade.log)では Debian 安定版から `trixie-backports` 版へ更新しても、既存の接続は維持されました。専用クライアントは設計どおり停止し、更新後の新規接続と SFTP は Debian 標準クライアントで確認しました。新しい Debian 版には個別の検証が必要です。

同じループバック接続先で、Nmap は専用セッションプログラムを `SSHTroll ssh honeypot` と判定しました。さらに `PrintMotd yes` を設定し、**認証済みの対話ログイン**の記録を SSHamble 0.5.1 の `analyze` に渡すと、オフラインで `session_known_honeypots` に分類されました。同じ Debian 標準の `/etc/motd` を表示した標準の OpenSSH でも、SSHamble の分類は同じでした。検証時は PAM を無効にしています。PAM を使う環境では既にこのメッセージが表示される場合があります。

通常のコマンド実行時とセッションを開かない `-N` 接続時に、登録済みクライアントが `no-more-sessions@openssh.com` を送り、サーバーが受け取ったことをログで確認しました。要求後に追加セッションを開く試験はしていません。明示的に多重化した接続は追加セッションを許可します。出力終了を通知する別の拡張 `eow@openssh.com` は従来どおり相手の識別名に依存します。検証 ZIP には 5 条件の結果、SSH・SFTP の記録、不正なクライアント鍵と不一致のホスト鍵の拒否結果があります。[Debian 版のビルド・検証履歴](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)
