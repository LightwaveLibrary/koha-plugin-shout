use Modern::Perl;
use Test::More;
eval { require HTML::Scrubber; 1 } or plan skip_all => 'HTML::Scrubber is not installed';
require Koha::Plugin::Pro::Koha::Shout::Posts;
require Koha::Plugin::Pro::Koha::Shout::Hub;
sub problem { Koha::Plugin::Pro::Koha::Shout::Posts::problem(@_) // 'fine' }
my %ok = ( action => 'publish', post_id => '0a1b2c3d-0000-4000-8000-00000000000a', revision => 1, where => 'opac',
    start => '2028-02-29', end => undef, branches => [''], contents => [ { lang => 'default', title => 'T', html => '<p>x</p>' } ] );
is problem( {%ok} ), 'fine', 'a good post';
is problem( { action => 'withdraw', post_id => $ok{post_id} } ), 'fine', 'a withdrawal';
my @bad = (
    [ post_id => "1 OR 1=1" ], [ action => 'drop' ], [ revision => 0 ], [ revision => '1;' ], [ where => 'slip' ],
    [ start => '2027-02-29' ], [ start => '2027-1-1' ], [ start => undef ], [ end => '2028-02-28' ],
    [ branches => [] ], [ branches => ['12345678901'] ], [ branches => [undef] ], [ contents => [] ],
    [ contents => [ { lang => 'es', title => 'T', html => 'x' } ] ],
    [ contents => [ { lang => 'default', title => 'T' x 251, html => 'x' } ] ],
    [ contents => [ $ok{contents}[0], $ok{contents}[0] ] ],
);
isnt problem( { %ok, @$_ } ), 'fine', "refused: $_->[0]" for @bad;

my $l = Koha::Plugin::Pro::Koha::Shout::Posts::localize(
    [ { lang => 'default', title => 'E' }, { lang => 'es', title => 'S' }, { lang => 'fr-CA', title => 'Q' } ],
    [qw(en es-ES fr-FR fr-CA)] );
is_deeply [ map { "$_->{lang}=$_->{title}" } @$l ], [ 'default=E', 'es-ES=S', 'fr-CA=Q' ], 'translations matched to installed languages';

sub url { Koha::Plugin::Pro::Koha::Shout::Hub::clean_url(@_) // 'no' }
is url(' https://Shout.example.org/ '), 'https://shout.example.org', 'address tidied';
is url($_), 'no', "refused address $_" for 'http://x.org', 'https://x.org/path', 'https://u:p@x.org', 'https://', 'file:///etc/passwd', undef // '';
done_testing;
