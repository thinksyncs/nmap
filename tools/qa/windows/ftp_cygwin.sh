#!/usr/bin/env bash
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin
action=$1
pub=$(cygpath -au "$2")
if [[ $action == prepare ]]; then
    work=$(mktemp -d /tmp/proftpd-windows.XXXXXXXX)
    printf '%s\n' "$work" > "$pub/work.path"
    port=$3
    mkdir "$work"/{files,state,home}
    export HOME="$work/home"
    if [[ -x /usr/sbin/proftpd.exe ]]; then
        server=/usr/sbin/proftpd.exe
        echo 'runtime_origin=installed Cygwin ProFTPD'
    else
        cd "$work"
        tar -xzf "$pub/source.tgz"
        cd proftpd-30eef4d42d9efbc4aafada28130abca993af99a2
        ./configure --prefix="$work/install" --localstatedir="$work/state" --disable-nls --disable-auth-pam > "$pub/configure.log" 2>&1 || { tail -18 "$pub/configure.log"; exit 1; }
        make -j4 proftpd.exe > "$pub/build.log" 2>&1 || { tail -28 "$pub/build.log"; exit 1; }
        server="$(pwd)/proftpd.exe"
        echo 'runtime_origin=unmodified upstream ProFTPD compiled for Cygwin'
    fi
    "$server" -v
    printf '%s\n' "$server" > "$work/exe"
    IFS= read -r password
    hash=$(printf '%s' "$password" | openssl passwd -6 -stdin)
    unset password
    printf 'qa:%s:%s:%s:FTP QA:%s:/bin/sh\n' "$hash" "$(id -u)" "$(id -g)" "$work/files" > "$work/users"
    printf 'qa:%s:%s:qa\n' x "$(id -g)" > "$work/groups"
    chmod 600 "$work/users" "$work/groups"
    cp "$pub/proftpd-normal.conf" "$work/profile.conf"
    cat > "$work/ftp.conf" <<CONF
ServerName LocalFTP
ServerType standalone
DefaultAddress 127.0.0.1
SocketBindTight on
UseIPv6 off
UseReverseDNS off
Port $port
User "$(id -un)"
Group "$(id -gn)"
AuthOrder mod_auth_file.c
AuthUserFile "$work/users"
AuthGroupFile "$work/groups"
RequireValidShell off
UseFtpUsers off
WtmpLog off
TransferLog none
SystemLog "$work/daemon.log"
PidFile "$work/ftp.pid"
ScoreboardFile "$work/state/scoreboard"
<IfModule mod_ctrls.c>
  ControlsEngine off
</IfModule>
AllowOverwrite on
Include "$work/profile.conf"
ServerIdent on
CONF
    "$server" -t -c "$work/ftp.conf"
    exit
fi
work=$(cat "$pub/work.path")
[[ $work == /tmp/proftpd-windows.* && -d $work ]]
export HOME="$work/home"
read -r server < "$work/exe"
case "$action" in
    run) exec "$server" -n -c "$work/ftp.conf" ;;
    select)
        case "$3" in
            active) file=proftpd.conf ;;
            nepenthes) file=proftpd-nepenthes.conf ;;
            restored) file=proftpd-normal.conf ;;
            *) exit 2 ;;
        esac
        cp "$pub/$file" "$work/new.conf"
        mv "$work/new.conf" "$work/profile.conf"
        "$server" -t -c "$work/ftp.conf"
        kill -HUP "$(cat "$work/ftp.pid")" ;;
    stop)
        if [[ -s $work/ftp.pid ]]; then kill -TERM "$(cat "$work/ftp.pid")" || :; fi
        ;;
    diagnostics) tail -16 "$work/daemon.log" || : ;;
    *) exit 2 ;;
esac
