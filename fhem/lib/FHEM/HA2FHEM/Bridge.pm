###############################################################################
# ha2fhem — bridge (parent) module logic
# Consumes ha2fhem MQTT discovery + state via MQTT2_CLIENT dispatch,
# creates/removes HA2FHEM_CLIENT children, routes state to them.
# (c) 2026 ha2fhem contributors, GPL-2.0
###############################################################################
package FHEM::HA2FHEM::Bridge;

use strict;
use warnings;

use FHEM::HA2FHEM::Discovery;
use FHEM::HA2FHEM::Discovery::Generic;
use FHEM::HA2FHEM::Filter;
use FHEM::HA2FHEM::Profiles;

my %DEFAULT_ICON = (vacuum => 'vacuum_top');

sub Initialize {
    my ($hash) = @_;
    $hash->{Match}    = '^autocreate=';
    $hash->{DefFn}    = 'FHEM::HA2FHEM::Bridge::Define';
    $hash->{UndefFn}  = 'FHEM::HA2FHEM::Bridge::Undef';
    $hash->{ParseFn}  = 'FHEM::HA2FHEM::Bridge::Parse';
    $hash->{SetFn}    = 'FHEM::HA2FHEM::Bridge::Set';
    $hash->{NotifyFn} = 'FHEM::HA2FHEM::Bridge::Notify';
    $hash->{AttrFn}   = 'FHEM::HA2FHEM::Bridge::Attr';
    $hash->{AttrList} = 'topicPrefix genericDiscoveryPrefix includeDevices '
                      . 'excludeDevices includeClasses IODev disable:0,1 '
                      . $main::readingFnAttributes;
    return;
}

sub Define {
    my ($hash, $def) = @_;
    my ($name, $type) = split m{\s+}, $def;

    $main::modules{HA2FHEM_BRIDGE}{defptr}{$name} = $hash;
    $hash->{devices} = {};    # device_id => { entities => { key => entity } }
    $hash->{topics}  = {};    # topic => [ [device_id, entity_key, kind], ... ]
                               # (generic discovery only; kind: state|availability)

    ::readingsSingleUpdate($hash, 'state', 'defined', 0);
    _setupIO($hash, 0);
    return;
}

# The HA birth topic. Publishing "online" here makes the ha2fhem integration
# republish every discovery config and state (see CONTRACT.md "Hard rules").
my $HA_STATUS_TOPIC = 'homeassistant/status';

sub Set {
    my ($hash, $name, $cmd, @args) = @_;
    $cmd //= '';

    return "Unknown argument $cmd, choose one of rescan:noArg" if $cmd ne 'rescan';
    return if ::IsDisabled($name);

    return _requestRepublish($hash, 'rescan');
}

# Nothing is retained, so the bridge cannot re-read what it missed -- the
# only way to repopulate is to make the publisher send everything again.
# This is HA's own birth message, so every other discovery publisher on
# the broker (zigbee2mqtt and friends) re-announces too; that is the
# documented meaning of the topic, not a side effect we can narrow.
sub _requestRepublish {
    my ($hash, $why) = @_;
    my $name = $hash->{NAME};
    my $err  = ::IOWrite($hash, 'publish', "$HA_STATUS_TOPIC online");
    if ($err) {
        ::Log3($name, 2, "$name: $why -- cannot publish to $HA_STATUS_TOPIC: $err");
        return $err;
    }
    ::Log3($name, 3, "$name: $why -- published online to $HA_STATUS_TOPIC");
    return;
}

# After a FHEM restart $hash->{devices} is empty and HA does not know. Ask for
# a republish once the IO can actually send. MQTT2_CLIENT triggers CONNECTED
# before the MQTT handshake is done and drops writes while {connecting} is
# set (cleared after SUBACK, without an event), so poll for that instead of
# publishing from the event. The same poll is armed after IO setup, which
# covers fhem.cfg load, rereadcfg and an IO that only appears later. Re-arming
# cancels the pending poll: one publish per (re)connect.
# MQTT2_SERVER has no {connecting}; its {FD} (listening socket) is enough.
my $REPUBLISH_TRIES = 60;

sub _armRepublish {
    my ($hash) = @_;
    ::RemoveInternalTimer($hash, \&_republishWhenReady);
    $hash->{'.republishTries'} = 0;
    ::InternalTimer(::gettimeofday() + 1, \&_republishWhenReady, $hash);
    return;
}

sub _republishWhenReady {
    my ($hash) = @_;
    my $name = $hash->{NAME};
    my $io = $hash->{IODev} or return;
    # The statefile may have swapped IODev after Define without calling us.
    ::setNotifyDev($hash, $io->{NAME});
    return if ::IsDisabled($name);

    if ($io->{FD} && !$io->{connecting}) {
        _requestRepublish($hash, 'IO connected');
        return;
    }
    if (++$hash->{'.republishTries'} >= $REPUBLISH_TRIES) {
        ::Log3($name, 2, "$name: $io->{NAME} not ready after $REPUBLISH_TRIES s, "
             . "no republish requested (try: set $name rescan)");
        return;
    }
    ::InternalTimer(::gettimeofday() + 1, \&_republishWhenReady, $hash);
    return;
}

sub Notify {
    my ($hash, $dev) = @_;
    my $io = $hash->{IODev} or return;
    return if $dev->{NAME} ne $io->{NAME};
    return if ::IsDisabled($hash->{NAME});

    _armRepublish($hash) if grep { $_ eq 'CONNECTED' } @{ ::deviceEvents($dev, 1) // [] };
    return;
}

# fhem.pl assigns IODev for "attr <bridge> IODev" without calling the module,
# so keep the notify filter on the wanted IO here.
# While disabled, Parse claims but ignores everything, so the readings are
# frozen; on re-enable ask for a republish to refresh them. AttrFn runs before
# the attribute is stored: IsDisabled still shows the old state here, and the
# poll checks it again when it fires.
sub Attr {
    my ($cmd, $name, $attr, $val) = @_;
    my $hash = $main::defs{$name};
    # "deleteattr <bridge>" passes no attribute name: all of them go,
    # including disable.
    $attr //= 'disable' if $cmd eq 'del';
    if ($attr eq 'IODev') {
        ::setNotifyDev($hash, $val) if $cmd eq 'set';
    }
    elsif ($attr eq 'disable' && $main::init_done && ::IsDisabled($name)
           && ($cmd eq 'del' || !$val)) {
        _armRepublish($hash);
    }
    return;
}

sub Undef {
    my ($hash) = @_;
    delete $main::modules{HA2FHEM_BRIDGE}{defptr}{ $hash->{NAME} };
    ::RemoveInternalTimer($hash);
    return;
}

# AssignIoPort only picks IOs whose Clients list contains our TYPE, so the
# clientOrder registration must happen BEFORE the assignment. May not be
# possible while FHEM is still booting (IO not defined yet) -> retry.
sub _setupIO {
    my ($hash, $tries) = @_;
    my $name = $hash->{NAME};

    if (!$hash->{IODev}) {
        my $wish = ::AttrVal($name, 'IODev', '');
        my @ios = $wish ne '' ? ($wish)
                : grep { ($main::defs{$_}{TYPE} // '') =~ /^MQTT2_(CLIENT|SERVER)$/ }
                  sort keys %main::defs;
        _registerClientOrder($name, $_) for @ios;
        ::AssignIoPort($hash);
    }
    my $io = $hash->{IODev};

    if (!$io) {
        if ($tries < 24) {
            ::InternalTimer(::gettimeofday() + 5,
                sub { _setupIO($hash, $tries + 1) }, $hash);
        } else {
            ::Log3($name, 1, "$name: no MQTT2_CLIENT IODev found, giving up. "
                 . "Define one and set 'attr $name IODev <it>'.");
        }
        return;
    }

    # No echo guard is needed on the MQTT2_CLIENT: Parse claims everything
    # under topicPrefix, including the command topics we publish ourselves, so
    # the echoes never reach MQTT2_DEVICE or autocreate. See tests/fhem/echo.t.
    ::readingsSingleUpdate($hash, 'state', 'active', 1);
    ::setNotifyDev($hash, $io->{NAME});
    _armRepublish($hash);
    return;
}

sub _registerClientOrder {
    my ($name, $ioName) = @_;
    return if !$main::defs{$ioName};
    my $co = ::AttrVal($ioName, 'clientOrder', '');
    return if $co =~ /\bHA2FHEM_BRIDGE\b/;
    $co = $co eq ''
        ? 'HA2FHEM_BRIDGE MQTT2_DEVICE MQTT_GENERIC_BRIDGE'
        : "HA2FHEM_BRIDGE $co";
    ::CommandAttr(undef, "$ioName clientOrder $co");
    ::Log3($name, 3, "$name: registered HA2FHEM_BRIDGE in clientOrder of $ioName");
    return;
}

###############################################################################
# Dispatch entry: msg = "autocreate=<ac>\0<cid>\0<topic>\0<value>"
# Return: child names (consumed), "" (consumed, quiet), () (not ours).
sub Parse {
    my ($iohash, $msg) = @_;

    $msg =~ s/^autocreate=[^\0]*\0//;
    my ($cid, $topic, $value) = split /\0/, $msg, 3;
    return () if !defined $topic;

    my @found;
    my $consumed = 0;

    for my $bname (keys %{ $main::modules{HA2FHEM_BRIDGE}{defptr} }) {
        my $bridge = $main::modules{HA2FHEM_BRIDGE}{defptr}{$bname};
        next if !$bridge->{IODev} || $bridge->{IODev} != $iohash;

        my $disabled = ::IsDisabled($bname);
        my $prefix   = ::AttrVal($bname, 'topicPrefix', 'ha2fhem');
        my $gprefix  = ::AttrVal($bname, 'genericDiscoveryPrefix', '');

        if ($topic =~ m{^\Q$prefix\E/}) {
            # Claimed even while disabled. HA2FHEM_CLIENT::Set only checks its
            # own name, so children of a disabled bridge keep publishing
            # commands; letting those echoes fall through would hand our own
            # topic tree to MQTT2_DEVICE + autocreate. Disabled means we do
            # nothing with what we claim, not that we stop claiming it.
            $consumed = 1;
            next if $disabled;

            if ($topic =~ m{^\Q$prefix\E/discovery/}) {
                push @found, _handleDiscovery($bridge, $prefix, $topic, $value);
            }
            elsif ($topic =~ m{^\Q$prefix\E/devices/([^/]+)/availability$}) {
                push @found, _updateChild($bridge, $1, undef, 'availability', $value);
            }
            elsif ($topic =~ m{^\Q$prefix\E/devices/([^/]+)/([^/]+)/state$}) {
                push @found, _handleState($bridge, $1, $2, $value);
            }
            elsif ($topic =~ m{^\Q$prefix\E/status$}) {
                ::readingsSingleUpdate($bridge, 'peer', $value, 1);
            }
            # own command topics (.../set etc.) are ignored here on purpose
        }
        # genericDiscoveryPrefix is empty (feature off) by default: the
        # bridge must never take over z2m/Tasmota devices silently. Even when
        # on, only claim ($consumed) what actually became ours — the bridge
        # sits before MQTT2_DEVICE in clientOrder, and consuming a foreign
        # message starves whatever module owns that device.
        elsif ($disabled) {
            next;
        }
        elsif ($gprefix ne '' && $topic =~ m{^\Q$gprefix\E/[^/]+/(?:[^/]+/)?[^/]+/config$}) {
            my ($claimed, @names) = _handleGenericDiscovery($bridge, $gprefix, $topic, $value);
            if ($claimed) {
                $consumed = 1;
                push @found, @names;
            }
        }
        elsif ($gprefix ne '' && $bridge->{topics}{$topic}) {
            # availability topics are typically shared installation-wide
            # (zigbee2mqtt/bridge/state) — process them but leave dispatch
            # open; only device state topics are claimed exclusively.
            my ($claimed, @names) = _handleGenericTopic($bridge, $topic, $value);
            if ($claimed) {
                $consumed = 1;
                push @found, @names;
            }
        }
    }

    return () if !$consumed;
    return @found ? @found : ('');
}

sub _handleDiscovery {
    my ($bridge, $prefix, $topic, $value) = @_;
    my $bname = $bridge->{NAME};

    if (!defined $value || $value eq '') {
        return _handleDiscoveryDelete($bridge, $prefix, $topic);
    }

    my ($entity, $err) =
        FHEM::HA2FHEM::Discovery::parse_config($prefix, $topic, $value);
    if (!$entity) {
        ::Log3($bname, 2, "$bname: $err");
        return ();
    }
    return _registerEntity($bridge, $entity);
}

sub _handleDiscoveryDelete {
    my ($bridge, $prefix, $topic) = @_;

    my (undef, $object_id) =
        FHEM::HA2FHEM::Discovery::parse_delete_topic($prefix, $topic);
    return () if !$object_id;
    return _removeEntityByObjectId($bridge, $object_id);
}

# genericDiscoveryPrefix topics: <gprefix>/<component>/[<node_id>/]<object_id>/config
# Returns ($claimed, @child_names): $claimed=0 means "not ours" — the caller
# must leave the message unconsumed so MQTT2_DEVICE & friends still see it.
sub _handleGenericDiscovery {
    my ($bridge, $gprefix, $topic, $value) = @_;
    my $bname = $bridge->{NAME};

    if (!defined $value || $value eq '') {
        return _handleGenericDiscoveryDelete($bridge, $gprefix, $topic);
    }

    my ($entity, $err) =
        FHEM::HA2FHEM::Discovery::Generic::parse_config($gprefix, $topic, $value);
    if (!$entity) {
        # foreign/broken configs are not our error — log quietly, don't claim
        ::Log3($bname, 4, "$bname: $err");
        return (0);
    }

    # ponytail: stage 1 (#17) covers switch/light/cover; stage 2 (#24) adds
    # vacuum. Everything else (fan, climate, ...) stays gated for a later
    # stage.
    my $component = $entity->{component};
    if ($component ne 'sensor' && $component ne 'binary_sensor'
        && !($component eq 'switch' || $component eq 'light' || $component eq 'cover'
             || $component eq 'vacuum')) {
        ::Log3($bname, 4, "$bname: generic component $component not yet "
             . "supported (stage 1/2: switch/light/cover/vacuum), ignored");
        return (0);
    }

    my @found = _registerEntity($bridge, $entity);
    # index topics only for entities that survived the device filter —
    # otherwise every foreign z2m/Tasmota device would leak into the index
    if ($bridge->{devices}{ $entity->{device_id} }
        && $bridge->{devices}{ $entity->{device_id} }{entities}{ $entity->{entity_key} }) {
        _registerGenericTopics($bridge, $entity);
        return (1, @found);
    }
    return (0);    # filtered out -> not ours
}

sub _handleGenericDiscoveryDelete {
    my ($bridge, $gprefix, $topic) = @_;

    my (undef, $object_id) =
        FHEM::HA2FHEM::Discovery::Generic::parse_delete_topic($gprefix, $topic);
    return (0) if !$object_id || !_ownsObjectId($bridge, $object_id);
    _removeEntityByObjectId($bridge, $object_id);
    return (1);
}

sub _ownsObjectId {
    my ($bridge, $object_id) = @_;
    for my $did (keys %{ $bridge->{devices} }) {
        my $entities = $bridge->{devices}{$did}{entities};
        return 1 if grep { $entities->{$_}{object_id} eq $object_id } keys %$entities;
    }
    return 0;
}

# _registerEntity(\%entity) — shared by ha2fhem-native and generic discovery:
# apply include/excludeDevices, store the entity, autocreate the child.
sub _registerEntity {
    my ($bridge, $entity) = @_;
    my $bname = $bridge->{NAME};

    my $did = $entity->{device_id};
    if (!FHEM::HA2FHEM::Filter::device_allowed(
            ::AttrVal($bname, 'includeDevices', undef),
            ::AttrVal($bname, 'excludeDevices', undef),
            $did, $entity->{device_name})) {
        ::Log3($bname, 4, "$bname: device $did filtered (include/excludeDevices)");
        return ();
    }

    $bridge->{devices}{$did}{entities}{ $entity->{entity_key} } = $entity;
    $bridge->{devices}{$did}{name} = $entity->{device_name};

    my $chash = $main::modules{HA2FHEM_CLIENT}{defptr}{$did};
    if (!$chash
        && FHEM::HA2FHEM::Profiles::is_main_component($entity->{component})
        && FHEM::HA2FHEM::Filter::class_allowed(
               ::AttrVal($bname, 'includeClasses', undef),
               $entity->{component})) {
        $chash = _createChild($bridge, $did, $entity);
    }
    return $chash ? ($chash->{NAME}) : ();
}

# _removeEntityByObjectId($object_id) — shared by ha2fhem-native and generic
# discovery delete (empty payload on a discovery config topic).
sub _removeEntityByObjectId {
    my ($bridge, $object_id) = @_;
    my $bname = $bridge->{NAME};

    for my $did (keys %{ $bridge->{devices} }) {
        my $entities = $bridge->{devices}{$did}{entities};
        for my $key (keys %$entities) {
            next if $entities->{$key}{object_id} ne $object_id;
            delete $entities->{$key};
            _unregisterGenericTopics($bridge, $did, $key);
            ::Log3($bname, 4, "$bname: removed entity $object_id of $did");
            if (!%$entities) {
                delete $bridge->{devices}{$did};
                my $chash = $main::modules{HA2FHEM_CLIENT}{defptr}{$did};
                if ($chash) {
                    ::Log3($bname, 3,
                        "$bname: deleting child $chash->{NAME} ($did, no entities left)");
                    ::CommandDelete(undef, $chash->{NAME});
                }
            }
            return ();
        }
    }
    return ();
}

sub _registerGenericTopics {
    my ($bridge, $entity) = @_;
    my $did = $entity->{device_id};
    my $key = $entity->{entity_key};

    # re-announcements (birth republish, z2m restart) must not stack up
    # duplicate index entries
    _unregisterGenericTopics($bridge, $did, $key);

    push @{ $bridge->{topics}{ $entity->{state_topic} } }, [$did, $key, 'state'];

    my $atopic = $entity->{config}{availability_topic};
    push @{ $bridge->{topics}{$atopic} }, [$did, $key, 'availability']
        if defined $atopic && $atopic ne '';
    return;
}

sub _unregisterGenericTopics {
    my ($bridge, $did, $key) = @_;
    for my $topic (keys %{ $bridge->{topics} }) {
        my $list = $bridge->{topics}{$topic};
        @$list = grep { !($_->[0] eq $did && $_->[1] eq $key) } @$list;
        delete $bridge->{topics}{$topic} if !@$list;
    }
    return;
}

sub _createChild {
    my ($bridge, $did, $entity) = @_;
    my $bname = $bridge->{NAME};

    # named after device_id, not device_name: the HA-side friendly name isn't
    # guaranteed unique and can change, but the child must stay reachable by
    # a stable key across discovery cycles regardless of any FHEM-side rename.
    my $cname = ::makeDeviceName('ha2fhem_' . $did);
    my $err = ::CommandDefine(undef, "$cname HA2FHEM_CLIENT $did");
    if ($err) {
        ::Log3($bname, 1, "$bname: cannot create child $cname: $err");
        return;
    }
    ::CommandAttr(undef, "$cname room HA2FHEM");
    ::CommandAttr(undef, "$cname alias $entity->{device_name}")
        if $entity->{device_name};
    my $icon = $DEFAULT_ICON{ $entity->{component} };
    ::CommandAttr(undef, "$cname icon $icon") if $icon;
    my $chash = $main::defs{$cname};
    $chash->{bridge} = $bname;
    $chash->{IODev}  = $bridge->{IODev};
    ::Log3($bname, 3, "$bname: created child $cname for HA device $did "
         . "($entity->{component})");
    return $chash;
}

sub _handleState {
    my ($bridge, $did, $entity_key, $value) = @_;

    # No discovery yet (e.g. right after a FHEM restart): without the entity
    # we cannot tell the main one, whose readings are unprefixed. Drop it;
    # the republish requested on connect delivers the state again after
    # discovery. Still consumed by Parse, it is under our prefix.
    my $entity = $bridge->{devices}{$did} && $bridge->{devices}{$did}{entities}{$entity_key};
    return () if !$entity;

    my $component = $entity->{component};
    my $is_main   = FHEM::HA2FHEM::Profiles::is_main_component($component);

    my $readings = FHEM::HA2FHEM::Profiles::state_readings(
        $component, $entity_key, $is_main, $value);
    return _updateChild($bridge, $did, $readings);
}

# generic (topic-index) dispatch: one MQTT topic can carry several entities
# (z2m publishes one shared JSON per device), so replay the message once per
# registration. Returns ($claimed, @names): only device *state* topics are
# claimed exclusively; availability topics are typically shared installation-
# wide (zigbee2mqtt/bridge/state) and other modules must keep seeing them —
# their readings still get updated here, dispatch just stays open.
sub _handleGenericTopic {
    my ($bridge, $topic, $value) = @_;

    my ($claimed, @found);
    for my $reg (@{ $bridge->{topics}{$topic} // [] }) {
        my ($did, $key, $kind) = @$reg;
        if ($kind eq 'availability') {
            _handleGenericAvailability($bridge, $did, $key, $value);
        } else {
            $claimed = 1;
            push @found, _handleGenericState($bridge, $did, $key, $value);
        }
    }
    return $claimed ? (1, @found) : (0);
}

sub _handleGenericState {
    my ($bridge, $did, $key, $value) = @_;
    my $bname  = $bridge->{NAME};
    my $entity = $bridge->{devices}{$did}{entities}{$key};
    return () if !$entity;

    my $is_main = FHEM::HA2FHEM::Profiles::is_main_component($entity->{component});
    my ($readings, $warning) =
        FHEM::HA2FHEM::Discovery::Generic::state_reading($entity, $is_main, $value);
    ::Log3($bname, 3, "$bname: $warning") if $warning;
    return _updateChild($bridge, $did, $readings);
}

sub _handleGenericAvailability {
    my ($bridge, $did, $key, $value) = @_;
    my $entity = $bridge->{devices}{$did}{entities}{$key};
    my $mapped = $entity
        ? FHEM::HA2FHEM::Discovery::Generic::availability_value($entity->{config}, $value)
        : $value;
    return _updateChild($bridge, $did, undef, 'availability', $mapped);
}

# _updateChild($bridge, $device_id, \%readings [, $single_name, $single_val])
sub _updateChild {
    my ($bridge, $did, $readings, $sname, $sval) = @_;

    my $chash = $main::modules{HA2FHEM_CLIENT}{defptr}{$did};
    return () if !$chash;

    $readings //= { $sname => $sval };
    return () if !%$readings;

    ::readingsBeginUpdate($chash);
    for my $r (sort keys %$readings) {
        ::readingsBulkUpdate($chash, $r, $readings->{$r});
    }
    ::readingsEndUpdate($chash, 1);
    return ($chash->{NAME});
}

1;
