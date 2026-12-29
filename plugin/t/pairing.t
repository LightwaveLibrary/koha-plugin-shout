use Modern::Perl;
use Test::More;
use Koha::Plugin::Pro::Koha::Shout::Sign;
use Koha::Plugin::Pro::Koha::Shout::Pairing;
my $S = 'Koha::Plugin::Pro::Koha::Shout::Sign';
my $P = 'Koha::Plugin::Pro::Koha::Shout::Pairing';
no strict 'refs';

like &{"${P}::new_app_id"}(), qr/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, 'app ID is a v4 UUID' for 1 .. 20;
like &{"${P}::new_key"}(), qr/\A[0-9a-f]{64}\z/, 'key is 256 bits';
my %seen;
for ( 1 .. 500 ) {
    my $c = &{"${P}::new_code"}();
    $c =~ /\A[A-HJKMNP-TV-Z2-9]{4}-[A-HJKMNP-TV-Z2-9]{4}\z/ or fail("bad code $c");
    $seen{$c}++;
}
is keys %seen, 500, 'codes do not repeat';

my %m = ( key => 'k' x 64, method => 'POST', path => '/api/v1/contrib/shout/notice', time => 1000, nonce => 'a' x 32, body => '{}' );
my $sig = &{"${S}::signature"}(%m);
# Fixed value the Rust master site must reproduce.
is $sig, 'cfed319bbc00074f09f3dd4f5eab30a1374808c97d76c854b93ae1f9671266dc', 'known signature';
my $check = sub { my ( $ok, $why ) = &{"${S}::check"}( %m, signature => $sig, now => 1000, @_ ); $ok ? 'ok' : $why };
is $check->(), 'ok', 'good message';
is $check->( now => 1300 ), 'ok', 'five minutes is still fine';
is $check->( now => 1301 ), 'expired', 'too old';
is $check->( now => 699 ), 'expired', 'too far ahead';
is $check->( body => '{"x":1}' ), 'bad_signature', 'changed body';
is $check->( path => '/other' ), 'bad_signature', 'changed path';
is $check->( method => 'GET' ), 'bad_signature', 'changed method';
is $check->( nonce => 'b' x 32 ), 'bad_signature', 'changed nonce';
is $check->( key => 'x' x 64 ), 'bad_signature', 'another client\'s key';
is $check->( signature => undef ), 'missing', 'no signature';
is $check->( nonce => "a\n" ), 'malformed', 'odd nonce';
my $h = &{"${S}::headers"}( %m, app_id => 'app' );
is $h->{'X-Shout-Signature'}, $sig, 'headers carry the signature';
done_testing;
