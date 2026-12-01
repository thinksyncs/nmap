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

local $SIG{ALRM} = sub { die "Timed out waiting for the HTTP frontend\n" };
alarm 5;
my $client;
until ($client = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $port)) {
    sleep 0.025;
}
# The slash distinguishes HTTP before the rest of the request line arrives.
# A client which needs its first bytes forwarded must beat the 2 s inspection window.
my $prefix = 'OPTIONS /';
$SIG{ALRM} = sub { die "The HTTP prefix did not reach the backend within 1.5 s\n" };
alarm 1.5;
print {$client} $prefix or die "send prefix: $!";
my $app = $backend->accept() or die "accept: $!";
expect_bytes($app, $prefix);

$SIG{ALRM} = sub { die "Timed out completing the split HTTP exchange\n" };
alarm 5;
my $rest = "state HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/octet-stream\r\n"
         . "Content-Length: 4\r\n\r\nA\x00B\n";
print {$client} $rest or die "send request: $!";
expect_bytes($app, $rest);
my $reply = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n";
print {$app} $reply or die "send reply: $!";
expect_bytes($client, $reply);
alarm 0;
print "Active HTTP forwarded the incomplete OPTIONS prefix, binary body and reply\n";
