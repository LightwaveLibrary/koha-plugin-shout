# The notice address, through Koha's real REST API. Same setup as t/koha.t.
BEGIN { require Test::More; Test::More::plan( skip_all => 'set SHOUT_TEST_KOHA=1 with a scratch Koha' ) unless $ENV{SHOUT_TEST_KOHA} }
use Modern::Perl; use Test::More; BEGIN { require Test::Mojo }
BEGIN { require Koha::Plugins; require Koha::Plugin::Pro::Koha::Shout }
my $dbh=C4::Context->dbh;
$dbh->do("DELETE FROM plugin_data WHERE plugin_class LIKE '%Shout'");
my $p=Koha::Plugin::Pro::Koha::Shout->new({enable_plugins=>1}); $p->install;
Koha::Plugins->new({enable_plugins=>1})->InstallPlugins; $p->enable;
$dbh->do("REPLACE INTO systempreferences (variable,value) VALUES ('RESTPublicAPI','0')");
my $t=Test::Mojo->new('Koha::REST::V1'); my $path='/api/v1/contrib/shout/notice';
$t->post_ok($path)->status_is(401);
my $h=sub{ Koha::Plugin::Pro::Koha::Shout::Sign::headers(app_id=>$p->retrieve_data('app_id'),key=>$p->retrieve_data('key'),method=>'POST',path=>$path,body=>'{}',@_)};
my $good=$h->();
$t->post_ok($path,$good,'{}')->status_is(200)->json_is('/reason','not_connected');

$t->post_ok($path,$good,'{}')->status_is(401);
$t->post_ok($path,$h->(key=>'x'x64),'{}')->status_is(401);
$t->post_ok($path,$h->(time=>time-900),'{}')->status_is(401);
$t->post_ok($path,$h->(),'{"a":1}')->status_is(401);
$t->post_ok($path,$h->(app_id=>'other'),'{}')->status_is(401);
done_testing;
