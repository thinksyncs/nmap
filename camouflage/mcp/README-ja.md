# Service Camouflage の読み取り専用 MCP

[English](README.md)

Debian 13 amd64 で、定期ジョブが使う `ssh-managed` が検証済みの版と一致するか確認できます。MCP 経由でも同じ結果を照会できます。通信は標準入出力だけです。ネットワーク接続、外部コマンドの実行、SSH 設定の変更は行いません。

## Debian 更新後にジョブの実行端末を確認する

**このソースの 0.2.0** は Managed OpenSSH 1.1.0 と 1.1.1 に対応します。[旧版 0.1.0](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.1.0) は 1.1.0 のサーバーだけに対応し、クライアントの確認機能はありません。0.2.0 をビルドする場合は Linux 上で Go 1.23 以上、Bash、`dpkg-deb` を用意し、`camouflage/mcp` で次を実行します。Go の標準ライブラリのみを使います。

```sh
go test -buildvcs=false ./...
bash package.sh ./dist
sudo apt install --no-remove ./dist/service-camouflage-mcp_0.2.0-1_amd64.deb
```

**ジョブを実行する端末**で、普段そのジョブを動かす一般ユーザーとして次を実行します。MCP クライアントは不要です。判定、理由、確認できた版を JSON で1件出力します。

```sh
/usr/bin/service-camouflage-mcp --check-ssh-client
```

| 終了コード | 判定 | 次にすること |
| --- | --- | --- |
| 0 | `managed_eligible` | この端末の版とファイルは一致しています。新規接続と、次のジョブの出力を確認します。 |
| 1 | `would_stop` | 専用クライアントは接続前に停止する見込みです。`selector_reason` で Debian 版の変更かファイルの不一致かを確認します。セキュリティ更新は維持してください。 |
| 2 | `unknown` | パッケージの有無、権限、更新中かどうかを確認し、dpkg の処理後に再確認します。起動方法や権限のエラーでも 2 を返し、標準エラーに理由を表示します。 |

スケジューラーで終了コードが 0 以外なら通知するよう設定してください。この確認は1回で終了します。接続、認証、バックアップ完了の成否はジョブの実行記録と転送先で別途確認します。失敗時に標準クライアントで自動再試行しないでください。[復旧と未実行分の確認](../native/managed-openssh/README-ja.md#次回からの-debian-更新)

## MCP クライアントから使う

MCP クライアントに以下を登録します。**クライアントの実行には一般ユーザーを使ってください。** MCP サーバーは root、set-ID、特権を持つプロセスでの起動を拒否します。パッケージは常駐サービスや sudo ルールを登録せず、SSH の設定も変更しません。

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

更新後にサーバーが `stock_fallback`、クライアントが `would_stop` になることがあります。サーバーは Debian 標準のプログラムの起動を試みます。起動の成否は別途確認してください。専用クライアントを入れていないサーバーでは `managed_client_package_absent` と表示されます。SSH の公開試験結果は認識したサーバーの版に合わせて表示し、版が不明な場合は最新の同梱記録を参考として示し、実機との一致は未確認とします。

## 稼働中の SSH ワーカーを観測する（任意）

管理者が登録済みの専用リスナーを一つ選び、その時点で動いている子プロセスの実行ファイルを確認します。観測用スクリプトは指定 PID が Debian のリスナーであることと、専用設定が `/etc/service-camouflage/managed-sshd-listeners` に登録済みであることを照合します。SSH ログインや鍵の読み取りは行いません。

ワーカー数の閲覧を許可する既存の専用グループを選び、通常のアカウント管理手順で MCP 実行ユーザーをそのグループに登録します。OS 起動後に、管理者が以下の保存先を用意してください。setgid ビットにより、新しい記録も同じグループに属します。グループ名と数値は、実際のグループおよびサービス管理ツールで確認した専用リスナーの PID に置き換えます。観測を MCP から呼び出す機能はなく、自動実行も設定されません。

```sh
sudo install -d -o root -g service-mcp-readers -m 2750 /run/service-camouflage-mcp
listener_pid=12345
sudo /bin/bash /usr/share/service-camouflage-mcp/examples/observe-ssh "$listener_pid"
```

観測結果は root 所有の `/run/service-camouflage-mcp/ssh.json`（0640）に保存され、再観測すると置き換わります。MCP は、同じ起動中の OS・同じ PID・同じプロセス開始時刻で、観測から60秒以内の結果を使います。専用・標準・混在を区別し、子プロセスがない、識別できない、記録が古い場合などは理由付きで `unknown` を返します。件数は、表示された `listener_pid` で `observed_at` の時点に観測したワーカー数です。認証済みの利用者数は集計しません。
