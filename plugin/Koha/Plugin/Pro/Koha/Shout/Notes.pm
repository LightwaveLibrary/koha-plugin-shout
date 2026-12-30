package Koha::Plugin::Pro::Koha::Shout::Notes;

# The sticky note that can come with a post, put on the staff home page by Koha Yellow Sticky
# where a library has it. A post never waits for its note or fails because of it.
#
# The plugin's notes table keeps one row per post that has a note:
#   posted   it is on the board
#   peeled   staff took it off, and it is never put back
#   full, none, old, failed
#            it could not go up (the board is full, there is no Yellow Sticky, or it is too old
#            to take notes from other plugins) and is tried again at every sync

use Modern::Perl;

use JSON ();

our $BOARD = 'Koha::Plugin::Pro::Koha::YellowSticky';

# Yellow Sticky in this Koha: yes, old (before 0.4.0) or no.
sub available {
    my ($dbh) = @_;
    my ($on) = $dbh->selectrow_array( "SELECT plugin_value FROM plugin_data WHERE plugin_class = ? AND plugin_key = '__ENABLED__'", undef, $BOARD );
    return 'no' unless $on;
    ( my $file = "$BOARD.pm" ) =~ s{::}{/}g;
    return 'no' unless eval { require Koha::Plugins; require $file; 1 };
    return $BOARD->can('stick') ? 'yes' : 'old';
}

sub _board { return $BOARD->new( { enable_plugins => 1 } ) }
sub _ref   { return "shout:$_[0]" }

# This Koha's news items for a post, leaving out any that staff deleted.
sub _news {
    my ( $ctx, $post_id ) = @_;
    return $ctx->{dbh}->selectall_arrayref(
        "SELECT p.news_id, p.branch FROM $ctx->{posts} p JOIN additional_contents c ON c.id = p.news_id WHERE p.post_id = ? ORDER BY p.branch",
        { Slice => {} }, $post_id );
}

sub _save {
    my ( $ctx, $id, $status ) = @_;
    $ctx->{dbh}->do( "UPDATE $ctx->{notes} SET status = ? WHERE post_id = ?", undef, $status, $id );
    return $status;
}

sub _drop {
    my ( $ctx, $id ) = @_;
    my ($had) = $ctx->{dbh}->selectrow_array( "SELECT 1 FROM $ctx->{notes} WHERE post_id = ?", undef, $id ) or return;
    _board()->unstick( _ref($id) ) if available( $ctx->{dbh} ) eq 'yes';
    $ctx->{dbh}->do( "DELETE FROM $ctx->{notes} WHERE post_id = ?", undef, $id );
    return;
}

# Puts the note up, or changes the one that is up. $row is its row in the notes table.
sub _stick {
    my ( $ctx, $row ) = @_;
    my $id  = $row->{post_id};
    my $has = available( $ctx->{dbh} );
    return $row->{status} if $row->{status} eq 'peeled';
    return $row->{status} eq 'posted' ? 'posted' : _save( $ctx, $id, $has eq 'old' ? 'old' : 'none' ) if $has ne 'yes';
    my $board = _board();
    return _save( $ctx, $id, 'peeled' ) if $row->{status} eq 'posted' && !$board->sticks( _ref($id) );

    my $news = _news( $ctx, $id );
    my $d    = JSON->new->decode( $row->{note} );
    my ( $main, @others ) = sort { ( $b->{lang} eq 'default' ) <=> ( $a->{lang} eq 'default' ) } @{ $d->{contents} };

    # Where to read the news when it is not on the staff home page.
    my $url = C4::Context->preference('OPACBaseURL') // '';
    if ( $d->{where} ne 'staff' && $url =~ m{\Ahttps?://} ) {
        $url =~ s{/+\z}{};
        $url .= "/cgi-bin/koha/opac-main.pl?news_id=$news->[0]{news_id}";
        $url .= "&branch=$news->[0]{branch}" if $news->[0]{branch} =~ /\A[\w-]+\z/;
    } else {
        $url = undef;
    }
    my ( $done, $why ) = $board->stick( {
        source    => 'Koha Shout',
        ref       => _ref($id),
        body      => $main->{note},
        title     => $main->{title},
        texts     => { map { $_->{lang} => { title => $_->{title}, body => $_->{note} } } @others },
        news_ids  => [ map { $_->{news_id} } @$news ],
        news_url  => $url,
        starts_on => $d->{start},
        ends_on   => $d->{end},
    } );
    return _save( $ctx, $id, $done ? 'posted' : $why eq 'full' ? 'full' : 'failed' );
}

# After a delivery was applied to the news. Returns the note's status, or undef if it has none.
sub deliver {
    my ( $ctx, $d ) = @_;
    my ( $dbh, $id ) = ( $ctx->{dbh}, $d->{post_id} );

    my ($newest) = $dbh->selectrow_array( "SELECT MAX(revision) FROM $ctx->{posts} WHERE post_id = ?", undef, $id );
    my $row = $dbh->selectrow_hashref( "SELECT * FROM $ctx->{notes} WHERE post_id = ?", undef, $id );
    if ( $d->{action} eq 'publish' && defined $newest && $newest > $d->{revision} ) {
        return $row ? $row->{status} : undef;    # an older delivery
    }

    my @contents = map { { lang => $_->{lang}, title => $_->{title}, ( defined $_->{note} && !ref $_->{note} && $_->{note} =~ /\S/ ? ( note => $_->{note} ) : () ) } }
        @{ $d->{contents} || [] };
    my $wanted = $d->{action} eq 'publish' && ( grep { $_->{lang} eq 'default' && $_->{note} } @contents ) && @{ _news( $ctx, $id ) };
    return _drop( $ctx, $id ) unless $wanted;

    my $note = JSON->new->canonical->encode( { contents => \@contents, map { $_ => $d->{$_} } qw(where start end) } );
    $dbh->do( "INSERT INTO $ctx->{notes} (post_id, note, status) VALUES (?, ?, 'new') ON DUPLICATE KEY UPDATE note = VALUES(note)", undef, $id, $note );
    return _stick( $ctx, { post_id => $id, note => $note, status => $row ? $row->{status} : 'new' } );
}

# At every sync: tries again to put up what could not go up, and looks at what happened to the
# rest. Returns [ { post_id, note }, ... ] for the posts that have not ended.
sub tend {
    my ($ctx) = @_;
    my $today = $ctx->{dbh}->selectrow_array('SELECT CURDATE()');
    my @now;
    for my $row ( @{ $ctx->{dbh}->selectall_arrayref( "SELECT * FROM $ctx->{notes} ORDER BY post_id", { Slice => {} } ) } ) {
        my $end = JSON->new->decode( $row->{note} )->{end};
        next if defined $end && $end lt $today;
        if ( !@{ _news( $ctx, $row->{post_id} ) } ) { _drop( $ctx, $row->{post_id} ); next }    # staff deleted the news
        my $status = eval { _stick( $ctx, $row ) } // 'failed';
        push @now, { post_id => $row->{post_id}, note => $status };
    }
    return \@now;
}

1;
