package Koha::Plugin::Pro::Koha::Shout::Sign;

# Signs and checks every message between this Koha and the master site.
#
# Signature = hex HMAC-SHA256, keyed with this client's own key, of these lines joined by "\n":
#   shout-v1, METHOD, path (with any query string), unix time, nonce, hex SHA-256 of the raw body
# It travels in the X-Shout-App, X-Shout-Time, X-Shout-Nonce and X-Shout-Signature headers.
# The master site must build exactly the same string. Core Perl only, so this is unit tested.

use Modern::Perl;
use Digest::SHA qw(hmac_sha256_hex sha256_hex);

our $MAX_SKEW = 300;    # seconds a message stays valid, either side of now

# $n random bytes from the system, as lower-case hex.
sub random_hex {
    my ($n) = @_;
    open my $fh, '<:raw', '/dev/urandom' or die "Shout: no random source: $!";
    my $bytes;
    my $got = read( $fh, $bytes, $n );
    die "Shout: short read from random source" unless defined $got && $got == $n;
    return unpack 'H*', $bytes;
}

sub signature {
    my (%m) = @_;
    my $text = join "\n", 'shout-v1', uc $m{method}, $m{path}, $m{time}, $m{nonce}, sha256_hex( $m{body} // '' );
    return hmac_sha256_hex( $text, $m{key} );
}

# The headers for a message we send. "body" must be the encoded bytes that go on the wire.
sub headers {
    my (%m) = @_;
    $m{time}  //= time;
    $m{nonce} //= random_hex(16);
    return {
        'X-Shout-App'       => $m{app_id},
        'X-Shout-Time'      => $m{time},
        'X-Shout-Nonce'     => $m{nonce},
        'X-Shout-Signature' => signature(%m),
    };
}

# True when the signature is right and the time is close to now. The caller must then refuse
# a nonce it has already seen, which is what stops a captured message being replayed.
sub check {
    my (%m) = @_;
    for my $k (qw(key method path time nonce signature)) {
        return ( 0, 'missing' ) unless defined $m{$k} && length $m{$k};
    }
    return ( 0, 'malformed' )
        unless $m{time} =~ /\A[0-9]{1,12}\z/ && $m{nonce} =~ /\A[0-9a-f]{32}\z/ && $m{signature} =~ /\A[0-9a-f]{64}\z/;
    return ( 0, 'bad_signature' ) unless _same( $m{signature}, signature(%m) );
    my $now = $m{now} // time;
    return ( 0, 'expired' ) if abs( $now - $m{time} ) > $MAX_SKEW;
    return ( 1, undef );
}

# Compares without stopping at the first difference, so timing gives nothing away.
sub _same {
    my ( $a, $b ) = @_;
    return 0 unless length $a == length $b;
    my $diff = 0;
    $diff |= ord( substr $a, $_, 1 ) ^ ord( substr $b, $_, 1 ) for 0 .. length($a) - 1;
    return $diff == 0;
}

1;
