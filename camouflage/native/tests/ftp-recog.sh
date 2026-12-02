#!/usr/bin/env bash
# Optional test dependencies include curl, Perl's Net::FTP, jq, and Recog's recog_match.
set -euo pipefail
if (( $# != 4 || EUID == 0 )); then
    echo 'Usage: ftp-recog.sh PACKAGE_USR NEW_DIRECTORY RECOG_MATCH FTP_BANNERS_XML (regular user)' >&2
    exit 2
fi
prefix=$(realpath "$1")
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "$tests/proftpd-fixture.sh"
matcher=$(realpath "$3")
database=$(realpath "$4")
[[ -x $matcher && -s $database ]]
umask 077
mkdir -m 700 -- "$2"
work=$(realpath "$2")
port=$(perl -MIO::Socket::INET -e '
    my $s = IO::Socket::INET->new(LocalAddr=>"127.0.0.1", Listen=>1) or die $!;
    print $s->sockport')
password=$(openssl rand -hex 24)
create_ftp_account "$work" "$password"

pid=
stop_ftp() {
    if [[ -n $pid ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" || true
        pid=
    fi
}
trap stop_ftp EXIT
capture_ftp_message() {
    local attempt
    for ((attempt=0; attempt<100; attempt++)); do
        kill -0 "$pid" 2>/dev/null || break
        if [[ -s $work/proftpd.pid && $(< "$work/proftpd.pid") == "$pid" ]]; then
            perl -e '
                BEGIN { $Net::Config::CONFIGURE = 1 } # use system libnet config only
                use Net::FTP;
                local $Net::Config::NetConfig{ftp_firewall}; # connect directly to loopback
                my $ftp = Net::FTP->new("127.0.0.1", Port => $ARGV[0], Timeout => 3) or die $@;
                die "Expected FTP 220 greeting\n" unless $ftp->code == 220;
                my $text = $ftp->message;
                $text =~ s/\r?\n\z//;
                die "Expected one line of FTP greeting text\n" unless $text =~ /\A[^\r\n]+\z/;
                print "$text\n";
                $ftp->quit;
            ' "$port" > "$1"
            return $?
        fi
        sleep 0.05
    done
    echo "ProFTPD PID $pid did not become ready on 127.0.0.1:$port" >&2
    return 1
}
url="ftp://127.0.0.1:$port/sample.bin"
transfer() {
    curl -q --noproxy '*' --silent --show-error --fail --max-time 8 --user "transfer:$password" "$@" "$url"
}
printf 'phase\tport\tapplication\tbytes\tsha256\n' > "$work/transfers.tsv"
sha256sum "$database" > "$work/database.sha256"
proftpd -v > "$work/proftpd.version"
for phase in normal dionaea nepenthes restored; do
    mode=$phase
    case $phase in dionaea) mode=active ;; restored) mode=normal ;; esac
    write_ftp_config "$work" "$port" "$prefix/bin/service-camouflage-ftp" "$mode"
    proftpd -n -c "$work/proftpd.conf" > "$work/$phase.server.log" 2>&1 &
    pid=$!
    capture_ftp_message "$work/$phase.reply-text.input" || { cat "$work/$phase.server.log" >&2; exit 1; }
    if [[ $phase != normal ]]; then
        transfer -o "$work/download"
        cmp "$work/upload" "$work/download"
    fi
    openssl rand 65536 > "$work/upload"
    transfer --dump-header "$work/$phase.replies" --upload-file "$work/upload"
    grep -q '^230 ' "$work/$phase.replies"
    grep -q '^226 ' "$work/$phase.replies"
    transfer -o "$work/download"
    cmp "$work/upload" "$work/download"
    cmp "$work/upload" "$work/ftp-home/sample.bin"
    # Keep the wire line, including status and CRLF, from the successful upload.
    head -n 1 "$work/$phase.replies" > "$work/$phase.greeting"
    [[ -s $work/$phase.greeting ]]
    perl -0777 -ne 'exit !/\A220 [^\r\n]+\r\n\z/' "$work/$phase.greeting"
    # Cross-check Net::FTP's parsed message against the independent curl capture.
    sed -e 's/^220 //' -e 's/\r$//' "$work/$phase.greeting" | cmp - "$work/$phase.reply-text.input"
    printf '%s\t%s\tpass\t65536\t%s\n' "$phase" "$port" \
        "$(sha256sum "$work/download" | cut -d' ' -f1)" >> "$work/transfers.tsv"
    stop_ftp
done
cmp "$work/normal.greeting" "$work/restored.greeting"

# The stock ftp.banner dictionary describes its input as the message after
# the response code. Submit the stock client's message and curl's full status line.
printf 'phase\tinput\tstatus\tproduct\tdescription\n' > "$work/recognition.tsv"
failed=0
for phase in normal dionaea nepenthes restored; do
    sed 's/\r$//' "$work/$phase.greeting" > "$work/$phase.wire-line.input"
    for field in wire-line reply-text; do
        result="$work/$phase.$field"
        IFS= read -r value < "$result.input"
        if "$matcher" --format json "$database" "$result.input" > "$result.json" 2> "$result.log" &&
            row=$(jq -ers --arg data "$value" '
                if length != 1 or .[0].data != $data then error("unexpected banner record") else .[0] end |
                if .match_failure == true and .match == null then ["unmatched", "", ""]
                elif (.match | type) == "object" and .match_failure != true then
                    ["matched", (.match["service.product"] // ""), .match.matched]
                else error("incomplete Recog record") end | @tsv' "$result.json" 2>> "$result.log"); then
            printf '%s\t%s\t%s\n' "$phase" "$field" "$row" >> "$work/recognition.tsv"
        else
            printf '%s\t%s\ttool_error\t\t\n' "$phase" "$field" >> "$work/recognition.tsv"
            failed=1
        fi
    done
done
sha256sum -c --status "$work/database.sha256"
cat "$work/recognition.tsv"
if (( failed )); then echo "Recog failed: inspect the *.log files in $work." >&2; exit 1; fi
awk -F '\t' '$2 == "reply-text" && $3 == "matched" {
        if ($4 == "ProFTPD") proftpd[$1]++
        if ($4 == "Nepenthes") {
            if ($1 == "nepenthes" && $5 == "Nepenthes honeypot") positive++; else unexpected++
        }
    }
    END {exit !(proftpd["normal"] == 1 && proftpd["restored"] == 1 && positive == 1 && !unexpected)}' \
    "$work/recognition.tsv" || { echo 'Unexpected Recog result across FTP phases.' >&2; exit 1; }
echo "pass: $work/transfers.tsv and $work/recognition.tsv"
