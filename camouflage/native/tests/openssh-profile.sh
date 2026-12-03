#!/usr/bin/env bash
# Check configuration on disk with a temporary host key. No daemon is started.
set -euo pipefail
if (( $# != 1 )); then echo 'Usage: openssh-profile.sh PACKAGE_USR' >&2; exit 2; fi
prefix=$(realpath -e -- "$1")
sshd=${SSHD_BIN:-/usr/sbin/sshd}
umask 077
work=$(mktemp -d)
trap 'chmod u+rwx "$dropins"; rm -rf -- "$work"' EXIT
config="$work/site config"
dropins="$work/site snippets"
dropin="$dropins/00-service-camouflage.conf"
mkdir "$dropins"
# Removing the asset later must affect only this disposable package copy.
helper="$work/package/usr/bin/service-camouflage-sshd"
asset=share/service-camouflage/origins/openssh-honeypot.conf
snippet="$work/package/usr/$asset"
install -Dm755 "$prefix/bin/service-camouflage-sshd" "$helper"
install -Dm644 "$prefix/$asset" "$snippet"
openssl genrsa -out "$work/host.pem" 2048
include="Include \"$dropins/*.conf\""
configure() {
    printf '%s\n' "HostKey \"$work/host.pem\"" "AuthorizedKeysFile none" "$@" > "$config"
}
control() { "$helper" "$1" "$config" "$dropins"; }
expect_status() {
    local effective
    control status > "$work/status"
    grep -Fxq 'scope=on-disk' "$work/status"
    grep -Fxq "state=$1" "$work/status"
    grep -Fxq "versionaddendum=$2" "$work/status"
    effective=$("$sshd" -T -f "$config" | sed -n 's/^versionaddendum //p')
    [[ $effective == "$2" ]] || { echo "sshd reports '$effective'; expected '$2'" >&2; exit 1; }
}
refuse() {
    local rc=0
    control "$1" > "$work/refusal.log" 2>&1 || rc=$?
    if (( rc != 1 )); then echo "Expected $1 to fail, got $rc" >&2; exit 1; fi
}
no_dropin() { [[ ! -e $dropin && ! -L $dropin ]]; }
concurrent() {
    local operation=$1 pid
    local -a pids=()
    for i in 1 2 3 4; do
        control "$operation" > "$work/$operation-$i.log" 2>&1 & pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid"; done
}

configure "$include"
cp "$config" "$work/config.original"
expect_status inactive none
site="$dropins/90-site.conf"
printf 'VersionAddendum Existing site identity\n' > "$site"
cp "$site" "$work/site.original"
expect_status unmanaged 'Existing site identity'
concurrent enable
[[ -f $dropin && ! -L $dropin ]]
expect_status active honeypot
inode=$(stat -c %i -- "$dropin")
control enable >/dev/null
[[ $(stat -c %i -- "$dropin") == "$inode" ]]
concurrent disable
no_dropin
expect_status unmanaged 'Existing site identity'
cmp "$work/config.original" "$config"
cmp "$work/site.original" "$site"

# The package may be removed while the operator's opt-in file still exists.
control enable >/dev/null
mv -- "$snippet" "$work/asset.saved"
"$sshd" -t -f "$config"
expect_status conflict 'Existing site identity'
refuse enable
control disable >/dev/null
no_dropin
expect_status unmanaged 'Existing site identity'
mv -- "$work/asset.saved" "$snippet"

# The first applicable VersionAddendum wins, including one before Include.
configure 'VersionAddendum Earlier' "$include"
refuse enable
no_dropin
expect_status unmanaged Earlier
configure 'VersionAddendum NoInclude'
refuse enable
no_dropin
expect_status unmanaged NoInclude
configure 'VersionAddendum honeypot' "$include"
refuse enable
no_dropin
expect_status unmanaged honeypot
configure "$include"
control enable >/dev/null
configure 'VersionAddendum NowShadowed' "$include"
expect_status conflict NowShadowed
control disable >/dev/null
no_dropin
expect_status unmanaged NowShadowed

# An edited marker and an otherwise identical symlink are no longer owned.
configure "$include"
control enable >/dev/null
cp -- "$dropin" "$work/managed.original"
printf '# Edited locally\n' >> "$dropin"
cp -- "$dropin" "$work/edited"
expect_status conflict honeypot
refuse enable
refuse disable
cmp "$work/edited" "$dropin"
rm -- "$dropin"
ln -s -- "$work/managed.original" "$dropin"
expect_status conflict honeypot
refuse enable
refuse disable
[[ $(readlink -- "$dropin") == "$work/managed.original" ]]
rm -- "$dropin"

printf 'VersionAddendum Foreign\n' > "$dropin"
cp "$dropin" "$work/foreign"
expect_status conflict Foreign
refuse enable
refuse disable
[[ -f $dropin && ! -L $dropin ]]
cmp "$dropin" "$work/foreign"
rm -- "$dropin"
cmp "$work/site.original" "$site"
chmod g+w "$dropins"
refuse enable
no_dropin
chmod g-w "$dropins"

configure 'InvalidSshdDirective yes' "$include"
refuse enable
no_dropin
refuse status

# This include is valid while empty; inserting a global-only directive here fails sshd validation.
rm -- "$site"
configure 'Match User example' "$include"
"$sshd" -t -f "$config"
refuse enable
no_dropin
"$sshd" -t -f "$config"
echo 'OpenSSH configuration management checks passed'
