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

# ---------------------------------------------------------------- positions in the news
#
# A new shout gets position 0. Everything else in this Koha's news, earlier shouts included, is
# then numbered from 1 up in the order it already has, so the new shout comes first in every Koha.
# The positions table remembers what each number was, so that uninstalling can put it back.

# Newer Kohas put news with no number last and break ties by date. Older ones put it first,
# and in practice show ties in the order they were added.
sub _blank_first {
    my $sql = eval { ${ Koha::AdditionalContents->search_for_display(
        { category => 'news', location => ['opac_only'], lang => 'default' } )->_resultset->as_query }->[0] } // '';
    return $sql =~ /ORDER BY/i && $sql !~ /ISNULL/i;
}

# The ids of all news, in the order Koha shows it.
sub _in_order {
    my ($dbh) = @_;
    my $order = _blank_first() ? 'c.number, l.id' : 'ISNULL(c.number), c.number, c.published_on DESC, l.id';
    my %seen;
    return grep { !$seen{$_}++ } @{ $dbh->selectcol_arrayref(
        "SELECT c.id FROM additional_contents_localizations l JOIN additional_contents c ON c.id = l.additional_content_id WHERE c.category = 'news' AND l.lang = 'default' ORDER BY $order" ) },
        @{ $dbh->selectcol_arrayref("SELECT id FROM additional_contents WHERE category = 'news' ORDER BY id") };
}

sub _number_from {
    my ( $dbh, $t, $next, @ids ) = @_;
    my $now   = $dbh->selectall_hashref( "SELECT id, number FROM additional_contents WHERE category = 'news'", 'id' );
    my $given = $dbh->selectall_hashref( "SELECT news_id, given FROM $t", 'news_id' );
    for my $id (@ids) {
        my ( $is, $had, $new ) = ( $now->{$id}{number}, $given->{$id}, $next++ );
        # A number that is not the one given here is what staff chose since, so that is the one to keep.
        if ( !$had || !defined $is || $is != $had->{given} ) {
            next if defined $is && $is == $new && !$had;
            $dbh->do( "REPLACE INTO $t (news_id, original, given) VALUES (?, ?, ?)", undef, $id, $is, $new );
        } else {
            $dbh->do( "UPDATE $t SET given = ? WHERE news_id = ?", undef, $new, $id );
        }
        $dbh->do( 'UPDATE additional_contents SET number = ? WHERE id = ?', undef, $new, $id );
    }
    return;
}

# Leaves position 0 free, with everything else after it.
sub make_room { my ( $dbh, $t ) = @_; return _number_from( $dbh, $t, 1, _in_order($dbh) ) }

# When the plugin is uninstalled. News that staff moved since then stays where they put it.
sub restore_positions {
    my ( $dbh, $t ) = @_;
    return $dbh->do("UPDATE additional_contents c JOIN $t p ON p.news_id = c.id SET c.number = p.original WHERE c.number = p.given") + 0;
}

# Versions 0.1.1 and 0.2.0 gave shouts negative numbers. In the older Kohas they also gave them to
# the library's own news that had no number. Numbers everything from 0 up in the same order,
# remembering 0 for the shouts and no number for that news.
sub undo_negative_numbers {
    my ( $dbh, $posts, $t ) = @_;
    require Koha::AdditionalContents;
    return 0 unless $dbh->selectrow_array("SELECT COUNT(*) FROM additional_contents c JOIN $posts s ON s.news_id = c.id WHERE c.number < 0");
    my @order = _in_order($dbh);
    $dbh->do("UPDATE additional_contents c JOIN $posts s ON s.news_id = c.id SET c.number = 0 WHERE c.number < 0");
    $dbh->do("UPDATE additional_contents SET number = NULL WHERE category = 'news' AND number < 0") if _blank_first();
    _number_from( $dbh, $t, 0, @order );
    return 1;
}

# Applies one delivery. Returns [ { branch, status }, ... ], where status is
#   published        it is in this Koha's news now
#   deleted_here     staff deleted it from Koha's news, and it stays deleted
#   unknown_branch   this Koha has no such branch
#   withdrawn        it was taken down
sub apply {
    my (%a) = @_;
    my ( $dbh, $t, $d ) = @a{qw(dbh table delivery)};    # and positions, languages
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

        my $room;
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
                # The library may have moved it up or down its news, so its position is left alone.
                $news->set( \%fields )->store;
            } else {
                make_room( $dbh, $a{positions} ) unless $room++;
                $news = Koha::AdditionalContent->new( {
                    %fields,
                    category   => 'news',
                    code       => "shout_$d->{post_id}",
                    branchcode => length $branch ? $branch : undef,
                    number     => 0,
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
