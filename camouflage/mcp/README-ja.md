# Service Camouflage の読み取り専用 MCP

[English](README.md)

定期ジョブが使う `ssh-managed` が検証済みの版と一致するか確認できます。**Service Camouflage MCP 0.2.0** は Debian 13 amd64 の Managed OpenSSH 1.1.0 と 1.1.1 に対応します。確認に MCP クライアントは不要です。ネットワーク接続や SSH 設定の変更は行いません。

## 0.2.0 を導入・更新する

**ジョブを実行する端末**に導入します。既存の OpenSSH パッケージやサービスは変更しません。遠隔サーバーを1台だけ管理している場合は、普段の管理用ログインを確保してください。事前確認の結果でバックアップを止める設定は、まず業務に影響しないジョブで試してください。

1. [0.2.0 のリリース](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.2.0)から [Debian パッケージ](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/service-camouflage-mcp_0.2.0-1_amd64.deb)、[SHA256SUMS](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/SHA256SUMS)、[検証記録](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/verification.txt)、[署名付きビルド証明](https://github.com/thinksyncs/nmap/releases/download/service-mcp-v0.2.0/provenance.jsonl)の4ファイルを同じフォルダーに保存します。
2. ターミナルでそのフォルダーを開きます。最新の [GitHub CLI](https://cli.github.com/) でパッケージとチェックサム一覧の署名付きビルド証明を検証し、ファイルのチェックサムも照合します。すべて成功した場合だけインストールに進みます。

```sh
deb=service-camouflage-mcp_0.2.0-1_amd64.deb
gh attestation verify "./$deb" --bundle provenance.jsonl --repo thinksyncs/nmap \
  --signer-workflow thinksyncs/nmap/.github/workflows/service-mcp.yml \
  --source-ref refs/tags/service-mcp-v0.2.0 &&
gh attestation verify SHA256SUMS --bundle provenance.jsonl --repo thinksyncs/nmap \
  --signer-workflow thinksyncs/nmap/.github/workflows/service-mcp.yml \
  --source-ref refs/tags/service-mcp-v0.2.0 &&
sha256sum -c SHA256SUMS &&
sudo apt install --no-remove "./$deb"
```

## Debian 更新後にジョブの実行端末を確認する

初回導入直後と更新のたびに、普段ジョブを動かす一般ユーザーで **sudo を付けずに** 次を実行します。判定、理由、確認できた版を JSON で1件出力します。

```sh
/usr/bin/service-camouflage-mcp --check-ssh-client
```

| 終了コード | 判定 | 次にすること |
| --- | --- | --- |
| 0 | `managed_eligible` | この端末の版とファイルは一致しています。新規接続と、次のジョブの出力を確認します。 |
| 1 | `would_stop` | 専用クライアントは接続前に停止する見込みです。`selector_reason` で Debian 版の変更かファイルの不一致かを確認します。セキュリティ更新は維持してください。 |
| 2 | `unknown` | パッケージの有無、権限、更新中かどうかを確認し、dpkg の処理後に再確認します。起動方法や権限のエラーでも 2 を返し、標準エラーに理由を表示します。 |

接続を受けるだけのサーバーで `managed_client_package_absent` と表示されたら、送信元の端末で確認してください。[旧版 MCP 0.1.0](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.1.0) は 1.1.0 のサーバーだけに対応し、クライアント確認機能はありません。

**ジョブが停止した場合**に備え、終了コードが 0 以外ならスケジューラーから通知するよう設定します。最後に転送できた日時を記録し、標準クライアントでの自動再試行は避けてください。原因を解消するか、更新後の Debian 版に対応する専用クライアントを待ちます。判定が 0 に戻ったら新規ログインと SFTP 転送を試し、転送先と実行記録を照合して不足分だけを再実行します。次の定期実行の出力も確認してください。このコマンド自体は接続も通知も行いません。[復旧と未実行分の確認](../native/managed-openssh/README-ja.md#次回からの-debian-更新)

## MCP クライアントから使う

既存の MCP 設定を保存してから次の設定を追加します。`mcpServers` がすでにある場合は、その中に `service-camouflage` の項目だけを追加します。一般ユーザーで MCP クライアントを再起動してください。MCP サーバーは root、set-ID、特権を持つプロセスでの起動を拒否します。常駐サービスや sudo ルールは登録しません。

```json
{
  "mcpServers": {
    "service-camouflage": {
      "command": "/usr/bin/service-camouflage-mcp",
      "args": []
    }
  }
}
```

例えば「このサーバーで最後に観測した SSH ワーカーはどれ？ 追加セッションの制限はどの版で検証した？」と質問できます。ツールの引数は `{"service":"ssh"}` の形式です。指定できるのは `http`、`https`、`ssh`、`ftp` です。

| ツール | 結果の読み方 |
| --- | --- |
| `get_service_status` | SSH の `local_client` は上のコマンドと同じ判定です。`observed_sessions` は直近の実測、`next_session` は専用のセレクターを使うサーバーで次の接続時に起動を試みるプログラムの予測です。HTTP・HTTPS・FTP の実機モードは `unknown` です。 |
| `get_verification_results` | 検証した版・日時・結果・出典を返します。公開試験から30日を超えると `stale` になります。この端末の SSH サーバーファイルが検証版と一致しても、接続元のクライアントや個別の接続保護は確認できないため、`current_host_protections` は `unverified` です。 |

更新後にサーバーが `stock_fallback`、クライアントが `would_stop` になることがあります。サーバーは Debian 標準のプログラムの起動を試みます。起動の成否は別途確認してください。SSH の公開試験結果は認識したサーバーの版に合わせて表示します。版が不明な場合は最新の同梱記録を参考として示し、実機との一致は未確認とします。

## 削除して元の設定に戻す

1. systemd で事前確認を追加した場合は、保存しておいたサービス設定を戻すか、追加した `ExecStartPre` の行だけを外します。システムサービスの場合は `sudo systemctl daemon-reload` を実行します。スケジューラーや観測用の設定も追加した分だけ戻します。クライアントの適合を確認できるまで、対象ジョブは停止したままにします。
2. 保存しておいた MCP 設定を戻すか、`service-camouflage` の項目だけを外し、MCP クライアントを再起動します。
3. `apt-get -s remove service-camouflage-mcp` で削除対象を確認します。意図したパッケージだけなら `sudo apt remove service-camouflage-mcp` を実行します。管理用の新規ログインを確認し、ジョブを再開できたら次の実行結果を確認します。

お問い合わせは[サポート用コミットの公開コメント欄](https://github.com/thinksyncs/nmap/commit/0f945cadd2b5ee9792a096f2b3b297a5abc035d3#comments)へ。パッケージの版、終了コード、`selector_reason` を添えてください。ホスト名、鍵、認証情報、設定ファイルの原文は投稿しないでください。

## ソースからビルドする場合

Linux 上で Go 1.23 以上、Bash、`dpkg-deb` を用意し、`camouflage/mcp` で実行します。Go の標準ライブラリのみを使います。署名付きのビルド証明は公開した配布物に対するもので、手元でのビルド結果とは異なる場合があります。

```sh
go test -buildvcs=false ./... &&
bash package.sh ./dist &&
sudo apt install --no-remove ./dist/service-camouflage-mcp_0.2.0-1_amd64.deb
```

## 稼働中の SSH ワーカーを観測する（任意）

管理者が登録済みの専用リスナーを一つ選び、その時点で動いている子プロセスの実行ファイルを確認します。観測用スクリプトは指定 PID が Debian のリスナーであることと、専用設定が `/etc/service-camouflage/managed-sshd-listeners` に登録済みであることを照合します。SSH ログインや鍵の読み取りは行いません。

ワーカー数の閲覧を許可する既存の専用グループを選び、通常のアカウント管理手順で MCP 実行ユーザーをそのグループに登録します。OS 起動後に、管理者が以下の保存先を用意してください。setgid ビットにより、新しい記録も同じグループに属します。グループ名と数値は、実際のグループおよびサービス管理ツールで確認した専用リスナーの PID に置き換えます。観測を MCP から呼び出す機能はなく、自動実行も設定されません。

```sh
sudo install -d -o root -g service-mcp-readers -m 2750 /run/service-camouflage-mcp
listener_pid=12345
sudo /bin/bash /usr/share/service-camouflage-mcp/examples/observe-ssh "$listener_pid"
```

観測結果は root 所有の `/run/service-camouflage-mcp/ssh.json`（0640）に保存され、再観測すると置き換わります。MCP は、同じ起動中の OS・同じ PID・同じプロセス開始時刻で、観測から60秒以内の結果を使います。専用・標準・混在を区別し、子プロセスがない、識別できない、記録が古い場合などは理由付きで `unknown` を返します。件数は、表示された `listener_pid` で `observed_at` の時点に観測したワーカー数です。認証済みの利用者数は集計しません。
