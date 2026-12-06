#!/usr/bin/env bash
# Called only by check.py in its disposable Cygwin checkout.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin LC_ALL=C

action=$1
assets=$(cygpath -au -- "$2")

if [[ $action == build || $action == use ]]; then
    work=$(mktemp -d /tmp/proftpd-windows.XXXXXXXX)
    printf '%s\n' "$work" > "$assets/work.path"
else
    IFS= read -r work < "$assets/work.path"
    [[ $work =~ ^/tmp/proftpd-windows\.[A-Za-z0-9]{8}$ && -d $work && ! -L $work ]]
fi
export HOME="$work/home"

set_server() {
    local version status
    if [[ ! -f $1 || -L $1 ]]; then
        printf 'ProFTPD executable is missing or is a link: %s\n' "$1" >&2
        return 1
    fi
    if version=$("$1" -v); then
        :
    else
        status=$?
        printf 'ProFTPD version check exited %s from %s with output %q\n' "$status" "$1" "$version" >&2
        ls -l -- "$1" >&2 || :
        if command -v cygcheck >/dev/null; then
            cygcheck "$(cygpath -aw -- "$1")" 2>&1 | sed -n '1,20p' >&2 || :
        fi
        return 1
    fi
    if [[ $version != 'ProFTPD Version 1.3.9f' ]]; then
        printf 'Unexpected ProFTPD version output: %q\n' "$version" >&2
        return 1
    fi
    printf '%s\n' "$version" > "$assets/version"
    printf '%s\n' "$1" > "$work/exe"
}

has_proftpd_version() {
    [[ -f $1 ]] && grep -aqF 'ProFTPD Version 1.3.9f' "$1"
}

case "$action" in
    build)
        install -d "$work"/{files,state,home}
        tar -xzf "$assets/source.tar.gz" -C "$work"
        cd "$work/proftpd-$3"
        if ! ./configure --prefix="$work/install" --localstatedir="$work/state" \
                --disable-nls --disable-auth-pam > "$assets/configure.log" 2>&1; then
            tail -40 "$assets/configure.log" >&2
            exit 1
        fi
        if ! make -j4 proftpd.exe > "$assets/build.log" 2>&1; then
            tail -45 "$assets/build.log" >&2
            exit 1
        fi
        # A libtool build can leave a small launcher in the source root.
        # Export the daemon installed by libtool to an independent directory.
        install -d "$work/dist"
        server="$work/dist/proftpd.exe"
        if ! ./libtool --mode=install /usr/bin/install -m 0755 proftpd.exe "$server" \
                > "$assets/libtool-install.log" 2>&1 || ! has_proftpd_version "$server"; then
            for linked in .libs/proftpd.exe .libs/lt-proftpd.exe; do
                if has_proftpd_version "$linked"; then
                    install -m 0755 "$linked" "$server"
                    break
                fi
            done
        fi
        if ! has_proftpd_version "$server"; then
            tail -35 "$assets/libtool-install.log" >&2
            printf 'Could not locate the linked ProFTPD daemon for export\n' >&2
            exit 1
        fi
        cd "$work/dist"
        set_server "$server"
        ;;
    use)
        install -d "$work"/{files,state,home}
        staged="$assets/proftpd.exe"
        if [[ ! -f $staged || -L $staged ]]; then
            printf 'Verified staging executable is missing or is a link: %s\n' "$staged" >&2
            exit 1
        fi
        server="$work/proftpd.exe"
        cp -- "$staged" "$server"
        chmod 700 -- "$server"
        digest=$(sha256sum --binary < "$server")
        if [[ ${digest%% *} != "$3" ]]; then
            printf 'ProFTPD executable changed while staging it for Cygwin\n' >&2
            exit 1
        fi
        set_server "$server"
        ;;
    export)
        IFS= read -r server < "$work/exe"
        cp -- "$server" "$assets/proftpd.exe"
        # cygcheck lists only the dependencies of this executable.
        cygcheck "$(cygpath -aw -- "$server")" > "$assets/runtime-dependencies.txt"
        ;;
    prepare)
        port=$3
        [[ $port =~ ^[0-9]{4,5}$ && $port -gt 1024 && $port -lt 65536 ]]
        IFS= read -r server < "$work/exe"
        # The fixture identity maps only to the current user. Do not install
        # a service or use the normal Cygwin authentication configuration.
        hash=$(openssl passwd -6 -stdin)
        printf 'qa:%s:%s:%s:FTP QA:%s:/bin/sh\n' "$hash" "$(id -u)" "$(id -g)" "$work/files" > "$work/users"
        printf 'qa:x:%s:qa\n' "$(id -g)" > "$work/groups"
        cp -- "$assets/proftpd-normal.conf" "$work/profile.conf"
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
        ;;
    run)
        IFS= read -r server < "$work/exe"
        exec "$server" -n -c "$work/ftp.conf"
        ;;
    select)
        IFS= read -r server < "$work/exe"
        case "$3" in
            active) next=proftpd.conf ;;
            nepenthes) next=proftpd-nepenthes.conf ;;
            restored) next=proftpd-normal.conf ;;
            *) exit 2 ;;
        esac
        # Validate the candidate before replacing the current include.
        cp -- "$assets/$next" "$work/candidate.conf"
        sed 's@/profile\.conf"$@/candidate.conf"@' "$work/ftp.conf" > "$work/check.conf"
        "$server" -t -c "$work/check.conf"
        mv -f -- "$work/candidate.conf" "$work/profile.conf"
        IFS= read -r pid < "$work/ftp.pid"
        [[ $pid =~ ^[0-9]+$ && $pid -gt 1 ]]
        kill -HUP "$pid"
        ;;
    stop)
        if [[ -s $work/ftp.pid ]]; then
            IFS= read -r pid < "$work/ftp.pid"
            [[ $pid =~ ^[0-9]+$ && $pid -gt 1 ]]
            kill -TERM "$pid"
        fi
        ;;
    diagnostics)
        if [[ -f $work/daemon.log ]]; then tail -40 "$work/daemon.log"; fi
        ;;
    clean) rm -rf -- "$work" ;;
    *) exit 2 ;;
esac
