###############################################################################
# ha2fhem — thin stub, all logic in FHEM::HA2FHEM::Bridge
# https://codeberg.org/bstaeheli/ha2fhem — GPL-2.0
###############################################################################
package main;

use strict;
use warnings;

use FHEM::HA2FHEM::Bridge;

sub HA2FHEM_BRIDGE_Initialize { goto &FHEM::HA2FHEM::Bridge::Initialize }

1;

=pod

=item summary    bridge consuming ha2fhem MQTT discovery, creates HA2FHEM_CLIENT devices
=item summary_DE Bridge fuer ha2fhem MQTT Discovery, erzeugt HA2FHEM_CLIENT Geraete

=begin html

<a id="HA2FHEM_BRIDGE"></a>
<h3>HA2FHEM_BRIDGE</h3>
<ul>
  Consumes ha2fhem MQTT discovery and state messages (published by the
  <b>ha2fhem</b> Home Assistant integration) via an MQTT2_CLIENT and creates
  one HA2FHEM_CLIENT device per Home Assistant device.
  See <a href="https://codeberg.org/bstaeheli/ha2fhem">the project page</a>.
  <br><br>

  <a id="HA2FHEM_BRIDGE-define"></a>
  <b>Define</b>
  <ul>
    <code>define &lt;name&gt; HA2FHEM_BRIDGE</code><br>
    Requires a defined MQTT2_CLIENT (selected via IODev, automatic if there
    is only one). The bridge registers itself in the IO's clientOrder.
  </ul><br>

  <a id="HA2FHEM_BRIDGE-set"></a>
  <b>Set</b>
  <ul>
    <li><a id="HA2FHEM_BRIDGE-set-rescan">rescan</a><br>
      Ask the Home Assistant side to republish everything, so devices that
      are missing on the FHEM side are announced again. Nothing is published
      retained, so this is the only way to repopulate without restarting
      Home Assistant.<br>
      This works by publishing <code>online</code> to
      <code>homeassistant/status</code>, Home Assistant's own birth topic.
      Every other discovery publisher on the same broker (zigbee2mqtt and
      friends) therefore re-announces as well &mdash; that is what the topic
      means, and it cannot be narrowed to ha2fhem alone.<br>
      The same request is sent automatically after every (re)connect of the
      MQTT2_CLIENT, once the MQTT handshake is complete, and once after FHEM
      startup, so a FHEM restart does not leave the readings stale until Home
      Assistant republishes. The re-announce side effect above applies to
      these automatic requests too; <code>disable</code> is the only
      opt-out. Nothing is sent while the bridge is
      disabled; its readings stay frozen then, and re-enabling it (attribute
      <code>disable</code> set to 0 or deleted) requests a republish to
      refresh them.</li>
  </ul><br>

  <a id="HA2FHEM_BRIDGE-attr"></a>
  <b>Attributes</b>
  <ul>
    <li><a id="HA2FHEM_BRIDGE-attr-topicPrefix">topicPrefix</a><br>
      MQTT topic prefix, default <code>ha2fhem</code>.</li>
    <li><a id="HA2FHEM_BRIDGE-attr-genericDiscoveryPrefix">genericDiscoveryPrefix</a><br>
      Opt-in: also consume plain HA MQTT discovery from other producers
      (zigbee2mqtt, Tasmota, ESPHome) under this prefix, e.g.
      <code>homeassistant</code>. Off by default. See the coexistence section
      of the project README before enabling this on a broker that already
      has MQTT2_DEVICEs.</li>
    <li><a id="HA2FHEM_BRIDGE-attr-includeDevices">includeDevices</a><br>
      Comma/space separated HA device ids or names. Empty = all.</li>
    <li><a id="HA2FHEM_BRIDGE-attr-excludeDevices">excludeDevices</a><br>
      Devices to skip; wins over includeDevices.</li>
    <li><a id="HA2FHEM_BRIDGE-attr-includeClasses">includeClasses</a><br>
      Comma/space separated components (e.g. <code>vacuum cover</code>).
      Empty = all. sensor/binary_sensor always follow their device.</li>
    <li><a id="HA2FHEM_BRIDGE-attr-IODev">IODev</a><br>
      The MQTT2_CLIENT to use. Automatic if there is only one defined;
      required otherwise.</li>
    <li><a id="HA2FHEM_BRIDGE-attr-disable">disable</a><br>
      <code>0</code>/<code>1</code>, standard FHEM disable.</li>
  </ul>
</ul>

=end html

=cut
