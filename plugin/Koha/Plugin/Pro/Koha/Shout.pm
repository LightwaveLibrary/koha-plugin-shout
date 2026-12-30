package Koha::Plugin::Pro::Koha::Shout;

use Modern::Perl;
use base qw(Koha::Plugins::Base);

use C4::Context;
use JSON ();

use Koha::Plugin::Pro::Koha::Shout::Hub;
use Koha::Plugin::Pro::Koha::Shout::I18N;
use Koha::Plugin::Pro::Koha::Shout::Notes;
use Koha::Plugin::Pro::Koha::Shout::Pairing;
use Koha::Plugin::Pro::Koha::Shout::Posts;

our $VERSION = '0.2.1';

our $DEFAULT_HUB = 'https://shout.lightwavelibrary.com';

our $metadata = {
    name            => 'Koha Shout',
    author          => 'Koha Shout contributors',
    date_authored   => '2026-12-29',
    date_updated    => '2026-12-30',
    minimum_version => '24.05.00.000',
    maximum_version => undef,
    version         => $VERSION,
    description     => 'Receives newsletters from a Koha Shout master site and publishes them as Koha news.',
};

sub new {
    my ( $class, $args ) = @_;
    $args->{metadata} = $metadata;
    $args->{metadata}->{class} = $class;
    return $class->SUPER::new($args);
}

sub api_namespace { return 'shout' }

sub api_routes {
    my ($self) = @_;
    return JSON->new->utf8->decode( $self->mbf_read('openapi.json') );
}

# Which Koha news item belongs to which Shout post and branch.
sub posts_table { return $_[0]->get_qualified_table_name('posts') }

# The sticky note that came with a post (see Shout/Notes.pm).
sub notes_table { return $_[0]->get_qualified_table_name('notes') }

# The positions this Koha's news had before Shout numbered it.
sub positions_table { return $_[0]->get_qualified_table_name('positions') }

# Message nonces already seen, so a captured message cannot be sent again.
sub nonces_table { return $_[0]->get_qualified_table_name('nonces') }

# Creates what is missing and never drops or rewrites anything, so it is safe to run again.
sub _ensure_schema {
    my ($self) = @_;
    my ( $posts, $nonces ) = ( $self->posts_table, $self->nonces_table );
    my $dbh = C4::Context->dbh;
    $dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $posts (
            post_id CHAR(36) NOT NULL,
            branch VARCHAR(10) NOT NULL DEFAULT '' COMMENT 'empty for every branch',
            news_id INT UNSIGNED NOT NULL COMMENT 'additional_contents.id',
            revision INT UNSIGNED NOT NULL,
            received_on DATETIME NOT NULL,
            PRIMARY KEY (post_id, branch)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    });
    $dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $nonces (
            nonce CHAR(32) NOT NULL PRIMARY KEY,
            seen_on DATETIME NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    });

    my $notes = $self->notes_table;
    $dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $notes (
            post_id CHAR(36) NOT NULL PRIMARY KEY,
            note MEDIUMTEXT NOT NULL COMMENT 'JSON',
            status VARCHAR(10) NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    });

    my $positions = $self->positions_table;
    $dbh->do(qq{
        CREATE TABLE IF NOT EXISTS $positions (
            news_id INT UNSIGNED NOT NULL PRIMARY KEY COMMENT 'additional_contents.id',
            original INT NULL,
            given INT NOT NULL
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    });

    # The app ID and key are made once and survive upgrades.
    $self->store_data( { app_id => Koha::Plugin::Pro::Koha::Shout::Pairing::new_app_id() } )
        unless $self->retrieve_data('app_id');
    $self->store_data( { key => Koha::Plugin::Pro::Koha::Shout::Pairing::new_key() } )
        unless $self->retrieve_data('key');
    return 1;
}

sub install {
    my ($self) = @_;
    $self->store_data( { zeroed => 1 } );
    return $self->_ensure_schema;
}

sub upgrade {
    my ($self) = @_;
    $self->_ensure_schema or return 0;

    # Once: later on, a negative number is one that staff chose.
    if ( !$self->retrieve_data('zeroed') ) {
        eval { Koha::Plugin::Pro::Koha::Shout::Posts::undo_negative_numbers( C4::Context->dbh, $self->posts_table, $self->positions_table ); 1 }
            ? $self->store_data( { zeroed => 1 } )
            : warn "Koha Shout: could not renumber older shouts: $@";
    }
    return 1;
}

# ---------------------------------------------------------------- the master site

sub hub_url { return $_[0]->retrieve_data('hub_url') || $DEFAULT_HUB }

sub hub {
    my ($self) = @_;
    return Koha::Plugin::Pro::Koha::Shout::Hub->new(
        url    => $self->hub_url,
        app_id => $self->retrieve_data('app_id'),
        key    => $self->retrieve_data('key'),
        version => $VERSION,
        ( $self->{shout_ua} ? ( ua => $self->{shout_ua} ) : () ),
    );
}

# True the first time a nonce is seen. Old ones are cleared, since Sign.pm already refuses
# any message more than a few minutes old.
sub remember_nonce {
    my ( $self, $nonce ) = @_;
    my $dbh = C4::Context->dbh;
    my $t   = $self->nonces_table;
    $dbh->do("DELETE FROM $t WHERE seen_on < NOW() - INTERVAL 1 DAY");
    return $dbh->do( "INSERT IGNORE INTO $t (nonce, seen_on) VALUES (?, NOW())", undef, $nonce ) > 0;
}

# The public catalog's languages: news is matched to readers by these exact codes.
sub news_languages {
    my %seen;
    return [ grep { length && !$seen{$_}++ }
            map { split /[,|]/, C4::Context->preference($_) // '' } qw(OPACLanguages StaffInterfaceLanguages) ];
}

sub about_this_koha {
    my ($self) = @_;
    my $branches = C4::Context->dbh->selectall_arrayref(
        'SELECT branchcode AS code, branchname AS name FROM branches ORDER BY branchname', { Slice => {} } );
    return {
        name           => C4::Context->preference('LibraryName') // '',
        opac_url       => C4::Context->preference('OPACBaseURL') // '',
        koha_version   => C4::Context->preference('Version')     // '',
        plugin_version => $VERSION,
        languages      => $self->news_languages,
        branches       => $branches,
        sticky         => Koha::Plugin::Pro::Koha::Shout::Notes::available( C4::Context->dbh ),
    };
}

# Offers the master site a new one-time code. Returns ( $code, undef ) or ( undef, $reason ).
sub connect_hub {
    my ($self) = @_;
    my $code = Koha::Plugin::Pro::Koha::Shout::Pairing::new_code();
    my ( $answer, $why ) = $self->hub->post( '/api/client/v1/register', {
        %{ $self->about_this_koha },
        key     => $self->retrieve_data('key'),
        code    => $code,
        minutes => $Koha::Plugin::Pro::Koha::Shout::Pairing::CODE_MINUTES,
    } );
    return ( undef, $why ) unless $answer;
    $self->store_data( { registered => 1 } );
    return ($code);
}

# Fetches and applies everything waiting. Returns ( 1, undef ) or ( 0, $reason ).
sub sync {
    my ($self) = @_;
    return ( 0, 'not_connected' ) unless $self->retrieve_data('registered');

    # Only one at a time, so a notice and the nightly job cannot publish the same post twice.
    my $dbh  = C4::Context->dbh;
    my $lock = 'shout:' . ( C4::Context->config('database') // '' );
    return ( 0, 'busy' ) unless $dbh->selectrow_array( 'SELECT GET_LOCK(?, 0)', undef, $lock );
    my ( $ok, $why ) = eval { $self->_sync };
    if ( my $err = $@ ) {
        warn "Koha Shout: $err";
        ( $ok, $why ) = ( 0, 'failed' );
    }
    $dbh->do( 'SELECT RELEASE_LOCK(?)', undef, $lock );
    $self->store_data( { last_error => $ok ? '' : $why } );
    return ( $ok, $why );
}

sub _sync {
    my ($self) = @_;
    my $hub   = $self->hub;
    my $notes = eval { Koha::Plugin::Pro::Koha::Shout::Notes::tend( $self->_note_tables ) } // [];
    warn "Koha Shout: sticky notes: $@" if $@;
    for ( 1 .. 20 ) {
        my ( $answer, $why ) = $hub->post( '/api/client/v1/sync', { %{ $self->about_this_koha }, notes => $notes } );
        return ( 0, $why ) unless $answer;

        my @orgs = grep { ref eq 'HASH' && defined $_->{id} && defined $_->{name} } @{ $answer->{organizations} || [] };
        $self->store_data( {
            organizations => JSON->new->canonical->encode( [ map { { id => "$_->{id}", name => "$_->{name}" } } @orgs ] ),
            last_sync     => time,
        } );

        my @waiting = grep { ref eq 'HASH' } @{ $answer->{deliveries} || [] } or return ( 1, undef );
        my @results;
        for my $d (@waiting) {
            my $done = eval { $self->publish($d) };
            my $err  = $@;
            if ( !$done ) {
                warn "Koha Shout: post not published: $err";
                $err = $err =~ /\A([a-z_]+)\n\z/ ? $1 : 'failed';
            }
            push @results, {
                delivery_id => $d->{delivery_id},
                ( $done ? ( ok => JSON::true(), branches => $done, $self->_note($d) ) : ( ok => JSON::false(), reason => $err ) ),
            };
        }
        ( undef, $why ) = $hub->post( '/api/client/v1/results', { results => \@results } );
        return ( 0, $why ) if $why;
        return ( 1, undef ) unless $answer->{more};
    }
    return ( 1, undef );
}

sub publish {
    my ( $self, $delivery ) = @_;
    return Koha::Plugin::Pro::Koha::Shout::Posts::apply(
        dbh       => C4::Context->dbh,
        table     => $self->posts_table,
        positions => $self->positions_table,
        languages => $self->news_languages,
        delivery  => $delivery,
    );
}

sub _note_tables {
    my ($self) = @_;
    return { dbh => C4::Context->dbh, posts => $self->posts_table, notes => $self->notes_table };
}

# The post is in the news by now, whatever happens to its sticky note.
sub _note {
    my ( $self, $delivery ) = @_;
    my $status = eval { Koha::Plugin::Pro::Koha::Shout::Notes::deliver( $self->_note_tables, $delivery ) };
    if ($@) { warn "Koha Shout: sticky note: $@"; $status = 'failed' }
    return $status ? ( note => $status ) : ();
}

# Koha runs this every night (misc/cronjobs/plugins_nightly.pl).
sub cronjob_nightly {
    my ($self) = @_;
    $self->sync if $self->retrieve_data('registered');
    return 1;
}

# ---------------------------------------------------------------- the settings page

sub configure {
    my ( $self, $args ) = @_;
    my $cgi  = $self->{cgi};
    my $op   = $cgi->param('op') // '';
    my $page = $self->get_template( { file => 'configure.tt' } );
    my $tr   = Koha::Plugin::Pro::Koha::Shout::I18N->new( $page->{VARS}{LANG} );
    my ( $done, $why, $code );

    # Koha has already checked the form's token: it refuses any POST without one.
    if ( ( $cgi->request_method // '' ) eq 'POST' ) {
        if ( $op eq 'cud-connect' ) {
            ( $code, $why ) = $self->connect_hub;
        } elsif ( $op eq 'cud-check' ) {
            ( my $ok, $why ) = $self->sync;
            $done = 'checked' if $ok;
        } elsif ( $op eq 'cud-remove' ) {
            ( my $ok, $why ) = $self->hub->post( '/api/client/v1/organizations/remove', { id => scalar $cgi->param('organization') } );
            ( $ok, $why ) = $self->sync if $ok;
            $done = 'removed' if $ok;
        } elsif ( $op eq 'cud-test' ) {
            eval { $self->_test_post($tr); 1 } ? ( $done = 'test_posted' ) : do { warn "Koha Shout: $@"; $why = 'failed' };
        } elsif ( $op eq 'cud-test-remove' ) {
            $self->publish( { action => 'withdraw', post_id => $Koha::Plugin::Pro::Koha::Shout::Posts::TEST_ID } );
            $done = 'test_removed';
        } elsif ( $op eq 'cud-settings' ) {
            ( $done, $why ) = $self->_save_settings( scalar $cgi->param('hub_url') );
        }
    }

    my $orgs = eval { JSON->new->decode( $self->retrieve_data('organizations') || '[]' ) } || [];
    my $last = $self->retrieve_data('last_sync');
    require Koha::DateUtils;
    $page->param(
        tr            => $tr,
        done          => $done,
        why           => $why,
        code          => $code,
        minutes       => $Koha::Plugin::Pro::Koha::Shout::Pairing::CODE_MINUTES,
        app_id        => $self->retrieve_data('app_id'),
        registered    => $self->retrieve_data('registered'),
        organizations => $orgs,
        last_sync     => $last
        ? Koha::DateUtils::output_pref( { dt => DateTime->from_epoch( epoch => $last, time_zone => C4::Context->tz ) } )
        : undef,
        hub_url     => $self->hub_url,
        test_live   => $self->_has_test_post,
        shout_icon  => $self->_icon,
    );
    return $self->output_html( $page->output );
}

sub _icon {
    my ($self) = @_;
    require MIME::Base64;
    return MIME::Base64::encode_base64( $self->mbf_read('icon.svg'), '' );
}

sub _save_settings {
    my ( $self, $url ) = @_;
    my $clean = Koha::Plugin::Pro::Koha::Shout::Hub::clean_url($url) or return ( undef, 'bad_url' );

    # A different master site must never be given the key that the old one knows.
    if ( $clean ne $self->hub_url ) {
        $self->store_data( {
            hub_url       => $clean,
            key           => Koha::Plugin::Pro::Koha::Shout::Pairing::new_key(),
            registered    => 0,
            organizations => '[]',
            last_sync     => '',
        } );
    }
    return ('saved');
}

# A real news item, made the same way as any other post, that only staff see and only today.
sub _test_post {
    my ( $self, $tr ) = @_;
    require Koha::DateUtils;
    my $today = Koha::DateUtils::dt_from_string()->ymd;
    my $id    = $Koha::Plugin::Pro::Koha::Shout::Posts::TEST_ID;
    $self->publish( { action => 'withdraw', post_id => $id } );
    return $self->publish( {
        action   => 'publish',
        post_id  => $id,
        revision => 1,
        where    => 'staff',
        start    => $today,
        end      => $today,
        branches => [''],
        contents => [ { lang => 'default', title => $tr->t('test_title'), html => '<p>' . $tr->html('test_body') . '</p>' } ],
    } );
}

sub _has_test_post {
    my ($self) = @_;
    my $t = $self->posts_table;
    return scalar C4::Context->dbh->selectrow_array(
        "SELECT COUNT(*) FROM $t JOIN additional_contents a ON a.id = $t.news_id WHERE post_id = ?",
        undef, $Koha::Plugin::Pro::Koha::Shout::Posts::TEST_ID );
}

# News already published stays in Koha. The library's own news gets its old positions back.
sub uninstall {
    my ($self) = @_;
    my $dbh = C4::Context->dbh;
    my $t = $self->positions_table;
    if ( @{ $dbh->selectall_arrayref( 'SHOW TABLES LIKE ?', undef, $t ) } ) {
        eval { Koha::Plugin::Pro::Koha::Shout::Posts::restore_positions( $dbh, $t ); 1 } or warn "Koha Shout: could not restore the news positions: $@";
    }
    $dbh->do("DROP TABLE IF EXISTS $_") for $self->posts_table, $self->notes_table, $self->nonces_table, $t;
    return 1;
}

1;
