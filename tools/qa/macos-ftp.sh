#!/bin/bash
set -eu -o pipefail
umask 077
work=$(mktemp -d "$RUNNER_TEMP/ftp.XXXXXXXX")
cd "$work"
daemon=
cleanup() { if test -n "$daemon"; then kill "$daemon" 2>/dev/null || :; wait "$daemon" 2>/dev/null || :; fi; }
trap cleanup EXIT
set -E
trap 'rc=$?; printf "::error title=Harness assertion::line %s, exit %s\n" "$LINENO" "$rc"; exit "$rc"' ERR
unset SSH_AUTH_SOCK SSH_AGENT_PID
source=https://codeload.github.com/proftpd/proftpd/tar.gz/refs/tags/v1.3.9f
package=https://raw.githubusercontent.com/thinksyncs/nmap/ec950189098c1d0a80d59f267a31c94169a9edf9/camouflage/downloads/service-camouflage_1.6.0_amd64.deb
curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 "$source" -o source.tar.gz
curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 "$package" -o release.deb
shasum -a 256 -c <<'SUMS'
3b317c78af677d3678adb29c3a57590d3725c5446e1226d5080098f19871b9ef  source.tar.gz
12bcdc4be26b0020ef7893826ab9221434086281e50f3abfcf3ce69987593164  release.deb
SUMS
ar p release.deb data.tar.xz | tar -xJf - ./usr/share/service-camouflage
profiles="$work/usr/share/service-camouflage"
(cd "$profiles" && shasum -a 256 -c ftp-profiles.sha256)
tar -xzf source.tar.gz
(cd proftpd-1.3.9f && ./configure --prefix="$work/native" --disable-nls --disable-auth-pam && make -j3) > build.log 2>&1 || { tail -70 build.log; exit 1; }
server="$work/proftpd-1.3.9f/proftpd"
"$server" -v
mkdir "$work/data"
hash=$(perl -e 'print crypt("fixture", "xx")')
test "${#hash}" -ge 13
printf 'transfer:%s:%s:%s:local:%s/data:/bin/sh\n' "$hash" "$(id -u)" "$(id -g)" "$work" > users
printf '%s:x:%s:transfer\n' "$(id -gn)" "$(id -g)" > groups
cat > base.conf <<CONF
ServerName MacFTP
ServerType standalone
DefaultAddress 127.0.0.1
SocketBindTight on
UseIPv6 off
UseReverseDNS off
Port 19221
User $(id -un)
Group $(id -gn)
AuthOrder mod_auth_file.c
AuthUserFile "$work/users"
AuthGroupFile "$work/groups"
RequireValidShell off
UseFtpUsers off
WtmpLog off
TransferLog none
SystemLog "$work/proftpd.log"
PidFile "$work/proftpd.pid"
ScoreboardFile "$work/scoreboard"
AllowOverwrite on
CONF
dd if=/dev/urandom of=input.bin bs=4096 count=1 2>/dev/null
ftpcurl() { curl -q --noproxy '*' --max-time 10 "$@"; }
for phase in normal active nepenthes restored; do
 case "$phase" in
 normal|restored) conf=proftpd-normal.conf ;;
 active) conf=proftpd.conf ;;
 nepenthes) conf=proftpd-nepenthes.conf ;;
 esac
 cat base.conf > service.conf
 printf 'Include "%s/%s"\nServerIdent on\n' "$profiles" "$conf" >> service.conf
 "$server" -t -c "$work/service.conf"
 "$server" -n -c "$work/service.conf" > daemon.log 2>&1 &
 daemon=$!
 for ((t=0;t<20;t++)); do
   if test -s proftpd.pid && test "$(cat proftpd.pid)" = "$daemon"; then break; fi
   if ! kill -0 "$daemon" 2>/dev/null; then cat daemon.log proftpd.log; exit 1; fi
   sleep 1
 done
 test "$(cat proftpd.pid)" = "$daemon"
 greeting=$(perl -MIO::Socket::INET -e '$s=IO::Socket::INET->new(PeerAddr=>"127.0.0.1",PeerPort=>19221,Timeout=>5) or die $!; alarm 5; $_=<$s>; s/\r?\n$//; print')
 case "$phase" in
 normal) [[ "$greeting" == "220 ProFTPD "* ]]; original=$greeting ;;
 restored) test "$greeting" = "$original" ;;
 active) test "$greeting" = '220 Welcome to the ftp service' ;;
 nepenthes) test "$greeting" = '220 ---freeFTPd 1.0---warFTPd 1.65---' ;;
 esac
 if ftpcurl -sS --user transfer:wrong ftp://127.0.0.1:19221/ -o /dev/null; then exit 1; else rejected=$?; fi
 test "$rejected" -eq 67
 ftpcurl -fsS --user transfer:fixture --upload-file input.bin ftp://127.0.0.1:19221/blob
 ftpcurl -fsS --user transfer:fixture ftp://127.0.0.1:19221/blob -o output.bin
 cmp input.bin output.bin
 printf '::notice title=FTP %s::macOS %s %s; ProFTPD 1.3.9f; %s; wrong password rejected; 4096 bytes authenticated upload/download matched.\n' "$phase" "$(sw_vers -productVersion)" "$(uname -m)" "$greeting"
 cleanup; daemon=
done
