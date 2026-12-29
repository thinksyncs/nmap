# Service Camouflage support

## English

For this fork’s MCP and Managed OpenSSH packages, leave a **public comment** on the [support thread](https://github.com/thinksyncs/nmap/commit/0f945cadd2b5ee9792a096f2b3b297a5abc035d3#comments). Sign in to GitHub and scroll to the end of the commit. Use this thread for installation, updates, recovery and documentation feedback. The upstream Nmap tracker does not maintain these packages.

Include the product and package versions, Debian version and architecture, the expected result and what happened. For a job check, include the exit code and `selector_reason`. For a transfer, say whether a fresh run succeeded and whether any runs are missing. Remove names, addresses and customer data. Never post keys, tokens, raw logs or sensitive security details. This fork has no verified private reporting channel. The `localhost` address in package metadata cannot receive support requests.

### Update policy

* Apply Debian security updates promptly. Never hold back or downgrade OpenSSH to preserve a profile. A new Debian revision can stop the managed client even while an established session remains connected.
* [Daily compatibility checks](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml) inform review. A successful build does not change which versions are supported. Check the precise Debian revision in the [published release](https://github.com/thinksyncs/nmap/releases) before enabling a managed job. There is no guaranteed response or release deadline.
* For MCP 0.2.0 the tagged build signs the Debian package, checksums and test record with GitHub artifact attestations. [Verify the workflow and release tag](camouflage/mcp/README.md#install-or-upgrade-to-020) before installation. These signatures cover this MCP release only. Existing OpenSSH packages have separate checksums.
* Review [job recovery](camouflage/native/managed-openssh/README.md#apply-future-debian-updates) after updates. Confirm the next transfer at the destination. A local file match alone cannot confirm delivery.

## 日本語

MCP と Managed OpenSSH の導入、更新、復旧、説明書については、GitHub にログインして[専用のコミットの一番下にあるコメント欄](https://github.com/thinksyncs/nmap/commit/0f945cadd2b5ee9792a096f2b3b297a5abc035d3#comments)へ投稿してください。上流の Nmap とは保守窓口が異なります。パッケージ情報の `localhost` 宛てにはメールが届きません。

パッケージ名と版、Debian の版とアーキテクチャ、期待した動作、実際の結果を記載してください。事前確認なら終了コードと `selector_reason`、転送なら再実行の成否と未実行分の有無が役立ちます。**投稿は全世界に公開されます。** 鍵、トークン、氏名、アドレス、生ログ、機密性のあるセキュリティ情報は投稿しないでください。このリポジトリでは非公開の報告経路を確認できていません。

### 更新方針

* Debian のセキュリティ更新を優先します。専用機能のために更新を止めたり、古い版に戻したりしません。既存の SSH 接続が続いていても専用クライアントが新規接続前に停止する場合があります。
* [毎日の互換性試験](https://github.com/thinksyncs/nmap/actions/workflows/managed-openssh.yml)は判断材料です。対応する Debian 版は[公開リリース](https://github.com/thinksyncs/nmap/releases)で確認してください。回答や対応版の公開時期の保証はありません。
* MCP 0.2.0 は GitHub のビルド証明で Debian パッケージ、チェックサム一覧、検証記録に署名します。導入時は[ワークフローとタグの照合](camouflage/mcp/README-ja.md#020-を導入更新する)を行ってください。既存の OpenSSH 配布物は署名の対象外です。
* 更新後は[ジョブの復旧手順](camouflage/native/managed-openssh/README-ja.md#次回からの-debian-更新)に沿って、転送先で次の実行結果を確認してください。
