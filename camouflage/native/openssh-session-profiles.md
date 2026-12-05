# Debian OpenSSH の識別コメントと旧版からの切り替え

現行の試験用セッションプログラムは、実際の OpenSSH 製品名と版を送り、識別行のコメント末尾に `SSHTroll` または `sshesame` を付けます。例えば Debian の標準設定では `SSH-2.0-OpenSSH_10.0p2 Debian-7+deb13u4 SSHTroll` です。全クライアントに同じ識別を提示します。この2本はソースから別途ビルドします。1.6.0 の配布済み `.deb` は標準の `VersionAddendum` を設定する方式です。

**旧版をすでに使っている場合**は、修正版を新しい出力先にビルドして試験用の `SshdSessionPath` を切り替えるか、Debian 標準の `/usr/lib/openssh/sshd-session` に戻します。ファイル名は旧版と同じです。設定を検査し、サイトの運用手順に従って対象のリスナーを再読み込みまたは再起動してください。新規接続で識別行の製品名が `OpenSSH` であることを確認します。接続中のクライアントは接続開始時に決定した動作を続けるため、修正を反映するには再接続します。

識別行の上限は改行を含めて255バイトです。コメントを付けると上限を超える場合は、管理者の設定を含む元の識別行をそのまま送ります。

## 対象と仕組み

検証対象は Debian 13 amd64 の `openssh-server`、パッケージ版 `1:10.0p1-7+deb13u4`（実行時は `OpenSSH_10.0p2`）です。接続は Debian の `/usr/sbin/sshd`、認証は同じパッケージの `/usr/lib/openssh/sshd-auth` が担当します。

グローバル設定 `SshdSessionPath` は各接続で起動するプログラムを選びます。選んだプログラムが送信した識別行を実際の鍵交換にも使うため、クライアントは通常どおりホスト鍵を照合できます。OpenSSH はこの設定を試験用としています。[OpenSSH の説明](https://github.com/openssh/openssh-portable/blob/V_10_0_P2/sshd_config.5#L1871-L1877)

OpenSSH クライアントはサーバーの製品名から `no-more-sessions@openssh.com` への対応を認識します。接続共有が無効なときは、この要求によりサーバーが同じ接続上で後続のセッションチャネルを拒否します。シェルを開かず転送だけを行う `ssh -N` でも、接続共有が無効なら同じ仕組みが働きます。利用者が多重化（`ControlMaster`）を有効にした接続では、意図した追加セッションを開けます。

## ビルド

Debian 13 amd64 の試験環境に `build-essential`、`dpkg-dev`、`patch` を用意し、APT で対応する `deb-src` を有効にします。リポジトリルートで次を実行し、試験用サーバーの版を確認してください。

```sh
dpkg-query -W -f='${Version} ${Architecture}\n' openssh-server
```

表示が `1:10.0p1-7+deb13u4 amd64` の使い捨てビルド環境で、対応するソースを準備します。以下は Debian 標準のビルド手順です。`nocheck` は Debian 自身のテスト一式を省きます。今回の実測では署名付きアーカイブと照合した同じソースを別の作業ディレクトリで Debian 用に構成し、後述の専用リスナーで鍵認証と SFTP を検証しました。

```sh
repo="$PWD"
build_root=$(mktemp -d)
version='1:10.0p1-7+deb13u4'
sudo apt-get build-dep "openssh=$version"
cd "$build_root"
apt-get source "openssh=$version"
cd openssh-10.0p1
DEB_BUILD_OPTIONS=nocheck dpkg-buildpackage -Tbuild-arch -j4
```

この版が APT 一覧にない場合は、Debian の署名付きソース一式をスナップショットから取得し、`dpkg-source -x openssh_10.0p1-7+deb13u4.dsc` で展開して同じ `build-arch` を実行します。[Debian のソース版](https://snapshot.debian.org/package/openssh/1%3A10.0p1-7%2Bdeb13u4/)

生成された `debian/build-deb` の設定とオブジェクトを再利用します。出力先は新しいディレクトリ名を指定します。

```sh
profiles="$build_root/session-profiles"
sh "$repo/camouflage/native/build-openssh-session-profiles.sh" \
  "$PWD/debian/build-deb" "$profiles"
```

出力は `sshd-session-sshtroll` と `sshd-session-sshesame` です。それぞれ Debian 標準の識別行（`DebianBanner` と `VersionAddendum` の指定を含む）の後に、空白1文字と固定のラベルを付けます。[ビルドスクリプト](build-openssh-session-profiles.sh) · [OpenSSH への変更](openssh-session-ident.patch)

## 隔離したリスナーで切り替える

まず一般ユーザーで動くループバック専用 `sshd` で、試験アカウント・登録済みホスト鍵によるログインと SFTP を確認します。設定と実行ファイルは他のユーザーが書き換えられない場所に置きます。その試験リスナーを停止し、同じユーザーで `config` を試験用設定の絶対パスに置き換えて実行してください。

```sh
config=/absolute/path/to/test/sshd_config
session="$profiles/sshd-session-sshtroll"
/usr/sbin/sshd -t -f "$config" -o "SshdSessionPath=$session" &&
  /usr/sbin/sshd -T -f "$config" -o "SshdSessionPath=$session" |
  awk '$1 == "listenaddress" || $1 == "port" || $1 == "sshdsessionpath" || $1 == "sshdauthpath" || $1 == "versionaddendum"'
```

表示された待受アドレスとポートが試験用であること、`sshd-session` が選んだ出力ファイル、`sshd-auth` が Debian の `/usr/lib/openssh/sshd-auth` であることを確認します。同じ設定でフォアグラウンド起動し、別の端末から通常の SSH コマンドと SFTP で接続してください。

```sh
/usr/sbin/sshd -D -e -f "$config" -o "SshdSessionPath=$session"
```

切り替えるときはこの試験プロセスを Ctrl+C で終了し、`session="$profiles/sshd-session-sshesame"` にして検査・起動を繰り返します。復元時は `session=/usr/lib/openssh/sshd-session` を指定し、同じポート・ホスト鍵・認証設定で新規接続を確認します。

## 旧版の測定記録（2026年12月3日）

以下の表と ZIP は、OpenSSH の製品名を `SSHTroll`・`sshesame` で置き換えていた旧版の記録です。実際の実装は全条件で OpenSSH でした。同じホスト鍵・ポートで、通常 → SSHTroll → 通常 → sshesame → 通常の順に試験リスナーを起動しました。

| 公開識別 | Nmap 7.992SVN の製品判定 | honeydet 1.7.0 の受信専用17件 | Recog 3.1.38 の SSH 辞書 |
| --- | --- | --- | --- |
| 通常・2回の復元後 | `OpenSSH` | 陰性 | 一致なし |
| `SSH-2.0-SSHTroll` | `SSHTroll ssh honeypot` | 陰性 | 一致なし |
| `SSH-2.0-sshesame` | `ssh`（製品名なし） | `sshesame-default-version`、`High` | 一致なし |

同じポートで honeydet の鍵交換を調べる別の10件（判定条件は8種類）も実行し、各回3件の完全な `SSH_MSG_KEXINIT` 応答と7件の再利用で全5回が陰性でした。

通常の OpenSSH クライアントは全5回で同じホスト鍵を照合し、鍵認証後にコマンドを実行しました。未登録のクライアント鍵と誤ったホスト鍵の指定は、それぞれ拒否されました。SFTP は前の段階で書いたデータを読み戻し、通常・各有効時には65,536バイト、2回の復元時には1,021バイトを書き込んで内容まで照合しました。サーバーが提示した鍵交換・暗号等の8つのリストは全5回で一致しました。

PR #3577 のオフライン比較も SSHTroll の変化を報告しました。入力は表と同じ Nmap の観測です。[検証データ・元の出力・チェックサム](../downloads/openssh-session-profiles_2026-12-03.zip)

### 旧版の識別名と認証済みシェルを比較した結果

同じ OpenSSH のポートとホスト鍵で、SSHTroll の公開識別とログインメッセージを別々に切り替えました。メッセージを表示する条件では `PrintMotd yes`、それ以外は `PrintMotd no` とし、Debian 13 の既存の `/etc/motd` を無編集で使いました。Nmap は認証前に接続先を観測します。もう一方の測定では、クライアントがホスト鍵を照合し、専用アカウントに鍵認証でログインして擬似端末（PTY）を要求しました。クライアントの標準出力に届いた対話シェルの表示を JSONL に記録し、SSHamble v0.5.1 の `analyze` でオフライン分類しました。

| 条件 | Nmap の製品名 | SSHamble の分類 |
| --- | --- | --- |
| 通常（メッセージなし） | OpenSSH | `session_unknown` |
| SSHTroll の識別名だけ | SSHTroll ssh honeypot | `session_unknown` |
| Debian のメッセージだけ | OpenSSH | `session_known_honeypots` |
| SSHTroll の識別名とメッセージ | SSHTroll ssh honeypot | `session_known_honeypots` |
| 通常に復元 | OpenSSH | `session_unknown` |

識別名とメッセージを有効にしても SSH と SFTP は使え、別の確認では同じ設定で 64 KiB を送受信し、復元後にも同じ内容を読み戻せました。標準の OpenSSH でもメッセージだけで SSHamble は陽性になりました。試験では PAM を無効にしています。PAM から同じメッセージを表示するサイトは通常時から陽性になり得ます。SSHamble 自身によるネットワーク収集、PTY を使わない接続、他のディストリビューションはこの比較の対象外です。[5条件の出力・測定方法・チェックサム](../downloads/openssh-dual-observer_2026-12-03.zip)

## 利用範囲

旧版の別のループバック試験では、同じ親デーモンに4回の設定再読み込みを行いました。最初から接続していた SSH シェルは毎回コマンドに応答し、新規接続は切り替え後の名前を受け取り、SFTP で同じファイルを読み戻せました。運用中の systemd サービスでの更新は未検証です。

親 `sshd`、`sshd-session`、`sshd-auth` が情報を受け渡す内部形式は、OpenSSH のビルドに依存します。試験には、インストール済みの親デーモンと同じアーキテクチャ、Debian の修正を適用した同じソース版、同じパッケージ向けビルド設定を使います。

<a id="openssh-upgrade-ci"></a>

## Debian 13 のセキュリティ更新を検証する

GitHub Actions の **Debian OpenSSH compatibility** は、Debian 13 amd64 の APT 候補版を毎日 04:23 UTC（日本時間 13:23）に検証する設定です。定時・手動実行には既定ブランチにワークフローが必要です。フォークでは **Actions** を有効にしてください。手動では **Actions → Debian OpenSSH compatibility → Run workflow** で対象ブランチを選びます。対象ファイルが変わる `master`・`feat/native-service-package` への push と、対象ファイルを変更するプルリクエストでも検査します。[ワークフローと対象パス](../../.github/workflows/debian-openssh.yml)

CI は Debian の署名済み APT 索引から `openssh-server` の候補版と対応するソースを取得します。パッケージ版が上がっても、Debian の変更を適用した `kex.c` の SHA-256 がレビュー済みの値と一致すれば、候補版の設定でビルドを続けます。値が変わった場合は `source-review-required` で停止します。`source.tsv` の版とハッシュを手がかりにソースの差分とパッチの適用箇所を調べてからレビュー済みの値を更新してください。[ビルド時の照合処理](ci/build-openssh-candidate.sh)

隔離したループバック上で、ホスト鍵の照合、公開鍵ログイン、誤った鍵の拒否、SFTP、セッション追加の制御を確認します。判定試験は7条件です。標準 OpenSSH で通常・ログインメッセージだけを表示・復元後の3条件、2本のセッションプログラムでメッセージの有無を各2条件ずつ測ります。

**配布候補の合格には、同じプログラム・同じ有効条件で2つの陽性が必要です。** OpenSSH の互換性とセッション制御を保ち、認証前に Nmap が SSH の honeypot 製品名を返し、認証後に SSHamble が対話シェルを `session_known_honeypots` と分類することが条件です。現行のコメント付き識別を Nmap が `OpenSSH` と判定する限り、ホスト鍵やセッション制御の検査に通っても偽装の目的は未達です。SSHamble は標準の Debian ログインメッセージだけでも陽性になり得ます。

固定した Nmap 辞書では、OpenSSH として正しく名乗るこのサーバーに適用できる SSH honeypot の製品判定がありません。3609行目の OpenSSH 規則が、条件の重なる3669行目の Kojoney 規則より先に一致します。他の2規則は先頭のソフトウェア名に Twisted または SSHTroll を必要とします。旧版の製品名置換で得た陽性は現在の合格条件に使えません。[OpenSSH 規則](https://github.com/nmap/nmap/blob/e8f62f2d0d392eec60c107dd46a5a37691560512/nmap-service-probes#L3609) · [Kojoney 規則](https://github.com/nmap/nmap/blob/e8f62f2d0d392eec60c107dd46a5a37691560512/nmap-service-probes#L3668-L3669) · [SSHTroll 規則](https://github.com/nmap/nmap/blob/e8f62f2d0d392eec60c107dd46a5a37691560512/nmap-service-probes#L3731)

実行ページの **Artifacts** で `openssh-evidence-<run>-<attempt>`（30日間）を取得できます。Nmap の製品判定が条件を満たさない場合も検証記録は残り、配布候補は生成されません。`openssh-candidate-<run>-<attempt>`（14日間）は全検査を通過した場合だけ取得できます。本番ホストへの配備は運用者が別途管理します。
