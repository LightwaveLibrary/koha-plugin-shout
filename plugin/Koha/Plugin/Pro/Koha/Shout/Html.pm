package Koha::Plugin::Pro::Koha::Shout::Html;

# The last check on a post's HTML before it goes into this Koha's news. The master site cleans
# it too, but this library's pages are this plugin's job: nothing here trusts the sender.
# Everything not listed is removed. HTML::Scrubber ships with Koha.

use Modern::Perl;
use HTML::Scrubber;

my $LINK  = qr{^\s*(?:https?://|mailto:|tel:|\#|/(?!/))[^\s"'<>]*\s*$}i;
my $IMAGE = qr{^\s*(?:https?://[^\s"'<>]*|data:image/(?:png|jpeg|gif|webp);base64,[A-Za-z0-9+/=\s]+)\s*$}i;
my $SIZE  = qr{^\d{1,4}%?$};

# Looks only: nothing that can load a file or move content over the rest of the page.
my $PROPERTY = qr{(?:color|background-color|text-align|text-decoration|font-weight|font-style|font-size
    |line-height|width|max-width|height|vertical-align|list-style-type|border-collapse
    |(?:border|margin|padding)(?:-(?:top|right|bottom|left))?|float)}xi;
my $VALUE = qr{(?:rgba?\([\d\s.,%]+\)|[\#\w\s.,%])+}i;
my $STYLE = qr{^\s*$PROPERTY\s*:\s*$VALUE(?:;\s*$PROPERTY\s*:\s*$VALUE)*;?\s*$};

my @PLAIN = qw(p br hr div span h1 h2 h3 h4 h5 h6 strong b em i u s del ins sub sup small mark
    ul ol li dl dt dd blockquote pre code figure figcaption table caption thead tbody tfoot tr);

sub clean {
    my ($html) = @_;
    my %look  = ( style => $STYLE, title => 1, lang => qr{^[A-Za-z0-9-]{1,20}$}, dir => qr{^(?:ltr|rtl)$}i );
    my %cell  = ( %look, colspan => qr{^\d{1,2}$}, rowspan => qr{^\d{1,2}$}, scope => qr{^(?:row|col)$}i );
    my $scrub = HTML::Scrubber->new(
        default => [ 0, { '*' => 0 } ],
        comment => 0,
        process => 0,
        script  => 0,
        style   => 0,
        rules   => [
            ( map { $_ => { %look, '*' => 0 } } @PLAIN ),
            td  => { %cell, '*' => 0 },
            th  => { %cell, '*' => 0 },
            a   => { %look, href => $LINK, '*' => 0 },
            img => { %look, src => $IMAGE, alt => 1, width => $SIZE, height => $SIZE, '*' => 0 },
        ],
    );
    return $scrub->scrub( $html // '' ) // '';
}

1;
