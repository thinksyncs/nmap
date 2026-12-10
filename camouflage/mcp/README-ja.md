# Service Camouflage の読み取り専用 MCP

[English](README.md)

Debian 13 amd64 のローカル MCP クライアントから、SSH で観測したワーカー、次の接続で選ばれる見込みのワーカー、HTTP・HTTPS・SSH・FTP の公開試験結果を照会できます。通信は標準入出力です。待受ポート、外部コマンドを実行する機能、偽装を切り替える機能はありません。

## 導入

[0.1.0 のリリース](https://github.com/thinksyncs/nmap/releases/tag/service-mcp-v0.1.0)から Debian パッケージと `SHA256SUMS` を同じフォルダーに保存し、照合してから導入します。

```sh
sha256sum -c SHA256SUMS
sudo apt install --no-remove ./service-camouflage-mcp_0.1.0-1_amd64.deb
```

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
| `get_service_status` | SSH の `observed_sessions` は直近の実測です。`next_session` は公開版 1.1.0 のセレクターを使う接続先について、次のワーカーを予測します。HTTP・HTTPS・FTP の実機モードは今回の版では `unknown` です。 |
| `get_verification_results` | 検証した版・日時・結果・出典を返します。公開試験から30日を超えると `stale` になります。この端末の SSH サーバーファイルが検証版と一致しても、接続元のクライアントや個別の接続保護は確認できないため、`current_host_protections` は `unverified` です。 |

例えば `stock_fallback` と理由 `openssh_version_not_qualified` が返れば、Debian の更新で未検証の版に変わり、標準ワーカーが選ばれる見込みです。`managed_eligible` は専用版とファイルの照合に成功した状態です。dpkg の更新途中、読み取り権限の不足、未知のセレクターでは `unknown` と理由を返します。[OpenSSH の更新時の動作](https://github.com/thinksyncs/nmap/blob/managed-openssh-v1.1.0/camouflage/native/managed-openssh/README-ja.md)

## 稼働中の SSH ワーカーを観測する（任意）

管理者が登録済みの専用リスナーを一つ選び、その時点で動いている子プロセスの実行ファイルを確認します。観測用スクリプトは指定 PID が Debian のリスナーであることと、専用設定が `/etc/service-camouflage/managed-sshd-listeners` に登録済みであることを照合します。SSH ログインや鍵の読み取りは行いません。

ワーカー数の閲覧を許可する既存の専用グループを選び、通常のアカウント管理手順で MCP 実行ユーザーをそのグループに登録します。OS 起動後に、管理者が以下の保存先を用意してください。setgid ビットにより、新しい記録も同じグループに属します。グループ名と数値は、実際のグループおよびサービス管理ツールで確認した専用リスナーの PID に置き換えます。観測を MCP から呼び出す機能はなく、自動実行も設定されません。

```sh
sudo install -d -o root -g service-mcp-readers -m 2750 /run/service-camouflage-mcp
listener_pid=12345
sudo /bin/bash /usr/share/service-camouflage-mcp/examples/observe-ssh "$listener_pid"
```

観測結果は root 所有の `/run/service-camouflage-mcp/ssh.json`（0640）に保存され、再観測すると置き換わります。MCP は、同じ起動中の OS・同じ PID・同じプロセス開始時刻で、観測から60秒以内の結果を使います。専用・標準・混在を区別し、子プロセスがない、識別できない、記録が古い場合などは理由付きで `unknown` を返します。件数は、表示された `listener_pid` で `observed_at` の時点に観測したワーカー数です。認証済みの利用者数は集計しません。
