#!/usr/bin/env bash
# Exercise profile selection and SIGHUP on one unprivileged ProFTPD listener.
set -euo pipefail
if (( $# != 2 || EUID == 0 )); then echo 'Usage: ftp-reload.sh PACKAGE_USR NEW_DIRECTORY (regular user)' >&2; exit 2; fi
prefix=$(realpath -e -- "$1")
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source "$tests/proftpd-fixture.sh"
selector="$prefix/bin/service-camouflage-ftp"
umask 077
mkdir -- "$2"
output=$(realpath -- "$2")
work=$(mktemp -d -- "$(realpath -e -- "${TMPDIR:-/tmp}")/proftpd-reload.XXXXXXXX")
pid=
cleanup() {
    if [[ -n $pid ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
port=$(perl -MIO::Socket::INET -e '
    my $s = IO::Socket::INET->new(LocalAddr=>"127.0.0.1", LocalPort=>0, Listen=>1) or die $!;
    print $s->sockport;')
password=$(openssl rand -hex 24)
create_ftp_account "$work" "$password"
write_ftp_config "$work" "$port" "$selector" normal
for phase in normal active nepenthes restored; do
    size=65536
    if [[ $phase == active || $phase == restored ]]; then size=1021; fi
    openssl rand "$size" > "$work/$phase.payload"
done
proftpd -v > "$work/proftpd.version"
proftpd -t -c "$work/proftpd.conf"
proftpd -n -c "$work/proftpd.conf" > "$work/daemon.log" 2>&1 &
pid=$!
for ((i=0; i<100; i++)); do
    kill -0 "$pid" || { cat "$work/daemon.log" >&2; exit 1; }
    [[ -s $work/proftpd.pid && $(< "$work/proftpd.pid") == "$pid" ]] && break
    sleep 0.05
done
[[ -s $work/proftpd.pid && $(< "$work/proftpd.pid") == "$pid" ]]

FTP_TEST_PASSWORD="$password" perl - "$selector" "$work" "$port" "$pid" <<'PERL'
use strict;
use warnings;
BEGIN { $Net::Config::CONFIGURE = 1 }
use Net::FTP;
use Digest::SHA;
use File::Compare qw(compare);
use Time::HiRes qw(time sleep);
local $Net::Config::NetConfig{ftp_firewall}; # Connect directly to the owned loopback service.
my ($selector, $work, $port, $pid) = @ARGV;
my $password = delete $ENV{FTP_TEST_PASSWORD};
my $profiles = "$work/ftp-presentation";
my %greeting = (normal => 'ProFTPD Server (LocalFTP) [127.0.0.1]', active => 'Welcome to the ftp service',
                nepenthes => '---freeFTPd 1.0---warFTPd 1.65---');

sub connect_ftp { Net::FTP->new('127.0.0.1', Port => $port, Timeout => 4, Passive => 1) }
sub greeting {
    my ($ftp) = @_;
    die "Expected FTP 220\n" unless $ftp->code == 220;
    my $text = $ftp->message;
    $text =~ s/\r?\n\z//;
    die "Unexpected multiline greeting\n" if $text =~ /[\r\n]/;
    return $text;
}
sub fresh_session {
    my ($wanted) = @_;
    my $deadline = time + 6;
    my $seen = 'no connection';
    do {
        kill(0, $pid) or die "ProFTPD exited";
        if (my $ftp = connect_ftp()) {
            $seen = greeting($ftp);
            return $ftp if $seen eq $wanted;
            $ftp->quit;
        }
        sleep 0.05;
    } while (time < $deadline);
    die "Expected '$wanted', last observed '$seen'\n";
}
sub status {
    my ($wanted) = @_;
    open my $cmd, '-|', $selector, 'status', $profiles or die $!;
    my %fields = map { chomp; split /=/, $_, 2 } <$cmd>;
    close $cmd or die "Selector status failed";
    die "Expected on-disk $wanted" unless ($fields{scope} // '') eq 'on-disk' && ($fields{state} // '') eq $wanted;
    return $fields{state};
}
sub download {
    my ($ftp, $source) = @_;
    $ftp->get('object.bin', "$work/download") or die "Download failed: " . $ftp->code;
    die "Unexpected download" unless compare($source, "$work/download") == 0;
}

my $held = fresh_session($greeting{normal});
$held->login('transfer', $password) && $held->binary or die 'Initial login failed';
my $control_port = $held->sockport;
my $previous;
my $last = $greeting{normal};
open my $out, '>', "$work/observations.tsv" or die $!;
print {$out} "phase\tport\tlistener_pid\ton_disk\tbefore_reload\tafter_reload\twrong_login\tbytes\tsha256\theld_client_port\n";
for my $phase (qw(normal active nepenthes restored)) {
    my $mode = $phase eq 'restored' ? 'normal' : $phase;
    system($selector, $mode, $profiles) == 0 or die "Cannot select $mode";
    my $disk = status($mode);
    my $before = connect_ftp() or die 'Unable to inspect current listener';
    my $old = greeting($before);
    die "Profile changed on the wire before reload: $old" unless $old eq $last;
    $before->quit;
    if ($phase ne 'normal') {
        system('proftpd', '-t', '-c', "$work/proftpd.conf") == 0 or die "Invalid $phase configuration";
        kill('HUP', $pid) == 1 or die "Cannot reload ProFTPD";
    }
    my $denied = fresh_session($greeting{$mode});
    my $new = greeting($denied);
    my $accepted = $denied->login('transfer', 'wrong');
    my $code = $denied->code;
    die "Expected login denial, got $code" if $accepted || $code != 530;
    $denied->quit;
    my $ftp = fresh_session($new);
    $ftp->login('transfer', $password) && $ftp->binary or die "$phase login failed";
    download($ftp, $previous) if defined $previous;
    my $payload = "$work/$phase.payload";
    $ftp->put($payload, 'object.bin') or die "$phase upload failed: " . $ftp->code;
    download($ftp, $payload);
    $ftp->quit;
    die "Unexpected server-side file" unless compare($payload, "$work/ftp-home/object.bin") == 0;
    download($held, $payload); # The original authenticated control connection, no reconnect.
    die 'Original control connection changed' unless $held->sockport == $control_port;
    my $hash = Digest::SHA->new(256)->addfile($payload, 'b')->hexdigest;
    print {$out} join("\t", $phase, $port, $pid, $disk, $old, $new, $code, -s $payload, $hash, $control_port), "\n";
    $previous = $payload;
    $last = $new;
}
$held->quit or die 'Failed to close original FTP session';
close $out or die $!;
PERL
cp -- "$work/observations.tsv" "$work/proftpd.version" "$output/"
cat "$output/observations.tsv"
