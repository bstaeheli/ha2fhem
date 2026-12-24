# ha2fhem — FHEM side

Consumes `ha2fhem` MQTT discovery (published by the [HA integration](../custom_components/ha2fhem/README.md)
or, opt-in, by other discovery producers — see below) and creates one FHEM
device per Home Assistant device. Topic tree and payload schemas: [CONTRACT.md](../CONTRACT.md).

## Requirements

- A running FHEM install.
- An MQTT broker both FHEM and Home Assistant can reach.
- An `MQTT2_CLIENT` in FHEM connected to that broker (create one if you don't
  already have one — see below).

## Install

```
update all https://codeberg.org/bstaeheli/ha2fhem/raw/branch/main/fhem/controls_ha2fhem.txt
shutdown restart
```

This pulls `10_HA2FHEM_BRIDGE.pm`, `11_HA2FHEM_CLIENT.pm` and the
`FHEM::HA2FHEM::*` library modules. The restart is required — FHEM only
picks up new `.pm` files on load.

## Configure

### 1. MQTT2_CLIENT

Skip this if you already have one pointed at your broker:

```
define mqtt2 MQTT2_CLIENT <broker-host>:1883
```

If the broker needs credentials (`username` is an attribute, the password is
stored via `set`):

```
attr mqtt2 username <user>
set mqtt2 password <pass>
```

### 2. The bridge

```
define ha2fhem HA2FHEM_BRIDGE
```

The bridge picks up the `MQTT2_CLIENT` automatically if there's only one
(`IODev`, set explicitly with `attr ha2fhem IODev <name>` otherwise), and
registers itself at the front of that client's `clientOrder` so it sees
discovery/state traffic before `MQTT2_DEVICE` and friends.

That's the whole setup. No echo guard, no `ignoreRegexp`, nothing else to
configure.

### Why there is no echo guard

The bridge publishes its own command topics (`.../set`, `.../set_fan_speed`,
`.../send_command`, `.../set_position`) through the same `MQTT2_CLIENT` it
listens on, so every command echoes straight back in. The bridge claims
*everything* under its `topicPrefix` and drops the command echoes itself, so
they never reach `MQTT2_DEVICE` or autocreate — including while the bridge is
`disable`d, and whatever you set `topicPrefix` to. `tests/fhem/echo.t` pins
this down.

Earlier versions asked for an `ignoreRegexp` on the `MQTT2_CLIENT` here. It
was never load-bearing, and a hand-written one is easy to get wrong (it must
be anchored, and it has to track `topicPrefix`), so it is gone. An existing
one does no harm — it only saves the broker traffic a little earlier.

## Commands

| Command | Meaning |
|---------|---------|
| `set <bridge> rescan` | Ask the HA side to republish all discovery and state, so devices missing on the FHEM side get announced again. |

Nothing is published retained, so the bridge cannot re-read what it missed —
asking the publisher to send everything again is the only way to repopulate
short of restarting Home Assistant.

`rescan` works by publishing `online` to `homeassistant/status`, Home
Assistant's own birth topic. **Every other discovery publisher on the same
broker re-announces too** (zigbee2mqtt and friends). That is what the topic
means and it cannot be narrowed to ha2fhem alone; on a broker shared with
`MQTT2_DEVICE`s, know this before you use it. Reloading the ha2fhem config
entry on the HA side has the same effect on ha2fhem without touching anyone
else.

The bridge sends the same request on its own after every (re)connect of the
MQTT2_CLIENT once the MQTT handshake is complete (this includes FHEM startup),
and when the bridge is re-enabled. The re-announce side effect described
above for `rescan` (zigbee2mqtt and other publishers on the broker re-announce
too) therefore also happens on every (re)connect and on re-enabling; setting
`disable` is the only way to opt out. Nothing is sent while it is disabled
(its readings stay frozen then). A running FHEM needs a
`shutdown restart` to pick up the updated module.

## Attributes

Set on the bridge device (`ha2fhem` above):

| Attribute | Meaning |
|-----------|---------|
| `topicPrefix` | MQTT topic prefix. Default `ha2fhem`. Must match the HA side's `topic_prefix`. |
| `genericDiscoveryPrefix` | Opt-in: also consume plain HA MQTT discovery from other producers (zigbee2mqtt, Tasmota, ESPHome) under this prefix (e.g. `homeassistant`). Off by default. See the [coexistence section](../README.md#coexistence-with-mqtt2_device) in the root README before enabling this on a broker that already has `MQTT2_DEVICE`s. |
| `includeDevices` | Comma/space-separated HA device ids or names to allow. Empty = all. |
| `excludeDevices` | Same syntax; wins over `includeDevices`. |
| `includeClasses` | Comma/space-separated component names to allow as main (controllable) devices, e.g. `vacuum cover`. Empty = all. `sensor`/`binary_sensor` always follow their device regardless of this filter. |
| `disable` | `0`/`1`, standard FHEM disable. |

## What you get

One `HA2FHEM_CLIENT` device per Home Assistant device, auto-created in room
`HA2FHEM` as discovery arrives — nothing to `define` by hand. Named
`ha2fhem_<device_id>` (the HA device registry id, stable and unique — the
HA-side friendly name isn't guaranteed unique and can change) with the HA
friendly name set as `alias`; rename it in FHEM to whatever you like, the
bridge keeps tracking it by its FHEM definition (device_id), not by name.
All of the device's entities (main entity plus its sensors/binary_sensors)
show up as readings on that one device. Setters appear automatically, gated
by the HA side's `supported_features` (when unknown, e.g. right after
startup, all setters for the class are shown rather than none):

| Device class | Setters |
|---|---|
| `vacuum` | `start`, `stop`, `pause`, `return_to_base`, `dock`, `locate`, `clean_spot`, `fan_speed <value>`, `send_command <cmd>` |
| `cover` | `open`, `close`, `stop`, `pct` (slider 0–100) |
| `switch` | `on`, `off` |
| `light` | `on`, `off` (brightness is mirrored read-only, not yet settable) |

Example:

```
set ha2fhem_938f06e1532d38f49aaaf4cefee3b233 start
```
(or rename it first — `rename ha2fhem_938f06e1532d38f49aaaf4cefee3b233 vacuum_livingroom`,
then `set vacuum_livingroom start`)

Supported device classes today: `vacuum`, `cover`, `switch`, `light`, plus
`sensor`/`binary_sensor` as read-only readings on whichever device they
belong to. Full topic/payload details: [CONTRACT.md](../CONTRACT.md).

## Troubleshooting

**No children appearing:**

- `list ha2fhem` shows the `peer` reading once the HA side has announced
  itself on `<prefix>/status`. If it stays empty, nothing is arriving at all.
- Check the `MQTT2_CLIENT` has no leftover `ignoreRegexp` eating the
  discovery messages. Older setup instructions asked for one here, and an
  unanchored pattern also matches inside discovery config JSON (which embeds
  the command topics as values). It is no longer needed — just delete it.
- Check `clientOrder` on the `MQTT2_CLIENT` actually lists `HA2FHEM_BRIDGE`
  (`attr mqtt2 clientOrder`) — the bridge registers itself on `define`, but
  only while FHEM already knows about the `MQTT2_CLIENT`.
- Check `topicPrefix` on the bridge matches `topic_prefix` configured on the
  HA integration side (both default to `ha2fhem`, but a mismatch here means
  the bridge never sees the discovery topics).
- Once the above are in order, `set <bridge> rescan` makes the HA side
  announce everything again. The bridge already does this by itself after
  every (re)connect of the MQTT2_CLIENT and when it is re-enabled, so a late
  start normally recovers on its own; if it did not, the log says the client
  was not ready within 60 s, and `rescan` is the manual retry.

**A child is named after the device name, not the device id:** it was
created by a bridge older than the `ha2fhem_<device_id>` naming. FHEM never
renames existing devices, so update the module and then `delete` the child —
the next `rescan` recreates it under the correct name, with the friendly
name kept as `alias`.
