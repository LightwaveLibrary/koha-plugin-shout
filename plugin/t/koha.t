# Runs the plugin inside a real Koha: its database, its news objects, its settings page.
# Needs Koha's source on the include path, KOHA_CONF pointing at a SCRATCH database, and
# SHOUT_TEST_KOHA=1. It adds and deletes news, so never point it at a live library.
use Modern::Perl;
use Test::More;
plan skip_all => 'set SHOUT_TEST_KOHA=1 with a scratch Koha' unless $ENV{SHOUT_TEST_KOHA};
use JSON ();
use HTTP::Response;
use CGI;
require C4::Context;
require Koha::AdditionalContents;
require Koha::Plugin::Pro::Koha::Shout;
my $J = JSON->new->utf8;

# A pretend master site that checks signatures the way the real one must.
package FakeHub {
    sub new { bless { queue => [], seen => [], codes => {} }, shift }
    sub request {
        my ( $s, $r ) = @_;
        my $path = $r->uri->path;
        my $d    = $J->decode( $r->content );
        $s->{key} //= $d->{key};
        my ($ok) = Koha::Plugin::Pro::Koha::Shout::Sign::check( key => $s->{key}, method => $r->method, path => $path,
            time => $r->header('X-Shout-Time'), nonce => $r->header('X-Shout-Nonce'),
            signature => $r->header('X-Shout-Signature'), body => $r->content );
        return HTTP::Response->new(401) if !$ok || $s->{refuse};
        push @{ $s->{seen} }, [ $path, $d ];
        my $a = $path =~ /sync$/ ? { organizations => [ { id => 7, name => 'Harbor <Consortium>' } ], deliveries => shift @{ $s->{queue} } || [], more => @{ $s->{queue} } ? \1 : \0 } : { ok => \1 };
        return HTTP::Response->new( 200, 'OK', undef, $J->encode($a) );
    }
}

package main;
my $dbh = C4::Context->dbh;
$dbh->do("REPLACE INTO systempreferences (variable, value) VALUES ('OPACLanguages','en,es-ES'), ('StaffInterfaceLanguages','en')");
$dbh->do("INSERT IGNORE INTO branches (branchcode, branchname) VALUES ('SHA','Shout A'), ('SHB','Shout B')");
my $hub = FakeHub->new;
my $p   = Koha::Plugin::Pro::Koha::Shout->new( { enable_plugins => 1, cgi => CGI->new } );
$p->{shout_ua} = $hub;
$p->uninstall;
$dbh->do("DELETE FROM plugin_data WHERE plugin_class LIKE '%Shout'");
$dbh->do("DELETE FROM additional_contents WHERE code LIKE 'shout%'");
ok $p->install, 'installs';
my ( $id, $key ) = map { $p->retrieve_data($_) } qw(app_id key);
ok $p->upgrade, 'upgrades';
is_deeply [ map { $p->retrieve_data($_) } qw(app_id key) ], [ $id, $key ], 'upgrading keeps the app ID and key';

is_deeply [ $p->sync ], [ 0, 'not_connected' ], 'nothing is sent before Connect';
my ($code) = $p->connect_hub;
like $code, qr/^\w{4}-\w{4}$/, 'connected with a code';
is $hub->{seen}[0][1]{code}, $code, 'the master site got the code';
is scalar( grep { $_->{code} =~ /^SH[AB]$/ } @{ $hub->{seen}[0][1]{branches} } ), 2, 'and the branches';

my $own = Koha::AdditionalContent->new( { category => 'news', code => 'own', location => 'opac_only', published_on => '2026-01-01' } )->store;
$own->translated_contents( [ { lang => 'default', title => 'Our own news', content => 'x' } ] );

my $post = '0a1b2c3d-0000-4000-8000-00000000000a';
my %d = ( delivery_id => 1, action => 'publish', post_id => $post, revision => 1, where => 'both', start => '2026-01-01', end => '2036-01-01',
    branches => [ 'SHA', 'SHB', 'NOPE' ], contents => [ { lang => 'default', title => 'Été & <b>', html => '<p onclick="x()">Hello ☂</p><script>1</script>' }, { lang => 'es', title => 'Hola', html => '<p>Hola</p>' } ] );
my $mine = sub { [ Koha::AdditionalContents->search( { code => "shout_$post" }, { order_by => 'branchcode' } )->as_list ] };
my $show = sub { my ( $lib, $lang ) = @_;
    [ map { $_->title } grep { $_->additional_content->code =~ /^shout/ } Koha::AdditionalContents->search_for_display( { category => 'news', location => [ 'opac_only', 'staff_and_opac' ], lang => $lang, library_id => $lib } )->as_list ] };

push @{ $hub->{queue} }, [ {%d} ];
is_deeply [ $p->sync ], [ 1, undef ], 'fetched';
is_deeply { map { $_->{branch} => $_->{status} } @{ $hub->{seen}[-1][1]{results}[0]{branches} } }, { SHA => 'published', SHB => 'published', NOPE => 'unknown_branch' }, 'told the master site what happened';
is scalar @{ $mine->() }, 2, 'one news item per branch';
my $n = $mine->()[0];
is $n->expirationdate, '2036-01-01', 'end date';
is $n->translated_content('default')->content, '<p>Hello ☂</p>', 'cleaned, accents and symbols intact';
is_deeply $show->( 'SHA', 'en' ), ['Été & <b>'], 'Koha shows it at its branch';
is_deeply $show->( 'SHA', 'es-ES' ), ['Hola'], 'in the reader\'s language';

push @{ $hub->{queue} }, [ {%d} ];
$p->sync;
is $mine->()[0]->id, $n->id, 'a repeat changes nothing';
push @{ $hub->{queue} }, [ { %d, revision => 2, branches => ['SHA'], contents => [ { lang => 'default', title => 'Fixed', html => 'y' } ] } ];
$p->sync;
is_deeply [ map { $_->id } @{ $mine->() } ], [ $n->id ], 'an edit keeps the same item and leaves dropped branches';
is_deeply $show->( 'SHA', 'es-ES' ), ['Fixed'], 'old translation gone';
{
    my $staff = sub { scalar grep { $_->title eq 'Fixed' } Koha::AdditionalContents->search_for_display( { category => 'news', location => [ 'staff_only', 'staff_and_opac' ], lang => 'en', library_id => 'SHA' } )->as_list };
    my $rev = 2;
    for ( [ opac => 0 ], [ both => 1 ], [ staff => 1 ], [ both => 1 ] ) {
        my ( $where, $seen ) = @$_;
        push @{ $hub->{queue} }, [ { %d, revision => ++$rev, where => $where, branches => ['SHA'], contents => [ { lang => 'default', title => 'Fixed', html => 'y' } ] } ];
        $p->sync;
        is $staff->(), $seen, "changed to $where: " . ( $seen ? 'on' : 'not on' ) . ' the staff home page';
    }
}
push @{ $hub->{queue} }, [ { %d, revision => 1, branches => ['SHA'] } ];
$p->sync;
is_deeply $show->( 'SHA', 'en' ), ['Fixed'], 'an older version cannot undo a newer one';

$mine->()[0]->delete;
push @{ $hub->{queue} }, [ { %d, revision => 9, branches => ['SHA'] } ];
$p->sync;
is $hub->{seen}[-1][1]{results}[0]{branches}[0]{status}, 'deleted_here', 'what staff deleted stays deleted';
is scalar @{ $mine->() }, 0, 'and is not put back';

push @{ $hub->{queue} }, [ { %d, post_id => 'nope' }, { %d, post_id => '0a1b2c3d-0000-4000-8000-00000000000b', branches => [''], start => '2036-01-01' } ];
{ local $SIG{__WARN__} = sub { }; $p->sync }
is_deeply [ map { $_->{reason} // 'ok' } @{ $hub->{seen}[-1][1]{results} } ], [ 'bad_id', 'ok' ], 'one bad post does not stop the next';
is_deeply $show->( 'SHA', 'en' ), [], 'not shown before its start date';
push @{ $hub->{queue} }, [ { action => 'withdraw', post_id => '0a1b2c3d-0000-4000-8000-00000000000b' } ];
$p->sync;
is( Koha::AdditionalContents->search( { code => { like => 'shout%' } } )->count, 0, 'withdrawn' );

# Sticky notes, first without Yellow Sticky, then with a real or pretend one.
{
    my $B = $Koha::Plugin::Pro::Koha::Shout::Notes::BOARD;
    $dbh->do( 'DELETE FROM plugin_data WHERE plugin_class = ?', undef, $B );
    my $id    = '0a1b2c3d-0000-4000-8000-0000000000c1';
    my $last  = sub { my $w = shift; ( grep { $_->[0] =~ /$w$/ } @{ $hub->{seen} } )[-1][1] };
    my $send  = sub { push @{ $hub->{queue} }, [ { %d, post_id => $id, branches => [ 'SHA', 'SHB' ], @_ } ]; $p->sync; $last->('results')->{results}[0] };
    my $texts = sub { [ { lang => 'default', title => 'Fair', html => 'x', note => shift }, { lang => 'es', title => 'Feria', html => 'x', note => 'Hoy' } ] };
    my $r = $send->( contents => $texts->('Book fair today') );
    is_deeply [ @$r{qw(ok note)} ], [ JSON::true, 'none' ], 'without Yellow Sticky the news still goes out';
    is $last->('sync')->{sticky}, 'no', 'and the master site knows';

    SKIP: {
        skip 'Yellow Sticky is not on the include path', 16 unless eval "require $B; 1";
        my $board = $B->new( { enable_plugins => 1 } );
        $board->uninstall; $board->install;
        $dbh->do( "REPLACE INTO plugin_data (plugin_class, plugin_key, plugin_value) VALUES (?, '__ENABLED__', 1)", undef, $B );
        my $up = sub { "${B}::Notes"->list( dbh => $dbh, table => $board->notes_table ) };
        $p->sync;
        is $last->('sync')->{sticky}, 'yes', 'Yellow Sticky was turned on';
        is_deeply $last->('sync')->{notes}, [ { post_id => $id, note => 'posted' } ], 'so the waiting note goes up';
        my ($n) = @{ $up->() };
        is_deeply [ @$n{qw(body created_by_name)} ], [ 'Book fair today', 'Koha Shout' ];
        is $n->{texts}{es}{body}, 'Hoy', 'translated';
        is scalar @{ $n->{news_ids} }, 2, 'points to both branches\' news';
        $r = $send->( revision => 2, contents => $texts->('Moved to Friday') );
        is_deeply [ $r->{note}, map { $_->{body} } @{ $up->() } ], [ 'posted', 'Moved to Friday' ], 'an edit changes the note';
        $send->( revision => 1, contents => $texts->('Old') );
        is $up->()[0]{body}, 'Moved to Friday', 'an older one does not';
        $dbh->do( 'DELETE FROM ' . $board->notes_table );
        $p->sync;
        is $last->('sync')->{notes}[0]{note}, 'peeled', 'staff peeled it off';
        is $send->( revision => 3, contents => $texts->('Again') )->{note}, 'peeled';
        is scalar @{ $up->() }, 0, 'and it stays off';
        $r = $send->( revision => 4 );
        ok $r->{ok} && !exists $r->{note}, 'edited to have no note';

        $dbh->do( 'INSERT INTO ' . $board->notes_table . " (body, created_on) VALUES ('x', NOW())" ) for 1 .. 10;
        is $send->( revision => 5, contents => $texts->('Full') )->{note}, 'full', 'no room on the board';
        $dbh->do( 'DELETE FROM ' . $board->notes_table . ' LIMIT 1' );
        $p->sync;
        is $up->()[9]{body}, 'Full', 'up as soon as there is room';
        $_->delete for Koha::AdditionalContents->search( { code => "shout_$id" } )->as_list;
        $p->sync;
        is scalar @{ $up->() }, 9, 'the note goes when staff delete the news';
        $id =~ s/c1$/c2/;
        $send->( contents => $texts->('Two') );
        push @{ $hub->{queue} }, [ { action => 'withdraw', post_id => $id } ]; $p->sync;
        is scalar @{ $up->() }, 9, 'or when the post is taken down';
        $dbh->do( "UPDATE plugin_data SET plugin_value = 0 WHERE plugin_class = ? AND plugin_key = '__ENABLED__'", undef, $B );
        is $p->about_this_koha->{sticky}, 'no', 'turned off again';
        $board->uninstall;
        $dbh->do( 'DELETE FROM plugin_data WHERE plugin_class = ?', undef, $B );
    }
    $dbh->do("DELETE FROM additional_contents WHERE code LIKE 'shout\\_%c1' OR code LIKE 'shout\\_%c2'");
}

# Positions: a new shout is at 0 and first, the rest keeps its order, and uninstalling undoes it.
{
    $dbh->do("DELETE FROM additional_contents WHERE code LIKE 'shout%'");
    $dbh->do("DELETE FROM $_") for $p->posts_table, $p->positions_table;
    my $num = sub { +{ map { $_->[0] => $_->[1] } @{ $dbh->selectall_arrayref("SELECT l.title, c.number FROM additional_contents c JOIN additional_contents_localizations l ON l.additional_content_id = c.id AND l.lang = 'default' WHERE c.code LIKE 'own\\_%' OR c.code LIKE 'shout%'") } } };
    my $order = sub { [ map { $_->title } grep { $_->additional_content->code =~ /^(own_|shout)/ } Koha::AdditionalContents->search_for_display( { category => 'news', location => [ 'opac_only', 'staff_and_opac' ], lang => 'en', library_id => 'SHA' } )->as_list ] };
    my $set = sub { $dbh->do( "UPDATE additional_contents c JOIN additional_contents_localizations l ON l.additional_content_id = c.id SET c.number = ? WHERE l.title = ?", undef, $_[1], $_[0] ) };
    my $send = sub { my ( $id, $title ) = @_;
        push @{ $hub->{queue} }, [ { %d, post_id => "0a1b2c3d-0000-4000-8000-0000000000$id", branches => [''], contents => [ { lang => 'default', title => $title, html => 'x' } ] } ];
        $p->sync };
    for ( [ 'blank b', undef, '2025-02-01' ], [ 'blank a', undef, '2025-03-01' ], [ 'blank c', undef, '2025-01-01' ], [ 'minus', -4 ], [ 'zero', 0 ], [ 'one', 1 ], [ 'two', 2 ] ) {
        Koha::AdditionalContent->new( { category => 'news', code => "own_$_->[0]", location => 'opac_only', published_on => $_->[2] // '2025-06-01', number => $_->[1] } )->store
            ->translated_contents( [ { lang => 'default', title => $_->[0], content => 'x' } ] );
    }
    my ( $before, $was ) = ( $num->(), $order->() );
    diag "Koha @{[ C4::Context->preference('Version') ]}: @{[ join ', ', @$was ]}";
    $send->( 'b1', 'first shout' );
    is_deeply $order->(), [ 'first shout', @$was ], 'a new shout is first and the rest keeps its order';
    is $num->()->{'first shout'}, 0, 'at position 0';
    is scalar( grep { !defined || $_ < 0 } values %{ $num->() } ), 0, 'nothing is blank or negative';
    $send->( 'b2', 'second shout' );
    is_deeply $order->(), [ 'second shout', 'first shout', @$was ], 'and so is the next one, also on the same day';
    is $num->()->{'second shout'}, 0;
    $set->( 'two', 77 );
    $send->( 'b3', 'third shout' );
    $set->( 'one', 88 );
    my $table = $p->positions_table;
    Koha::Plugin::Pro::Koha::Shout::Posts::restore_positions( $dbh, $table );
    is_deeply $num->(), { %$before, two => 77, one => 88, map { ( "$_ shout" => 0 ) } qw(first second third) }, 'uninstalling puts the old positions back, except those staff changed since';

    # What 0.1.1 and 0.2.0 left behind.
    $dbh->do("DELETE FROM $table");
    $dbh->do("DELETE FROM additional_contents WHERE code IN ('own_minus')"); delete $before->{minus};
    my $old = $was->[0] =~ /blank/;
    my @blank = grep { /blank/ } @$was;
    $set->( 'one', 1 ); $set->( 'two', 2 );
    my $n = -9; $set->( $_, $n++ ) for ( 'third shout', 'second shout', 'first shout', $old ? @blank : () );
    my $then = $order->();
    $p->store_data( { zeroed => undef } );
    $p->upgrade;
    is_deeply $order->(), $then, 'upgrading keeps the order';
    is $num->()->{'third shout'}, 0, 'and the newest shout is at 0';
    is scalar( grep { ( $_ // 0 ) < 0 } values %{ $num->() } ), 0, 'with no negative positions left';
    my $after = $num->();
    $p->upgrade;
    is_deeply $num->(), $after, 'only once';
    Koha::Plugin::Pro::Koha::Shout::Posts::restore_positions( $dbh, $table );
    is_deeply $num->(), { %$before, map { ( "$_ shout" => 0 ) } qw(first second third) }, 'and the blank ones can still be put back';
    $dbh->do("DELETE FROM additional_contents WHERE code LIKE 'own\\_%' OR code LIKE 'shout\\_%'");
}

ok $p->remember_nonce( 'a' x 32 ), 'new nonce';
ok !$p->remember_nonce( 'a' x 32 ), 'replayed nonce';

# The settings page, posted to as the form does.
my $page = sub {
    my (%f) = @_;
    local $ENV{REQUEST_METHOD} = %f ? 'POST' : 'GET';
    $p->{cgi} = CGI->new( { %f, method => 'configure', class => ref $p } );
    my $out = '';
    no warnings 'redefine';
    local *Koha::Plugin::Pro::Koha::Shout::output_html = sub { $out = $_[1] };
    $p->configure;
    return $out;
};
my $html = $page->();
like $html, qr/Get a new code/, 'settings page renders';
like $html, qr/Harbor &lt;Consortium&gt;/, 'names are escaped';
unlike $html, qr/\Q$key\E/, 'the key never appears';
$html = $page->( op => 'cud-connect' );
like $html, qr/<b>\w{4}-\w{4}<\/b>/, 'Connect shows a code';
like $page->( op => 'cud-test' ), qr/The test post is on the staff home page/, 'test post';
is( Koha::AdditionalContents->search( { code => { like => 'shout%' }, location => 'staff_only' } )->count, 1, 'staff only' );
like $page->( op => 'cud-test-remove' ), qr/The test post is gone/, 'test post removed';
like $page->( op => 'cud-settings', hub_url => 'http://x' ), qr/starts with https/, 'plain http refused';
$page->( op => 'cud-settings', hub_url => $p->hub_url );
is $p->retrieve_data('key'), $key, 'saving the same address keeps the key';
$page->( op => 'cud-settings', hub_url => 'https://other.example' );
isnt $p->retrieve_data('key'), $key, 'a different site gets a new key';
ok !$p->retrieve_data('registered'), 'and must be connected again';
{ local $SIG{__WARN__} = sub { }; $hub->{refuse} = 1; like $page->( op => 'cud-connect' ), qr/did not accept this Koha/, 'refusal explained' }

ok $own->discard_changes, 'the library\'s own news is still there';
$dbh->do( 'UPDATE additional_contents SET number = NULL WHERE id = ?', undef, $own->id );
$p->publish( { %d, post_id => '0a1b2c3d-0000-4000-8000-0000000000d1' } );
ok $own->discard_changes->number, 'numbered while the plugin is installed';
$p->uninstall;
is $own->discard_changes->number, undef, 'and blank again after uninstalling';
$own->delete;
done_testing;
