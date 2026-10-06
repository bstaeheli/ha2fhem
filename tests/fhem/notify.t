use strict;
use warnings;
use Test::More;
use lib 'fhem/lib';

# The bridge asks HA for a republish when its IO (re)connects, because after a
# FHEM restart $bridge->{devices} is empty and nothing is retained.
my @published;
my @events;
our (%disabled, %iostate);
BEGIN {
    *main::IOWrite      = sub { push @published, [ @_[ 1 .. $#_ ] ]; return; };
    *main::Log3         = sub { return; };
    *main::IsDisabled   = sub { return $main::disabled{ $_[0] } ? 1 : 0; };
    *main::deviceEvents = sub { return [@events]; };
    *main::ReadingsVal  = sub { return $main::iostate{ $_[0] } // $_[2]; };
}

use FHEM::HA2FHEM::Bridge;
*Notify = \&FHEM::HA2FHEM::Bridge::Notify;

my $io = { NAME => 'MqttBroker' };
sub bridge { return { NAME => 'ha2fhem_bridge', IODev => $io } }
sub fire {
    my ($dev, @ev) = @_;
    @published = ();
    @events    = @ev;
    Notify(bridge(), $dev);
    return scalar @published;
}
my $global = { NAME => 'global' };

is(fire($io, 'CONNECTED'), 1, 'IO CONNECTED publishes');
is_deeply($published[0], [ 'publish', 'homeassistant/status online' ],
    'publishes online to the HA status topic');
is(fire($io, 'DISCONNECTED'), 0, 'IO DISCONNECTED does not publish');
is(fire($io, 'opened'),       0, 'other IO events do not publish');
is(fire({ NAME => 'other' }, 'CONNECTED'), 0, 'foreign device ignored');

# global INITIALIZED: only if the IO is already fully connected
%iostate = ();
is(fire($global, 'INITIALIZED'), 0, 'INITIALIZED, IO not open: wait for CONNECTED');
$iostate{MqttBroker} = 'opened';
is(fire($global, 'INITIALIZED'), 1, 'INITIALIZED with IO open publishes');
is(fire($global, 'REREADCFG'),   1, 'REREADCFG with IO open publishes');
is(fire($global, 'SAVE'),        0, 'other global events ignored');
$io->{connecting} = 2;
is(fire($global, 'INITIALIZED'), 0, 'IO still in MQTT handshake: wait for CONNECTED');
delete $io->{connecting};

# disabled bridge stays silent; so does one without IO
$disabled{ha2fhem_bridge} = 1;
is(fire($io, 'CONNECTED'),       0, 'disabled bridge: silent on CONNECTED');
is(fire($global, 'INITIALIZED'), 0, 'disabled bridge: silent on INITIALIZED');
delete $disabled{ha2fhem_bridge};
@published = ();
@events    = ('CONNECTED');
Notify({ NAME => 'ha2fhem_bridge' }, $io);
is(scalar @published, 0, 'bridge without IODev does not publish');

done_testing();
