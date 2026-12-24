use strict;
use warnings;
use Test::More;
use lib 'fhem/lib';

# After a FHEM restart $bridge->{devices} is empty and nothing is retained, so
# the bridge asks HA for a republish. MQTT2_CLIENT triggers CONNECTED while its
# MQTT handshake is still running ({connecting} set) and drops writes until
# then, so the publish has to wait for {connecting} to clear.
my @published;
my @events;
my @timers;
my @logged;
our (%disabled, %notifydev, $ioerr);
BEGIN {
    *main::IOWrite      = sub { push @published, [ @_[ 1 .. $#_ ] ]; return $main::ioerr; };
    *main::Log3         = sub { push @logged, $_[2]; return; };
    *main::IsDisabled   = sub { return $main::disabled{ $_[0] } ? 1 : 0; };
    *main::deviceEvents = sub { return [@events]; };
    *main::gettimeofday = sub { return 1000; };
    *main::InternalTimer       = sub { push @timers, $_[1]; return; };
    *main::RemoveInternalTimer = sub { @timers = grep { $_ != \&FHEM::HA2FHEM::Bridge::_republishWhenReady } @timers; return; };
    *main::setNotifyDev = sub { $main::notifydev{ $_[0]{NAME} } = $_[1]; return; };
    *main::readingsSingleUpdate = sub { return; };
    *main::AttrVal      = sub { return $_[2]; };
    *main::AssignIoPort = sub { return; };
}

use FHEM::HA2FHEM::Bridge;
*Notify = \&FHEM::HA2FHEM::Bridge::Notify;
*Set    = \&FHEM::HA2FHEM::Bridge::Set;
*Attr   = \&FHEM::HA2FHEM::Bridge::Attr;

my $io = { NAME => 'MqttBroker', FD => 7 };
my $bridge = { NAME => 'ha2fhem_bridge', IODev => $io };

# run the pending poll timer once
sub tick {
    my @t = @timers;
    @timers = ();
    $_->($bridge) for @t;
    return;
}
sub fire {
    my ($dev, @ev) = @_;
    @published = (); @timers = (); @events = @ev;
    Notify($bridge, $dev);
    return;
}

# CONNECTED while the MQTT handshake runs: nothing yet, publish once it is done
$io->{connecting} = 2;
fire($io, 'CONNECTED');
is(scalar @published, 0, 'CONNECTED: no immediate publish');
is(scalar @timers, 1, 'CONNECTED: poll armed');
tick();
is(scalar @published, 0, 'still connecting: nothing published');
is(scalar @timers, 1, 'still connecting: poll re-armed');
delete $io->{connecting};
tick();
is(scalar @published, 1, 'handshake done: published once');
is_deeply($published[0], [ 'publish', 'homeassistant/status online' ],
    'publishes online to the HA status topic');
is(scalar @timers, 0, 'poll stops after publishing');

# a second CONNECTED before the poll ran replaces the first one
fire($io, 'CONNECTED');
Notify($bridge, $io);
is(scalar @timers, 1, 'repeated CONNECTED keeps a single poll');

# irrelevant events / devices
fire($io, 'DISCONNECTED');
is(scalar @timers, 0, 'DISCONNECTED arms nothing');
fire({ NAME => 'other' }, 'CONNECTED');
is(scalar @timers, 0, 'foreign device ignored');

# disabled bridge: no poll from the event, none published from a pending one
$disabled{ha2fhem_bridge} = 1;
fire($io, 'CONNECTED');
is(scalar @timers, 0, 'disabled: no poll armed');
FHEM::HA2FHEM::Bridge::_armRepublish($bridge);
tick();
is(scalar @published, 0, 'disabled: pending poll publishes nothing');
delete $disabled{ha2fhem_bridge};

# IO that never becomes ready: give up after the maximum number of tries
@published = (); @logged = ();
$io->{connecting} = 2;
FHEM::HA2FHEM::Bridge::_armRepublish($bridge);
my $n = 0;
while (@timers && $n < 1000) { tick(); $n++ }
is($n, 60, 'gives up after 60 tries');
is(scalar @published, 0, 'gave up without publishing');
like($logged[-1], qr/not ready after 60 s/, 'give-up is logged');
delete $io->{connecting};

# MQTT2_SERVER has FD but never {connecting}: publishes at the first poll
FHEM::HA2FHEM::Bridge::_armRepublish($bridge);
tick();
is(scalar @published, 1, 'IO without connecting flag publishes');

# IO without an FD (closed) is not ready
delete $io->{FD};
@published = ();
FHEM::HA2FHEM::Bridge::_armRepublish($bridge);
tick();
is(scalar @published, 0, 'IO without FD is not ready');
$io->{FD} = 7;
@timers = ();

# rescan surfaces an IO error and does not claim success
$ioerr = 'Ignoring the message as MqttBroker is not yet connected';
@logged = ();
is(Set($bridge, 'ha2fhem_bridge', 'rescan'), $ioerr, 'rescan returns the IO error');
unlike(join("\n", @logged), qr/published online/, 'failure is not logged as published');
$ioerr = undef;

# notify filter follows the IODev attribute
$main::defs{ha2fhem_bridge} = $bridge;
Attr('set', 'ha2fhem_bridge', 'IODev', 'OtherBroker');
is($notifydev{ha2fhem_bridge}, 'OtherBroker', 'attr IODev updates NOTIFYDEV');

# re-enabling a disabled bridge refreshes the readings
$disabled{ha2fhem_bridge} = 1;
$main::init_done = 1;
@published = (); @timers = ();
Attr('set', 'ha2fhem_bridge', 'disable', '0');
is(scalar @timers, 1, 'disable 1->0 arms the poll');
delete $disabled{ha2fhem_bridge};
tick();
is(scalar @published, 1, 'disable 1->0 publishes once');

$disabled{ha2fhem_bridge} = 1;
@published = (); @timers = ();
Attr('del', 'ha2fhem_bridge', 'disable');
is(scalar @timers, 1, 'deleteattr disable arms the poll');
delete $disabled{ha2fhem_bridge};
tick();
is(scalar @published, 1, 'deleteattr disable publishes once');

# deleteattr without an attribute name: no warnings, same re-enable handling
my @warn;
local $SIG{__WARN__} = sub { push @warn, @_ };
$disabled{ha2fhem_bridge} = 1;
@published = (); @timers = ();
Attr('del', 'ha2fhem_bridge', undef);
is(scalar @timers, 1, 'deleteattr of everything re-arms a disabled bridge');
delete $disabled{ha2fhem_bridge};
@timers = ();
Attr('del', 'ha2fhem_bridge', undef);
is(scalar @timers, 0, 'deleteattr of everything on an enabled bridge arms nothing');
is_deeply(\@warn, [], 'no warnings');

@timers = ();
Attr('set', 'ha2fhem_bridge', 'disable', '1');
is(scalar @timers, 0, 'setting disable 1 arms nothing');

$disabled{ha2fhem_bridge} = 1;
$main::init_done = 0;
Attr('set', 'ha2fhem_bridge', 'disable', '0');
is(scalar @timers, 0, 'enabling at cfg load arms nothing');
$main::init_done = 1;
delete $disabled{ha2fhem_bridge};
Attr('set', 'ha2fhem_bridge', 'disable', '0');
is(scalar @timers, 0, 'disable 0 on an enabled bridge arms nothing');

# IO setup limits notifies to the IO and arms the startup poll
%notifydev = (); @timers = ();
FHEM::HA2FHEM::Bridge::_setupIO($bridge, 0);
is($notifydev{ha2fhem_bridge}, 'MqttBroker', 'setup sets NOTIFYDEV to the IO');
is(scalar @timers, 1, 'setup arms the startup poll');

# the statefile can swap IODev after setup (fhem.pl does not call the module):
# the startup poll moves NOTIFYDEV to the final IO, and its CONNECTED triggers
# a republish
my $io2 = { NAME => 'OtherClient', FD => 8 };
%notifydev = (); @timers = (); @published = ();
$bridge->{IODev} = $io2;
FHEM::HA2FHEM::Bridge::_armRepublish($bridge);
tick();
is($notifydev{ha2fhem_bridge}, 'OtherClient', 'poll moves NOTIFYDEV to the final IODev');
fire($io2, 'CONNECTED');
tick();
is(scalar @published, 1, 'CONNECTED from the new IODev republishes');

# also while disabled, so re-enabling finds the right filter
$disabled{ha2fhem_bridge} = 1;
%notifydev = ();
$bridge->{IODev} = $io;
FHEM::HA2FHEM::Bridge::_republishWhenReady($bridge);
is($notifydev{ha2fhem_bridge}, 'MqttBroker', 'disabled: NOTIFYDEV still follows IODev');
delete $disabled{ha2fhem_bridge};

done_testing();
