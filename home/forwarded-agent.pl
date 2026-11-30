# Find a live forwarded SSH agent. See home/ssh-agent.nix.
#
# usage: forwarded-agent LINK
# Points LINK at the newest forwarded agent that answers and exits 0; exits 1
# when none does. sshd (OpenSSH 10.1+) creates them as
# ~/.ssh/agent/s.<random>.sshd.<random>.
#
# The probe is a real round trip, not a connect: a client that went to sleep
# leaves an sshd behind that still accepts connections and never answers. It
# asks for the "query" extension because that never touches the vault, so it
# cannot raise a prompt. Any reply, including FAILURE, means alive.
use strict;
use warnings;
use IO::Socket::UNIX;

my $link = shift or die "usage: forwarded-agent LINK\n";
my $body = pack('C N/a*', 27, 'query');
my $msg  = pack('N/a*', $body);

sub alive {
    my ($path) = @_;
    my $ok = eval {
        local $SIG{ALRM} = sub { die "timeout\n" };
        local $SIG{PIPE} = 'IGNORE';
        alarm 2;
        my $s = IO::Socket::UNIX->new(Type => SOCK_STREAM, Peer => $path) or die "connect\n";
        syswrite($s, $msg) or die "write\n";
        my $n = sysread($s, my $buf, 5);
        alarm 0;
        defined $n && $n > 0;
    };
    alarm 0;
    return $ok;
}

my %mtime = map { $_ => (lstat)[9] // 0 } grep { -S && -O } glob('~/.ssh/agent/s.*.sshd.*');
for my $sock (sort { $mtime{$b} <=> $mtime{$a} } keys %mtime) {
    next unless alive($sock);
    exit 0 if (readlink($link) // '') eq $sock;
    # Rename over the old link, so a concurrent ssh never sees it missing.
    my $tmp = "$link.$$";
    (symlink($sock, $tmp) && rename($tmp, $link)) or die "cannot update $link: $!\n";
    exit 0;
}
exit 1;
