use strict;
use warnings;
use Test::More;
use lib 'fhem/lib';

# The bridge publishes its own command topics through the very MQTT2_CLIENT it
# listens on, so every command echoes straight back into Parse. These tests pin
# down that the echo is swallowed by the bridge itself -- which is what makes
# the ignoreRegexp echo guard on the MQTT2_CLIENT optional rather than
# mandatory (see fhem/README.md "Echo guard").
my @logged;
my @defined;
my @readings;
BEGIN {
    *main::Log3       = sub { push @logged, $_[2]; return; };
    *main::IsDisabled = sub { return $main::disabled{ $_[0] } ? 1 : 0; };
    *main::AttrVal    = sub { return $main::attrs{ $_[0] }{ $_[1] } // $_[2]; };
    *main::CommandDefine = sub { push @defined, $_[1]; return; };
    *main::readingsSingleUpdate = sub { push @readings, [ $_[0]{NAME}, $_[1], $_[2] ]; return; };
    *main::readingsBeginUpdate  = sub { return; };
    *main::readingsBulkUpdate   = sub { push @readings, [ $_[0]{NAME}, $_[1], $_[2] ]; return; };
    *main::readingsEndUpdate    = sub { return; };
}
our %disabled;
our %attrs;

use FHEM::HA2FHEM::Bridge;

my $IO = { NAME => 'mqtt2' };

sub make_bridge {
    my $hash = { NAME => 'ha2fhem_bridge', IODev => $IO, devices => {}, topics => {} };
    $main::modules{HA2FHEM_BRIDGE}{defptr} = { ha2fhem_bridge => $hash };
    return $hash;
}

# Dispatch hands ParseFn "autocreate=<ac>\0<cid>\0<topic>\0<value>".
sub parse_topic {
    my ($topic, $value) = @_;
    @defined  = ();
    @readings = ();
    return FHEM::HA2FHEM::Bridge::Parse($IO, join "\0", 'autocreate=1', 'mqtt2', $topic, $value);
}

my $bridge = make_bridge();

###############################################################################
# Every command topic the bridge publishes echoes back. Parse must claim it
# (non-empty return => Dispatch stops here) without acting on it, otherwise the
# echo reaches MQTT2_DEVICE + autocreate and spawns ghost devices.
###############################################################################
for my $kind (qw(set set_fan_speed send_command set_position)) {
    my @r = parse_topic("ha2fhem/devices/roomba1/vacuum/$kind", 'start');
    is(scalar @r, 1, "$kind echo: Parse returns one element");
    is($r[0], '', "$kind echo: consumed quietly, nothing dispatched to a child");
    is(scalar @defined, 0, "$kind echo: no device autocreated");
    is(scalar @readings, 0, "$kind echo: no reading written");
}

# The same holds for a renamed prefix, which is the case the hand-written
# ignoreRegexp gets wrong most easily.
$attrs{ha2fhem_bridge}{topicPrefix} = 'myha';
my @r = parse_topic('myha/devices/roomba1/vacuum/set', 'start');
is($r[0], '', 'custom topicPrefix: command echo consumed too');
is(scalar @defined, 0, 'custom topicPrefix: no device autocreated');
delete $attrs{ha2fhem_bridge}{topicPrefix};

# Foreign traffic must stay untouched, or the bridge starves other modules.
@r = parse_topic('zigbee2mqtt/kitchen_light/set', 'ON');
is(scalar @r, 0, 'foreign topic not consumed');

###############################################################################
# Residual risk: HA2FHEM_CLIENT::Set only checks its own name, so children of a
# *disabled* bridge keep publishing commands. Those echoes must still be
# claimed -- a disabled bridge means "do nothing", not "let autocreate loose on
# my own topic tree".
###############################################################################
$disabled{ha2fhem_bridge} = 1;
@r = parse_topic('ha2fhem/devices/roomba1/vacuum/set', 'start');
is(scalar @r, 1, 'disabled bridge: own command echo still claimed');
is($r[0], '', 'disabled bridge: claimed quietly');
is(scalar @defined, 0, 'disabled bridge: no device autocreated');

# A disabled bridge must not act on state either -- claimed, but inert.
@r = parse_topic('ha2fhem/devices/roomba1/vacuum/state', 'docked');
is(scalar @r, 1, 'disabled bridge: state claimed');
is($r[0], '', 'disabled bridge: state not routed to a child');
is(scalar @defined, 0, 'disabled bridge: state does not autocreate');

# ...but it still must not touch anyone else's topics.
@r = parse_topic('zigbee2mqtt/kitchen_light/set', 'ON');
is(scalar @r, 0, 'disabled bridge: foreign topic still not consumed');
delete $disabled{ha2fhem_bridge};

###############################################################################
# State for an entity that was never discovered (typically right after a FHEM
# restart): consumed, but dropped. Without the entity the main one cannot be
# told, so the readings would land under "vacuum_state" instead of "state",
# and the registry must not grow a phantom device that Client::_resolve finds.
###############################################################################
$bridge = make_bridge();
$main::modules{HA2FHEM_CLIENT}{defptr}{roomba1} = { NAME => 'ha2fhem_roomba1' };
@r = parse_topic('ha2fhem/devices/roomba1/vacuum/state', '{"state":"docked"}');
is(scalar @r, 1, 'undiscovered state: still claimed');
is($r[0], '', 'undiscovered state: no child updated');
is(scalar @readings, 0, 'undiscovered state: no readings written');
is(scalar @defined, 0, 'undiscovered state: no device autocreated');
ok(!exists $bridge->{devices}{roomba1}, 'undiscovered state: registry not autovivified');
delete $main::modules{HA2FHEM_CLIENT}{defptr}{roomba1};

done_testing();
