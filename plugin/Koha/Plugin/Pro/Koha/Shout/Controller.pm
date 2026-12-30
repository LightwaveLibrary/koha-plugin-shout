package Koha::Plugin::Pro::Koha::Shout::Controller;

# POST /api/v1/contrib/shout/notice: the master site saying that something is waiting.
# There is no Koha login here, so the signature is the only way in, and the notice itself
# carries nothing: all it can do is make this Koha go and ask the master site.

use Modern::Perl;
use Mojo::Base 'Mojolicious::Controller';

use Koha::Plugin::Pro::Koha::Shout;
use Koha::Plugin::Pro::Koha::Shout::Sign;

our $PATH = '/api/v1/contrib/shout/notice';

sub notice {
    my $c      = shift->openapi->valid_input or return;
    my $plugin = Koha::Plugin::Pro::Koha::Shout->new;
    my $h      = $c->req->headers;

    my ($ok) = Koha::Plugin::Pro::Koha::Shout::Sign::check(
        key       => $plugin->retrieve_data('key'),
        method    => 'POST',
        path      => $PATH,
        time      => $h->header('X-Shout-Time'),
        nonce     => $h->header('X-Shout-Nonce'),
        signature => $h->header('X-Shout-Signature'),
        body      => $c->req->body,
    );
    # One answer for every failure, so a stranger learns nothing.
    return $c->render( status => 401, openapi => { error => 'Not a valid notice.' } )
        unless $ok && ( $h->header('X-Shout-App') // '' ) eq ( $plugin->retrieve_data('app_id') // '' )
        && $plugin->remember_nonce( $h->header('X-Shout-Nonce') );

    my ( $done, $why ) = $plugin->sync;
    return $c->render( status => 200, openapi => { ok => $done ? \1 : \0, ( $why ? ( reason => $why ) : () ) } );
}

1;
