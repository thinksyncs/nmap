#!/usr/bin/env bash
set -euo pipefail
umask 077
if [[ $# != 1 || $1 != /* || ! -d $1 ]]; then
    echo "Usage: $0 ABSOLUTE_WORK_DIRECTORY" >&2
    exit 2
fi
mkdir -p -- "$1/report"
exec perl - "$1/report" <<'PERL'
use strict;
use warnings;
use Fcntl qw(:flock);
use File::Temp qw(tempfile);

my ($report) = @ARGV;
open my $lock, '<', $report or die "$report: $!";
flock $lock, LOCK_EX or die "lock $report: $!";

sub publish {
    my ($name, @lines) = @_;
    my ($file, $temp) = tempfile('.camouflage-XXXXXXXX', DIR => $report, UNLINK => 1);
    print {$file} map { "$_\n" } @lines or die "write $name: $!";
    close $file or die "close $name: $!";
    rename $temp, "$report/$name" or die "publish $name: $!";
}
# Revoke the previous selection before reading a rerun's measurements.
publish('eligible-workers.txt');

sub application {
    my ($phase) = @_;
    my $path = "$report/phases/$phase/application.tsv";
    open my $file, '<', $path or die "$phase: missing application.tsv\n";
    my %app;
    while (<$file>) {
        chomp;
        my ($key, $value) = /\A([a-z][a-z0-9_]*)\t([^\t\r\n]+)\z/;
        die "$phase: malformed or repeated application field\n"
            unless defined($key) && !exists($app{$key});
        $app{$key} = $value;
    }
    return \%app;
}

sub observation {
    my ($phase, $port) = @_;
    my $path = "$report/phases/$phase/detectors/results.tsv";
    open my $file, '<', $path or die "$phase: missing detectors/results.tsv\n";
    my @lines = <$file>;
    chomp @lines;
    die "$phase: expected one completed detector result\n"
        unless @lines == 2 && $lines[0] eq "phase\tport\tnmap_product\tsshamble_session";
    my @values = split /\t/, $lines[1], -1;
    die "$phase: malformed or mismatched detector result\n"
        unless @values == 4 && $values[0] eq $phase && $values[1] eq $port
            && $values[2] !~ /[[:cntrl:]]/ && $values[3] =~ /\Asession_[a-z0-9_]+\z/;
    # The producer writes this row only for a completed, probed SSH service and
    # a verified SSHamble record. A completed probe may have no product label.
    return [@values[2,3]];
}

my @phases = qw(baseline name_only notice_only combined sshesame_name_only sshesame_combined restored);
my (%observed, $baseline, $previous);
eval {
    for my $phase (@phases) {
        my $app = application($phase);
        # The fixture has already checked authentication, native SSH session guards,
        # and transfer contents. Reconcile its receipts across the seven phases.
        my %expected = (phase => $phase, auth_method => "publickey", exec => "ready",
            sftp_bytes => "65536", printmotd => $phase =~ /notice_only|combined/ ? "yes" : "no");
        for my $key (sort keys %expected) {
            die "$phase: missing or invalid $key\n"
                unless defined $app->{$key} && $app->{$key} eq $expected{$key};
        }
        die "$phase: invalid port, listener or username\n"
            unless ($app->{port} // '') =~ /\A[1-9][0-9]{0,4}\z/ && $app->{port} <= 65535
                && ($app->{listener_pid} // '') =~ /\A[1-9][0-9]*\z/ && length($app->{username} // '');
        for my $key (qw(host_key_sha256 common_config_sha256 sftp_previous_sha256 sftp_sha256)) {
            die "$phase: malformed $key\n" unless ($app->{$key} // '') =~ /\A[0-9a-f]{64}\z/;
        }
        $baseline //= $app;
        for my $key (qw(port listener_pid username host_key_sha256 common_config_sha256)) {
            die "$phase: $key differs from baseline\n" unless $app->{$key} eq $baseline->{$key};
        }
        die "$phase: SFTP state differs from the previous write\n"
            if defined($previous) && $app->{sftp_previous_sha256} ne $previous;
        die "$phase: no distinct SFTP write recorded\n"
            if $app->{sftp_sha256} eq $app->{sftp_previous_sha256};
        $previous = $app->{sftp_sha256};
        $observed{$phase} = observation($phase, $app->{port});
    }
};
my $error = $@;
my @bad_controls;
unless ($error) {
    for my $phase (qw(baseline notice_only restored)) {
        my ($product, $session) = @{$observed{$phase}};
        my $expected = $phase eq 'notice_only' ? 'session_known_honeypots' : 'session_unknown';
        push @bad_controls, $phase unless $product eq 'OpenSSH' && $session eq $expected;
    }
}

my @rows = (join "\t", qw(worker status controls name_only_nmap name_only_sshamble combined_nmap combined_sshamble));
my @eligible;
for my $worker (qw(sshtroll sshesame)) {
    my $prefix = $worker eq 'sshtroll' ? '' : 'sshesame_';
    my $binary = "sshd-session-$worker";
    my @name = @{$observed{"${prefix}name_only"} // ['', '']};
    my ($product, $session) = @{$observed{"${prefix}combined"} // ['', '']};
    my $controls = $error ? 'incomplete' : @bad_controls ? join(',', @bad_controls) : 'passed';
    my $status = 'not_eligible';
    if ($error) {
        $status = 'incomplete';
    } elsif (!@bad_controls && $session eq 'session_known_honeypots' &&
            ($product eq 'SSHTroll ssh honeypot' || $product eq 'Kojoney SSH honeypot')) {
        $status = 'eligible';
        push @eligible, $binary;
    }
    push @rows, join "\t", $binary, $status, $controls, @name, $product, $session;
}
publish('camouflage.tsv', @rows);
if ($error) {
    print STDERR "Incomplete camouflage evidence: $error";
    exit 2;
}
unless (@eligible) {
    print STDERR @bad_controls ? "Unexpected control results: @bad_controls\n"
        : "No worker received both required honeypot classifications in its combined phase\n";
    exit 1;
}
publish('eligible-workers.txt', @eligible);
PERL
