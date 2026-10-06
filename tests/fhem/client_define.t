use strict;
use warnings;
use Test::More;
use lib 'fhem/lib';

my @updates;
BEGIN {
    *main::readingsSingleUpdate = sub { push @updates, [ @_[ 1 .. 3 ] ]; return; };
}
our $init_done;

use FHEM::HA2FHEM::Client;
*Define = \&FHEM::HA2FHEM::Client::Define;

sub define {
    my ($hash) = @_;
    @updates = ();
    Define($hash, 'ha2fhem_roomba HA2FHEM_CLIENT roomba1');
    return;
}

# child created at runtime by the bridge: fresh, no state yet -> 'defined'
$init_done = 1;
my $hash = { NAME => 'ha2fhem_roomba' };
define($hash);
is_deeply(\@updates, [ [ 'state', 'defined', 0 ] ], 'runtime define sets state defined');
is($hash->{DEVICE_ID}, 'roomba1', 'device id stored');

# fhem.cfg load: the statefile is applied afterwards and cannot beat a fresh
# timestamp, so nothing may be written here
$init_done = 0;
define({ NAME => 'ha2fhem_roomba' });
is(scalar @updates, 0, 'no state written while fhem.cfg is loading');

# an already present state reading is never overwritten
$init_done = 1;
define({ NAME => 'ha2fhem_roomba', READINGS => { state => { VAL => 'docked' } } });
is(scalar @updates, 0, 'existing state reading is left alone');

done_testing();
