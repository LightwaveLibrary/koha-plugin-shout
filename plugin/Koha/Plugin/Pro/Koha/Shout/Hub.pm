package Koha::Plugin::Pro::Koha::Shout::Hub;

# Talks to the master site. Every request is signed (see Sign.pm) and goes over https.
#
#   POST /api/client/v1/register              offers a new one-time code (and, the first time, the key)
#   POST /api/client/v1/sync                  reports this Koha, returns what is waiting
#   POST /api/client/v1/results               says what happened to each delivery
#   POST /api/client/v1/organizations/remove  stops one organization from sending here

use Modern::Perl;
use JSON ();

use Koha::Plugin::Pro::Koha::Shout::Sign;

sub new {
    my ( $class, %a ) = @_;    # url, app_id, key, version, ua (tests only)
    return bless {%a}, $class;
}

# A master site address we are willing to use, tidied up, or undef.
sub clean_url {
    my ($url) = @_;
    $url //= '';
    $url =~ s/\A\s+|\s+\z//g;
    $url =~ s{/+\z}{};
    return $url =~ m{\Ahttps://[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?(?::\d{1,5})?\z}i ? lc $url : undef;
}

sub _ua {
    my ($self) = @_;
    return $self->{ua} //= do {
        require LWP::UserAgent;
        LWP::UserAgent->new(
            agent => "KohaShout/$self->{version}", timeout => 15, max_redirect => 0,
            max_size => 20_000_000, env_proxy => 1, protocols_allowed => ['https'],
        );
    };
}

# Returns ( $answer, undef ) or ( undef, $reason ). Reasons: unreachable, refused, too_many, server.
sub post {
    my ( $self, $path, $data ) = @_;
    require HTTP::Request;
    my $body = JSON->new->utf8->canonical->encode($data);
    my $head = Koha::Plugin::Pro::Koha::Shout::Sign::headers(
        app_id => $self->{app_id}, key => $self->{key}, method => 'POST', path => $path, body => $body );
    my $req = HTTP::Request->new( POST => $self->{url} . $path, [ 'Content-Type' => 'application/json', %$head ], $body );
    my $res = $self->_ua->request($req);

    if ( !$res->is_success ) {
        warn 'Koha Shout: ' . $self->{url} . $path . ' answered ' . $res->status_line . "\n";
        return ( undef, 'unreachable' ) if ( $res->header('Client-Warning') // '' ) eq 'Internal response' || $res->code == 404;
        return ( undef, 'refused' )  if $res->code == 401 || $res->code == 403;
        return ( undef, 'too_many' ) if $res->code == 429;
        return ( undef, 'server' );
    }
    my $answer = eval { JSON->new->utf8->decode( $res->content ) };
    return ref $answer eq 'HASH' ? ( $answer, undef ) : ( undef, 'unreachable' );
}

1;
