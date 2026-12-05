#!/usr/bin/env bash
# Verify a completed --managed-pair application trial before packaging its binaries.
set -euo pipefail
if [[ $# != 1 || $1 != /* ]]; then
    echo "Usage: $0 ABSOLUTE_WORK_DIRECTORY" >&2
    exit 2
fi
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
exec perl - "$1" "$here/../ci/sshamble-session-input.pl" <<'PERL'
use strict;
use warnings;
use Digest::SHA;
use JSON::PP;

my ($work, $adapter) = @ARGV;
sub bytes {
    open my $f, '<:raw', $_[0] or die "$_[0]: $!\n";
    local $/;
    return scalar <$f>;
}
sub pairs {
    my ($path) = @_;
    my %r;
    for my $line (split /\n/, bytes($path)) {
        my ($k,$v) = $line =~ /\A([a-z][a-z_0-9]*)\t([^\t\r\n]+)\z/;
        die "$path: malformed or duplicate field\n" unless defined($k) && !exists $r{$k};
        $r{$k} = $v;
    }
    return %r;
}
sub binary_hash {
    my ($path) = @_;
    -f $path && -x $path or die "$path: missing executable\n";
    open my $f, '<:raw', $path or die "$path: $!\n";
    return Digest::SHA->new(256)->addfile($f)->hexdigest;
}

my $client = binary_hash("$work/pair/ssh-managed");
my $worker = binary_hash("$work/pair/sshd-session-managed");
my %opts = pairs("$work/report/managed-client-options.tsv");
die "Managed client requires a strict host pin and RequestNoMoreSessions=yes\n"
    unless ($opts{stricthostkeychecking} // '') =~ /\A(?:yes|true)\z/
        && ($opts{requestnomoresessions} // '') eq 'yes';
my ($base, $stock_ident, $proposal, $previous);
my @rows = ("phase\tport\tnmap_product\tsshamble_session");
for my $phase (qw(baseline name_only notice_only combined restored)) {
    my $dir = "$work/report/phases/$phase";
    my %a = pairs("$dir/application.tsv");
    my $named = $phase eq 'name_only' || $phase eq 'combined';
    my $notice = $phase eq 'notice_only' || $phase eq 'combined';
    $base //= { %a };
    $stock_ident //= bytes("$dir/ssh.ident");
    $proposal //= bytes("$dir/server-kex.tsv");
    die "$phase: invalid listener, host pin or binary fingerprint\n"
        unless ($a{port} // '') =~ /\A[1-9][0-9]{0,4}\z/ && $a{port} <= 65535
            && ($a{listener_pid} // '') =~ /\A[1-9][0-9]*\z/
            && !grep { ($a{$_} // '') !~ /\A[0-9a-f]{64}\z/ }
                qw(host_key_sha256 common_config_sha256 session_sha256 sftp_sha256 sftp_previous_sha256);
    my %expected = (
        phase => $phase, printmotd => $notice ? 'yes' : 'no',
        client_sha256 => $client, session_sha256 => $named ? $worker : $base->{session_sha256},
        auth_method => 'publickey', auth_methods_offered => 'publickey', exec => 'ready',
        exec_no_more_sessions => 'sent_and_received', idle_no_more_sessions => 'sent_and_received',
        idle_session_channels => '0', mux_authenticated_connections => '1', mux_session_channels => '2',
        mux_no_more_sessions => '0', wrong_key_exit => '255', wrong_pin_exit => '255', sftp_bytes => '65536',
        map { $_ => $base->{$_} } qw(port listener_pid username host_key_sha256 common_config_sha256)
    );
    for my $key (sort keys %expected) {
        die "$phase: missing or inconsistent $key\n" unless defined($a{$key}) && $a{$key} eq $expected{$key};
    }
    die "$phase: SSH identification or proposal differs\n"
        unless $stock_ident =~ /\ASSH-2\.0-OpenSSH_[\x20-\x7e]+\r\n\z/ && $worker ne $base->{session_sha256}
            && bytes("$dir/ssh.ident") eq ($named ? "SSH-2.0-SSHTroll\r\n" : $stock_ident)
            && length($proposal) && bytes("$dir/server-kex.tsv") eq $proposal;
    die "$phase: SFTP contents did not persist across phases\n"
        if (defined($previous) && $a{sftp_previous_sha256} ne $previous) || $a{sftp_sha256} eq $a{sftp_previous_sha256};
    $previous = $a{sftp_sha256};

    my $product = $named ? 'SSHTroll ssh honeypot' : 'OpenSSH';
    my $category = $notice ? 'session_known_honeypots' : 'session_unknown';
    my $row = join "\t", $phase, $a{port}, $product, $category;
    die "$phase: unexpected observer results\n" unless bytes("$dir/detectors/results.tsv") eq "$rows[0]\n$row\n";
    my $run = q{/nmaprun[@scanner='nmap' and @version='7.992SVN']};
    my $host = "$run/host[status/\@state='up' and address/\@addr='127.0.0.1']";
    my $port = "$host/ports/port[\@protocol='tcp' and \@portid='$a{port}' and state/\@state='open']";
    my $test = "count($run/host)=1 and count($run/host/ports/port)=1 and $run/runstats/finished/\@exit='success'"
        . " and count($port/service[\@name='ssh' and \@method='probed' and \@product='$product'])=1";
    open my $xml, '-|', 'xmllint', '--nonet', '--xpath', $test, "$dir/detectors/nmap.xml" or die "xmllint: $!";
    my $valid = <$xml> // '';
    close $xml && $valid =~ /\Atrue\s*\z/ or die "$phase: raw Nmap record differs\n";
    opendir my $sessions, "$dir/detectors/sshamble" or die "$phase: missing SSHamble output\n";
    my @categories = grep { /\Asession_.*\.jsonl\z/ } readdir $sessions;
    die "$phase: ambiguous SSHamble classification\n" unless @categories == 1 && $categories[0] eq "$category.jsonl";
    my $r = decode_json(bytes("$dir/detectors/sshamble/$category.jsonl"));
    open my $adapted, '-|', $^X, $adapter, $dir, $phase, $a{port} or die "$phase: $adapter: $!";
    my $captured = do { local $/; <$adapted> };
    close $adapted && $captured eq bytes("$dir/detectors/sshamble-input.jsonl")
        or die "$phase: SSHamble input differs from the authenticated capture\n";
    my $input = decode_json($captured);
    die "$phase: raw SSHamble session differs\n" unless $r->{host} eq '127.0.0.1' && $r->{port} eq $a{port}
        && "$r->{version}\r\n" eq bytes("$dir/ssh.ident") && $r->{sessionMethod} eq 'publickey'
        && $r->{sessionUser} eq $a{username} && length($r->{sessionOutput}) && $r->{sessionOutput} eq $input->{sessionOutput};
    push @rows, $row;
}
print "$_\n" for @rows;
PERL
