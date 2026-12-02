#!/usr/bin/env perl
use strict;
use warnings;
use IO::Socket::INET;
use Time::HiRes qw(alarm sleep);

my ($service) = @ARGV;
die "Usage: $0 /path/to/service-camouflage-http\n" unless @ARGV == 1;

sub listener {
    my $socket = IO::Socket::INET->new(
        LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 1
    ) or die "listen: $!";
    return $socket;
}

sub expect_bytes {
    my ($socket, $expected) = @_;
    my $received = '';
    while (length($received) < length($expected)) {
        my $count = sysread($socket, my $chunk, length($expected) - length($received));
        die "Incomplete HTTP data\n" unless $count;
        $received .= $chunk;
    }
    die "HTTP bytes changed during forwarding\n" unless $received eq $expected;
}

my $backend = listener();
my $frontend = listener();
my $port = $frontend->sockport;
close $frontend;
my $pid = fork();
defined $pid or die "fork: $!";
if ($pid == 0) {
    exec $service, 'active', "127.0.0.1:$port", '127.0.0.1:' . $backend->sockport;
    die "exec $service: $!";
}
END {
    if ($pid) {
        local $?;
        kill 'TERM', $pid;
        waitpid $pid, 0;
    }
}

sub connect_frontend {
    local $SIG{ALRM} = sub { die "Timed out waiting for the HTTP frontend\n" };
    alarm 5;
    my $client;
    until ($client = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $port)) {
        sleep 0.025;
    }
    alarm 0;
    return $client;
}

# Each split falls at the first byte which rules out a matching SIP request.
for my $parts (['OPTIONS /', 'state HTTP/1.1'],
               ['OPTIONS sip:example.test H', 'TTP/1.1'],
               ['OPTIONS sips:example.test H', 'TTP/1.1'],
               ['OPTIONS sipp', 'ing:sample HTTP/1.1']) {
    my ($prefix, $tail) = @$parts;
    my $client = connect_frontend();
    local $SIG{ALRM} = sub { die "'$prefix' did not reach the backend within 1.5 s\n" };
    alarm 1.5;
    print {$client} $prefix or die "send prefix: $!";
    my $app = $backend->accept() or die "accept: $!";
    expect_bytes($app, $prefix);

    $SIG{ALRM} = sub { die "Timed out completing the split HTTP exchange\n" };
    alarm 5;
    my $rest = "$tail\r\nHost: localhost\r\nContent-Type: application/octet-stream\r\n"
             . "Content-Length: 4\r\n\r\nA\x00B\n";
    print {$client} $rest or die "send request: $!";
    expect_bytes($app, $rest);
    my $reply = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n";
    print {$app} $reply or die "send reply: $!";
    expect_bytes($client, $reply);
    alarm 0;
    print "Forwarded '$prefix', binary body and reply\n";
}

my $client = connect_frontend();
local $SIG{ALRM} = sub { die "Timed out waiting for the fragmented SIPS reply\n" };
alarm 5;
print {$client} 'OPTIONS sips' or die "send SIPS prefix: $!";
sleep 0.05;
print {$client} ":example.test SIP/2.0\r\n\r\n" or die "send SIPS line: $!";
my $expected = "HTTP/1.0 200 OK\r\nAllow: OPTIONS, GET, HEAD, POST\r\n"
             . "Content-Length: 0\r\nConnection: close\r\n\r\n";
expect_bytes($client, $expected);
my $trailing = sysread($client, my $byte, 1);
die "Expected end of SIPS reply\n" unless defined $trailing && $trailing == 0;
alarm 0;
print "Fragmented SIPS reply matched byte for byte\n";
