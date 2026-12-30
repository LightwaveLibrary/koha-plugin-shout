use Modern::Perl;
use Test::More;
eval { require HTML::Scrubber; 1 } or plan skip_all => 'HTML::Scrubber is not installed';
require Koha::Plugin::Pro::Koha::Shout::Html;
sub c { Koha::Plugin::Pro::Koha::Shout::Html::clean(@_) }

is c('<p>Hi <strong>all</strong></p>'), '<p>Hi <strong>all</strong></p>', 'ordinary text';
is c('<a href="https://x.org/a?b=1&amp;c=2">x</a>'), '<a href="https://x.org/a?b=1&amp;c=2">x</a>', 'link';
like c('<img src="data:image/png;base64,AAAA" alt="A cat">'), qr/data:image.*alt="A cat"|alt="A cat".*data:image/, 'picture in the post';
like c('<p style="color: #fff; text-align:center">x</p>'), qr/text-align:center/, 'harmless style';
unlike c("<script>alert(1)</script>x"), qr/script|alert/, 'script and its text';
unlike c('<style>body{display:none}</style>'), qr/display/, 'style block';
for my $bad (
    '<p onclick="x()">x</p>', '<img src=x onerror=alert(1)>', '<a href="javascript:alert(1)">x</a>',
    '<a href=" java&#115;cript:alert(1)">x</a>', "<a href=\"java\nscript:alert(1)\">x</a>", '<a href="//evil.example">x</a>',
    '<img src="data:image/svg+xml;base64,AAAA">', '<iframe src="https://x.org"></iframe>', '<form action="https://x.org"><input></form>',
    '<p style="position:fixed;top:0">x</p>', '<p style="background:url(https://x.org/a)">x</p>', '<p style="color:red;background-image:url(//x)">x</p>',
    '<svg onload=alert(1)></svg>', '<base href="https://x.org">', '<meta http-equiv="refresh" content="0">', '<!--[if IE]><b>x</b><![endif]-->',
    '<object data="x"></object>', '<link rel=stylesheet href="https://x.org/a.css">', '<p id="login" class="modal">x</p>',
) {
    unlike c($bad), qr/onclick|onerror|onload|script|evil|svg|iframe|form|input|position|url\(|base|meta|<!--|object|link|id=|class=/i, "removed: $bad";
}
done_testing;
