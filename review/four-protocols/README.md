# Four-protocol verification logs / 4プロトコルの検証ログ

Debian 13 amd64 で公開版の実通信を再試験した。Nmap の欄は、各構成を標準 Nmap で別途測定した記録。通信先はいずれも試験機のループバック。配布物とインストール試験に使ったファイルは SHA-256 で照合した。[配布物の取得元とハッシュ](artifacts.tsv)

| Debian の対象 | 実通信ログ | Nmap の判定記録 |
| --- | --- | --- |
| HTTP・HTTPS（ネイティブ 1.6.0） | [認証、応答本文、TLS と証明書検証](debian/debian-web-replay.tsv) | [lighttpd の設定変更前・有効時・復元後](debian/nmap-http-https.tsv) |
| SSH（Managed OpenSSH 1.1.0） | [未登録鍵の拒否、コマンド実行、SFTP](debian/managed-ssh-replay.log) | [通常、サーバー名のみ変更、通知文のみ変更、両方、復元の5条件](debian/nmap-managed-ssh.tsv) |
| FTP（ProFTPD とネイティブ 1.6.0） | [パスワード拒否と認証付きファイル転送](debian/debian-ftp-replay.json) | [通常、Dionaea、Nepenthes、復元の4条件](debian/nmap-ftp.tsv) |

**macOS** は GitHub ホストの Apple Silicon と Intel でデモを導入した。HTTP・SSH は公開 ZIP を使い、HTTPS の TLS 終端と FTP の ProFTPD は別途用意した。Apple Silicon では証明書検証と認証付き POST が成功した両構成で、Nmap の HTTPS 判定が Apache 越しでは `ssl/unknown`、HAProxy 越しでは `Dionaea Honeypot httpd` だった。FTP は通常・復元時も転送に成功したが、そのときの Nmap 判定は `Nagios NSCA` だった。[HTTP・SSH の導入試験](https://github.com/thinksyncs/nmap/actions/runs/47648925884/attempts/1) · [Apache の HTTPS](https://github.com/thinksyncs/nmap/actions/runs/47650991288/attempts/1) · [FTP 転送・Apple Silicon](https://github.com/thinksyncs/nmap/actions/runs/47650687506/job/146085785740) · [FTP 転送・Intel](https://github.com/thinksyncs/nmap/actions/runs/47650687506/job/146085786072) · [Apple Silicon の Nmap 判定](https://github.com/thinksyncs/nmap/actions/runs/47651334431/attempts/1)

**Windows** は GitHub ホストの Windows Server 2022・2025 x64 で、公開バンドルと同じ内容をインストールして4プロトコルの実通信を確認した。HTTPS は同梱の Nginx が終端し、FTP は Cygwin 上の ProFTPD が処理した。Nmap の比較は別の Server 2022 試験で行った。[インストールと実通信](https://github.com/thinksyncs/nmap/actions/runs/47669045366/attempts/1) · [HTTP・HTTPS・SSH の判定](https://github.com/thinksyncs/nmap/actions/runs/47664864862/attempts/1) · [FTP の判定](https://github.com/thinksyncs/nmap/actions/runs/47665191292/attempts/1)

ZIP には macOS・Windows の通信記録、条件別の Nmap XML、Managed OpenSSH のリリース試験も収録した。ダウンロード後は Linux の `sha256sum` または macOS の `shasum -a 256` で ZIP のハッシュを照合できる。[検証ログ一式](published-four-protocols-verification.zip?raw=true) · [SHA-256 一覧](SHA256SUMS)

## Physical Mac

**物理 Mac では HTTP・HTTPS・SSH・FTP の実通信も Nmap の判定も未確認。** 上記の Mac の測定結果は GitHub ホストの仮想マシンで得た。

実通信ジョブの初回はランナー未割り当てで終了した。再実行時も記録を取得した時点では割り当て待ちで、インストールを含む実行ステップは0件だった。再実行で参照するインストーラー、ZIP、日本語手順書の SHA-256 は公開版と一致した。[初回の最終状態](physical-mac.json) · [再実行時の記録](physical-mac-attempt-2.json) · [GitHub Actions の最新状態](https://github.com/thinksyncs/nmap/actions/runs/47651147604/job/155049874307)
