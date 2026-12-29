package Koha::Plugin::Pro::Koha::Shout;

use Modern::Perl;
use base qw(Koha::Plugins::Base);

use C4::Context;

use Koha::Plugin::Pro::Koha::Shout::Pairing;

our $VERSION = '0.0.1';

our $metadata = {
    name            => 'Koha Shout',
    author          => 'Koha Shout contributors',
    date_authored   => '2026-12-29',
    date_updated    => '2026-12-29',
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

# Which Koha news item belongs to which Shout post and branch.
sub posts_table { return $_[0]->get_qualified_table_name('posts') }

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

    # The app ID and key are made once and survive upgrades.
    $self->store_data( { app_id => Koha::Plugin::Pro::Koha::Shout::Pairing::new_app_id() } )
        unless $self->retrieve_data('app_id');
    $self->store_data( { key => Koha::Plugin::Pro::Koha::Shout::Pairing::new_key() } )
        unless $self->retrieve_data('key');
    return 1;
}

sub install { return $_[0]->_ensure_schema }
sub upgrade { return $_[0]->_ensure_schema }

# News already published stays in Koha.
sub uninstall {
    my ($self) = @_;
    my $dbh = C4::Context->dbh;
    $dbh->do("DROP TABLE IF EXISTS $_") for $self->posts_table, $self->nonces_table;
    return 1;
}

1;
