use Modern::Perl;
use Test::More;
use JSON ();
my $dir = 'Koha/Plugin/Pro/Koha/Shout';
sub slurp { open my $fh, '<:raw', $_[0] or die "$_[0]: $!"; local $/; scalar <$fh> }
my %t = map { m{([a-z]+)\.json$}; $1 => JSON->new->utf8->decode( slurp($_) ) } glob "$dir/i18n/*.json";
is_deeply [ sort keys %t ], [qw(cy en es fr ga gd)], 'six languages';
for my $c ( sort keys %t ) {
    is_deeply [ sort keys %{ $t{$c} } ], [ sort keys %{ $t{en} } ], "$c has every string";
    for my $k ( keys %{ $t{en} } ) {
        my ( $want, $got ) = map { join ' ', sort $_ =~ /\{\w+\}/g } $t{en}{$k}, $t{$c}{$k} // '';
        is $got, $want, "$c $k keeps its placeholders" if $got ne $want;
    }
}
my %used;
$used{$_}++ for slurp("$dir/configure.tt") =~ /tr\.t\('(\w+)'/g, slurp('Koha/Plugin/Pro/Koha/Shout.pm') =~ /\$tr->(?:t|html)\('(\w+)'/g;
$used{"done_$_"}++ for qw(checked removed saved test_posted test_removed);
$used{"err_$_"}++  for qw(unreachable refused too_many server not_connected busy failed bad_url);
ok $t{en}{$_}, "$_ exists" for grep { !/^(done|err)_$/ } sort keys %used;
done_testing;
