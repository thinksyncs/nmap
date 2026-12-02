# Shared regular-user loopback FTP fixture. Source from the Bash test drivers.
create_ftp_account() {
    local work=$1 password=$2 hash
    mkdir "$work/ftp-home"
    hash=$(printf '%s' "$password" | openssl passwd -6 -stdin)
    printf 'transfer:%s:%s:%s:FTP:%s:/bin/sh\n' "$hash" "$(id -u)" "$(id -g)" "$work/ftp-home" > "$work/users"
    printf '%s:x:%s:transfer\n' "$(id -gn)" "$(id -g)" > "$work/groups"
    chmod 600 "$work/users" "$work/groups"
}

write_ftp_config() {
    local work=$1 port=$2 selector=$3 mode=$4
    cat > "$work/proftpd.conf" <<EOF
ModulePath "${TEST_PROFTPD_MODULES:-/usr/lib/proftpd}"
LoadModule mod_xfer.c
ServerName LocalFTP
ServerType standalone
DefaultAddress 127.0.0.1
SocketBindTight on
UseIPv6 off
UseReverseDNS off
Port $port
User $(id -un)
Group $(id -gn)
AuthOrder mod_auth_file.c
AuthUserFile "$work/users"
AuthGroupFile "$work/groups"
RequireValidShell off
UseFtpUsers off
AuthPAM off
WtmpLog off
TransferLog none
ControlsEngine off
CapabilitiesEngine off
SystemLog "$work/proftpd.log"
PidFile "$work/proftpd.pid"
ScoreboardFile "$work/scoreboard"
AllowOverwrite on
EOF
    if [[ $mode != direct ]]; then
        "$selector" "$mode" "$work/ftp-presentation"
        printf 'Include "%s/ftp-presentation/presentation.conf"\n' "$work" >> "$work/proftpd.conf"
    fi
    printf 'ServerIdent on\n' >> "$work/proftpd.conf"
}
