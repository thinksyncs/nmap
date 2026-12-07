#!/usr/bin/env bash
# Bind this release's Debian package payloads to the observed client and server.
set -euo pipefail
umask 077
if [[ $# != 3 || $1 != /* || $2 != /* || $3 != /* || $3 != *.zip ]]; then
    echo "Usage: $0 ABSOLUTE_WORK ABSOLUTE_PACKAGE_DIR ABSOLUTE_NEW_ZIP" >&2
    exit 2
fi
work=$(realpath -e -- "$1")
packages=$(realpath -e -- "$2")
zip_parent=$(realpath -e -- "$(dirname -- "$3")")
zip_path=$zip_parent/$(basename -- "$3")
[[ ! -e $zip_path && ! -L $zip_path ]] || { echo "Output exists: $zip_path" >&2; exit 2; }
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
bash "$here/check.sh" "$work"
stage=$(mktemp -d -- "$zip_parent/.managed-evidence.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/evidence"
receipts=$stage/evidence
for component in client server; do
    package=service-camouflage-openssh-$component
    deb=${package}_1.1.0-1_amd64.deb
    [[ $(dpkg-deb -f "$packages/$deb" Package) == "$package" ]]
    [[ $(dpkg-deb -f "$packages/$deb" Version) == 1.1.0-1 ]]
    [[ $(dpkg-deb -f "$packages/$deb" Architecture) == amd64 ]]
    dpkg-deb -x "$packages/$deb" "$stage/$component"
    binary=ssh-managed
    [[ $component == client ]] || binary=sshd-session-managed
    bin_dir=$stage/$component/usr/lib/service-camouflage/openssh
    installed=$bin_dir/qualified/$binary
    [[ -f $installed && ! -L $installed && -x $installed ]]
    cmp -- "$work/pair/$binary" "$installed"
    [[ -f $bin_dir/$binary && ! -L $bin_dir/$binary && -x $bin_dir/$binary ]]
    (cd "$bin_dir" && sha256sum "$binary") >> "$receipts/selectors.sha256"
    if [[ $component == client ]]; then
        # Existing client jobs must enter through the compatibility check.
        link=$(readlink "$stage/client/usr/bin/ssh-managed")
        if [[ $link == /* ]]; then
            resolved=$(realpath -e -- "$stage/client$link")
        else
            resolved=$(realpath -e -- "$stage/client/usr/bin/$link")
        fi
        [[ $resolved == "$bin_dir/$binary" ]]
    else
        dpkg-deb --control "$packages/$deb" "$stage/server-control"
        [[ -x $stage/server-control/postinst && -x $bin_dir/reload-listener ]]
        cmp -- "$here/server-postinst" "$stage/server-control/postinst"
        cmp -- "$here/server-triggers" "$stage/server-control/triggers"
        [[ -x $bin_dir/refresh-listeners ]]
        cmp -- "$here/refresh-listeners" "$bin_dir/refresh-listeners"
        (cd "$bin_dir" && sha256sum reload-listener refresh-listeners) > "$receipts/reload.sha256"
        (cd "$stage/server-control" && sha256sum postinst triggers) >> "$receipts/reload.sha256"
    fi
    dpkg-deb -f "$packages/$deb" > "$receipts/$package.control"
    (cd "$packages" && sha256sum "$deb") >> "$receipts/packages.sha256"
done
install -m 0644 "$work/pair/SHA256SUMS" "$receipts/binaries.sha256"
install -m 0644 "$work/report/managed-client-options.tsv" "$receipts/"
for name in source.tsv source-archives.sha256 revision.txt detectors.sha256 debian-versions.tsv installed-binaries.sha256; do
    if [[ -s $work/report/$name ]]; then install -m 0644 "$work/report/$name" "$receipts/"; fi
done
printf 'phase\tport\tnmap_product\tsshamble_session\n' > "$receipts/results.tsv"
for phase in baseline name_only notice_only combined restored; do
    observed=$work/report/phases/$phase
    out=$receipts/$phase
    mkdir "$out"
    install -m 0644 "$observed/"{application.tsv,ssh.ident,server-kex.tsv,pty-output.txt} "$out/"
    install -m 0644 "$observed/detectors/"{results.tsv,nmap.xml,sshamble-input.jsonl} "$out/"
    category=$(awk -F '\t' 'NR == 2 {print $4}' "$out/results.tsv")
    case $category in session_unknown|session_known_honeypots) ;; *) exit 1 ;; esac
    install -m 0644 "$observed/detectors/sshamble/$category.jsonl" "$out/"
    for name in client.sha256 guard-events.tsv rejections.tsv; do
        if [[ -s $observed/$name ]]; then install -m 0644 "$observed/$name" "$out/"; fi
    done
    sed -n '2p' "$out/results.tsv" >> "$receipts/results.tsv"
done
(
    cd "$receipts"
    find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS
    sha256sum --check --status SHA256SUMS
)
(cd "$stage" && zip -q -X -r measured.zip evidence)
unzip -tq "$stage/measured.zip"
ln -- "$stage/measured.zip" "$zip_path"
