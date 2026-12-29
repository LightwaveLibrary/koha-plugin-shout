package Koha::Plugin::Pro::Koha::Shout::Pairing;

# The three things that identify this Koha to the master site:
#   app ID  names it. Permanent and not secret.
#   key     signs every message. Never shown to anyone.
#   code    proves that whoever clicks Add Client also controls this Koha. Works once, for
#           30 minutes. The master site counts wrong tries and locks the code after 5.

use Modern::Perl;
use Koha::Plugin::Pro::Koha::Shout::Sign;

our $CODE_MINUTES = 30;

# Letters and digits without the lookalikes I, L, O, U, 0 and 1. 256 is not a multiple of 30,
# so new_code() throws away the few byte values that would make some characters likelier.
our $ALPHABET = 'ABCDEFGHJKMNPQRSTVWXYZ23456789';

# A random (version 4) UUID.
sub new_app_id {
    my $h = Koha::Plugin::Pro::Koha::Shout::Sign::random_hex(16);
    substr( $h, 12, 1 ) = '4';
    substr( $h, 16, 1 ) = sprintf '%x', ( hex( substr $h, 16, 1 ) & 0x3 ) | 0x8;
    return join '-', unpack 'A8 A4 A4 A4 A12', $h;
}

sub new_key { return Koha::Plugin::Pro::Koha::Shout::Sign::random_hex(32) }

# Eight characters shown in two groups, such as K7QM-4XRT.
sub new_code {
    my $n     = length $ALPHABET;
    my $limit = 256 - 256 % $n;
    my $code  = '';
    while ( length $code < 8 ) {
        my $byte = hex Koha::Plugin::Pro::Koha::Shout::Sign::random_hex(1);
        next if $byte >= $limit;
        $code .= substr $ALPHABET, $byte % $n, 1;
    }
    return substr( $code, 0, 4 ) . '-' . substr( $code, 4 );
}

1;
