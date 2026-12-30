package Koha::Plugin::Pro::Koha::Shout::Posts;

# Turns deliveries from the master site into Koha news.
#
# A delivery is one of
#   { action => 'publish', post_id, revision, where => opac|staff|both, start, end,
#     branches => [ '' for every branch, or branch codes ],
#     contents => [ { lang => 'default'|'es'|..., title, html } ] }
#   { action => 'withdraw', post_id }
#
# Only news recorded in the plugin's own posts table is ever changed or deleted.

use Modern::Perl;

use Koha::Plugin::Pro::Koha::Shout::Html;

our %WHERE = ( opac => 'opac_only', staff => 'staff_only', both => 'staff_and_opac' );
our $MAX_HTML = 2_000_000;
our $TEST_ID  = '00000000-0000-4000-8000-000000000000';

sub _valid_date {
    my ($d) = @_;
    return 0 if ref $d || $d !~ /\A(\d{4})-(\d\d)-(\d\d)\z/;
    my ( $y, $m, $day ) = ( $1, $2, $3 );
    return 0 if $y < 2000 || $m < 1 || $m > 12 || $day < 1;
    my @days = ( 31, ( $y % 4 == 0 && ( $y % 100 || $y % 400 == 0 ) ) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 );
    return $day <= $days[ $m - 1 ];
}

# Undef when the delivery is usable, otherwise a short reason.
sub problem {
    my ($d) = @_;
    return 'malformed' unless ref $d eq 'HASH';
    return 'bad_id' unless defined $d->{post_id} && $d->{post_id} =~ /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/;
    my $action = $d->{action} // '';
    return undef if $action eq 'withdraw';
    return 'bad_action'   unless $action eq 'publish';
    return 'bad_revision' unless defined $d->{revision} && $d->{revision} =~ /\A[1-9]\d{0,8}\z/;
    return 'bad_where'    unless $WHERE{ $d->{where} // '' };
    return 'bad_dates'    unless defined $d->{start} && _valid_date( $d->{start} );
    return 'bad_dates' if defined $d->{end} && ( !_valid_date( $d->{end} ) || $d->{end} lt $d->{start} );
    return 'bad_branches' unless ref $d->{branches} eq 'ARRAY' && @{ $d->{branches} };
    return 'bad_branches' if grep { !defined || ref || length > 10 } @{ $d->{branches} };
    return 'bad_contents' unless ref $d->{contents} eq 'ARRAY';
    my %seen;

    for my $c ( @{ $d->{contents} } ) {
        return 'bad_contents' unless ref $c eq 'HASH' && !grep { !defined $c->{$_} || ref $c->{$_} } qw(lang title html);
        return 'bad_contents' unless $c->{lang} =~ /\A(?:default|[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*)\z/;
        return 'bad_contents' if $seen{ $c->{lang} }++;
        return 'too_long' if length $c->{html} > $MAX_HTML || length $c->{title} > 250;
    }
    return 'bad_contents' unless $seen{default};
    return undef;
}

# Koha matches a translation to a reader by the exact language, such as "es-ES", while a post
# may simply say "es". Gives each installed language its best match and always keeps the default.
sub localize {
    my ( $contents, $installed ) = @_;
    my %by = map { lc $_->{lang} => $_ } @$contents;
    my @out = ( { %{ $by{default} }, lang => 'default' } );
    for my $lang (@$installed) {
        my $l   = lc $lang;
        my $hit = $by{$l};
        while ( !$hit && $l =~ s/-[^-]*\z// ) { $hit = $by{$l} }
        push @out, { %$hit, lang => $lang } if $hit;
    }
    return \@out;
}

# The number that puts an item above all of this Koha's news, the previous shout included.
sub first_position {
    my ($dbh) = @_;

    my ($lowest) = $dbh->selectrow_array("SELECT MIN(number) FROM additional_contents WHERE category = 'news'");
    $lowest = 0 if !defined $lowest || $lowest > 0;

    # Lowest number first, in every Koha. But the older ones put news with no number above all
    # numbers, even negative ones, and nothing can go above that. There, unnumbered news gets
    # numbers that keep it where it is, newest first, so that a lower one can go above it.
    my $sql = eval { ${ Koha::AdditionalContents->search_for_display(
        { category => 'news', location => ['opac_only'], lang => 'default' } )->_resultset->as_query }->[0] } // '';
    if ( $sql =~ /ORDER BY/i && $sql !~ /ISNULL/i ) {
        my $ids = $dbh->selectcol_arrayref("SELECT id FROM additional_contents WHERE category = 'news' AND number IS NULL ORDER BY published_on, id");
        $dbh->do( 'UPDATE additional_contents SET number = ? WHERE id = ?', undef, --$lowest, $_ ) for @$ids;
    }
    return $lowest - 1;
}

# Version 0.1.0 gave every shout number 0. Moves those to the top, the newest highest.
sub lead_older_shouts {
    my ( $dbh, $t ) = @_;
    require Koha::AdditionalContents;
    my $ids = $dbh->selectcol_arrayref( "SELECT s.news_id FROM $t s JOIN additional_contents c ON c.id = s.news_id WHERE c.number = 0 ORDER BY s.received_on, s.news_id" );
    $dbh->do( 'UPDATE additional_contents SET number = ? WHERE id = ?', undef, first_position($dbh), $_ ) for @$ids;
    return scalar @$ids;
}

# Applies one delivery. Returns [ { branch, status }, ... ], where status is
#   published        it is in this Koha's news now
#   deleted_here     staff deleted it from Koha's news, and it stays deleted
#   unknown_branch   this Koha has no such branch
#   withdrawn        it was taken down
sub apply {
    my (%a) = @_;
    my ( $dbh, $t, $d ) = @a{qw(dbh table delivery)};
    require Koha::Database;
    require Koha::AdditionalContents;

    if ( my $why = problem($d) ) { die "$why\n" }

    my @results;
    Koha::Database->new->schema->txn_do( sub {
        my $mine = $dbh->selectall_hashref( "SELECT branch, news_id, revision FROM $t WHERE post_id = ? FOR UPDATE",
            'branch', undef, $d->{post_id} );

        my %want = $d->{action} eq 'publish' ? map { $_ => 1 } @{ $d->{branches} } : ();
        for my $branch ( sort grep { !$want{$_} } keys %$mine ) {
            my $news = Koha::AdditionalContents->find( $mine->{$branch}{news_id} );
            $news->delete if $news;
            $dbh->do( "DELETE FROM $t WHERE post_id = ? AND branch = ?", undef, $d->{post_id}, $branch );
            push @results, { branch => $branch, status => 'withdrawn' };
        }
        push @results, { branch => '', status => 'withdrawn' } if !%want && !@results;

        for my $branch ( sort keys %want ) {
            if ( length $branch && !$dbh->selectrow_array( 'SELECT 1 FROM branches WHERE branchcode = ?', undef, $branch ) ) {
                push @results, { branch => $branch, status => 'unknown_branch' };
                next;
            }
            my $had  = $mine->{$branch};
            my $news = $had ? Koha::AdditionalContents->find( $had->{news_id} ) : undef;
            if ( $had && !$news ) {
                push @results, { branch => $branch, status => 'deleted_here' };
                next;
            }
            # An older or repeated delivery changes nothing.
            if ( $had && $had->{revision} >= $d->{revision} ) {
                push @results, { branch => $branch, status => 'published' };
                next;
            }
            my %fields = (
                location       => $WHERE{ $d->{where} },
                published_on   => $d->{start},
                expirationdate => $d->{end},
            );
            if ($news) {
                # The library may have moved it up or down its news, so leave its position alone.
                $news->set( \%fields )->store;
            } else {
                $news = Koha::AdditionalContent->new( {
                    %fields,
                    category   => 'news',
                    code       => "shout_$d->{post_id}",
                    branchcode => length $branch ? $branch : undef,
                    number     => first_position($dbh),
                } )->store;
            }
            $news->translated_contents( [
                map { { lang => $_->{lang}, title => $_->{title}, content => Koha::Plugin::Pro::Koha::Shout::Html::clean( $_->{html} ) } }
                    @{ localize( $d->{contents}, $a{languages} // [] ) }
            ] );
            $dbh->do( "REPLACE INTO $t (post_id, branch, news_id, revision, received_on) VALUES (?, ?, ?, ?, NOW())",
                undef, $d->{post_id}, $branch, $news->id, $d->{revision} );
            push @results, { branch => $branch, status => 'published' };
        }
    } );
    return \@results;
}

1;
