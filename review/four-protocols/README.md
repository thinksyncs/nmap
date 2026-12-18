# Four-protocol verification logs / 4プロトコルの検証ログ

## Linux and Windows

Debian 13 amd64 と GitHub ホストの Windows Server 2022・2025 x64 で、HTTP・HTTPS・SSH・FTP の実通信がすべて成功した。接続先は各試験機のループバック。Linux は Nmap 7.992SVN、Windows は 7.993 を使用した。両者の `nmap-service-probes` の SHA-256 は `57cc029b3610a55124e35bf1cb4830010ecf19d678298bafbee2ed8482bb4239` で一致した。[配布物の取得元とハッシュ](artifacts.tsv) · [再試験ログの SHA-256](linux-windows/SHA256SUMS)

| 対象 | 実通信の確認内容 | Nmap の製品判定 |
| --- | --- | --- |
| Debian HTTP・HTTPS | [認証と TLS 1.2・1.3](linux-windows/debian-web.txt) で 4,096 バイトが一致。誤ったホスト名と未信頼の CA を拒否。[書き込みと再取得](linux-windows/debian-requests.tsv) も成功。 | ネイティブ 1.6.0 のプロキシを有効にしたまま、lighttpd の標準設定で `lighttpd`、配布設定で `Dionaea Honeypot httpd`、復元後に `lighttpd`。 |
| Debian SSH | [通常版と Managed OpenSSH 1.1.0](linux-windows/debian-ssh.txt) で未登録鍵を拒否。登録鍵でコマンド実行と SFTP の往復に成功。 | 通常版は `OpenSSH`、Managed 版は `SSHTroll ssh honeypot`。別々の隔離環境で比較した。 |
| Debian FTP | ProFTPD 1.3.8c で誤パスワードを 530 で拒否。[4条件の転送](linux-windows/debian-ftp.tsv) と [別実行での保存内容の照合](linux-windows/debian-ftp.json) に成功。 | 通常・復元後は `ProFTPD`。有効時は設定に応じて `Dionaea honeypot ftpd` または `Nepenthes HoneyTrap fake vulnerable ftpd`。 |
| Windows HTTP・HTTPS・SSH | [Server 2022](linux-windows/windows-2022.json) と [Server 2025](linux-windows/windows-2025.json) で公開 ZIP をインストール。ログアウト後のアクセス、証明書エラー、未登録鍵を拒否。Nginx 経由の HTTPS と AsyncSSH の SFTP で内容が一致。 | 通常・復元後は HTTP が `unknown`、HTTPS が `ssl/unknown`（いずれも製品未特定）、SSH が `AsyncSSH sshd`。有効時は HTTP・HTTPS が `Dionaea Honeypot httpd`、SSH が `SSHTroll ssh honeypot`。 |
| Windows FTP | 両 OS の公開 ZIP 同梱版で、4条件とも 65,536 バイトの送受信が一致。誤パスワードを 530 で拒否。 | [Server 2022 の比較用ビルド](linux-windows/windows-ftp.json) で Debian と同じ4条件の判定を確認。同じ ProFTPD 1.3.9f だが、同梱バイナリ自体の判定は未確認。 |

[Debian の判定一覧と元 XML のハッシュ](linux-windows/debian-nmap.tsv) · [Windows 公開 ZIP の試験](https://github.com/thinksyncs/nmap/actions/runs/50294344699/attempts/1) · [Windows FTP の比較試験](https://github.com/thinksyncs/nmap/actions/runs/47665191292/attempts/2) · [Windows の XML 10件と試験記録の照合](https://github.com/thinksyncs/nmap/actions/runs/50295516267/attempts/2)

## Earlier runs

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
