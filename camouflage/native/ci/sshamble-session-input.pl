#!/usr/bin/env perl
use strict;
use warnings;
use Encode qw(decode FB_CROAK);
use JSON::PP;

# Adapt an observed authenticated PTY to the v0.5.1 AuthResult schema.
# Keep the original identification, PTY bytes, and server proposal in the report.
my ($dir, $phase, $port) = @ARGV;
sub read_bytes {
    open my $file, '<:raw', "$dir/$_[0]" or die "$_[0]: $!";
    local $/;
    return scalar <$file>;
}
sub read_pairs {
    my ($name) = @_;
    my %pairs;
    for my $line (split /\n/, read_bytes($name)) {
        my ($key, $value) = split /\t/, $line, 2;
        die "Malformed or repeated field in $name: $line\n"
            if !defined($value) || exists $pairs{$key};
        $pairs{$key} = $value;
    }
    return %pairs;
}
my %app = read_pairs('application.tsv');
die "Application record does not confirm this authenticated session\n"
    unless $app{phase} eq $phase && $app{port} eq $port && length($app{username})
        && $app{auth_method} eq 'publickey' && $app{exec} eq 'ready';

my $ident = read_bytes('ssh.ident');
die "Expected one RFC 4253 server identification line\n"
    unless $ident =~ s/\A(SSH-2\.0-[\x20-\x7e]+)\r\n\z/$1/;
my $bytes = read_bytes('pty-output.txt');
die "Expected a nonempty PTY capture within the native 16 KiB stream limit\n"
    unless length($bytes) && length($bytes) <= 16384;
# Both admitted fixtures emit UTF-8. Reject invalid input rather than silently
# discarding evidence. For valid UTF-8 this follows auth.CleanSessionOutput.
my $session = decode('UTF-8', $bytes, FB_CROAK);
1 while $session =~ s/\x00|\\u0000//g;
$session =~ s/\A\p{White_Space}+|\p{White_Space}+\z//g;

my %fields = (
    'KEX algorithms' => 'kexAlgos', 'host key algorithms' => 'hostKeyAlgos',
    'ciphers ctos' => 'cipherC2S', 'ciphers stoc' => 'cipherS2C',
    'MACs ctos' => 'macC2S', 'MACs stoc' => 'macS2C',
    'compression ctos' => 'compC2S', 'compression stoc' => 'compS2C',
    'languages ctos' => 'langC2S', 'languages stoc' => 'langS2C',
);
my %proposal = read_pairs('server-kex.tsv');
my %kex;
for my $field (keys %fields) {
    die "Missing server proposal: $field\n" unless exists $proposal{$field};
    my $value = $proposal{$field};
    die "Empty server proposal: $field\n" unless length($value) || $field =~ /^languages /;
    $kex{$fields{$field}} = [split /,/, $value];
}
die "Unexpected server proposal fields\n" unless keys(%fields) == keys(%proposal);
my $record = {
    host => '127.0.0.1', port => int($port), version => $ident, kex => \%kex,
    user => $app{username}, sessionUser => $app{username},
    sessionMethod => $app{auth_method}, sessionOutput => $session,
};
print JSON::PP->new->utf8->canonical->encode($record), "\n";
