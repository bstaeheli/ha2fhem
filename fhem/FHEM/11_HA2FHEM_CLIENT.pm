###############################################################################
# ha2fhem — thin stub, all logic in FHEM::HA2FHEM::Client
# https://codeberg.org/bstaeheli/ha2fhem — GPL-2.0
###############################################################################
package main;

use strict;
use warnings;

use FHEM::HA2FHEM::Client;

sub HA2FHEM_CLIENT_Initialize { goto &FHEM::HA2FHEM::Client::Initialize }

1;

=pod

=item summary    one Home Assistant device, created by HA2FHEM_BRIDGE
=item summary_DE ein Home-Assistant-Geraet, erzeugt durch HA2FHEM_BRIDGE

=begin html

<a id="HA2FHEM_CLIENT"></a>
<h3>HA2FHEM_CLIENT</h3>
<ul>
  Represents one Home Assistant device. Created automatically by
  <a href="#HA2FHEM_BRIDGE">HA2FHEM_BRIDGE</a> from ha2fhem MQTT discovery;
  all entities of the HA device appear as readings.
  <br><br>

  <a id="HA2FHEM_CLIENT-define"></a>
  <b>Define</b>
  <ul>
    <code>define &lt;name&gt; HA2FHEM_CLIENT &lt;ha_device_id&gt;</code><br>
    Normally done by the bridge, not by hand.
  </ul><br>

  <a id="HA2FHEM_CLIENT-set"></a>
  <b>Set</b>
  <ul>
    Available setters depend on the device's component (vacuum/cover/switch/
    light) and, once known, on the HA side's <code>supported_features</code>
    — right after startup, before the first discovery config is seen, all
    setters for the component are shown rather than none.
    <ul>
      <li><a id="HA2FHEM_CLIENT-set-start">start</a>,
          <a id="HA2FHEM_CLIENT-set-stop">stop</a>,
          <a id="HA2FHEM_CLIENT-set-pause">pause</a>,
          <a id="HA2FHEM_CLIENT-set-return_to_base">return_to_base</a>,
          <a id="HA2FHEM_CLIENT-set-dock">dock</a>,
          <a id="HA2FHEM_CLIENT-set-locate">locate</a>,
          <a id="HA2FHEM_CLIENT-set-clean_spot">clean_spot</a>,
          <a id="HA2FHEM_CLIENT-set-fan_speed">fan_speed &lt;value&gt;</a>,
          <a id="HA2FHEM_CLIENT-set-send_command">send_command &lt;cmd&gt;</a>
          — vacuum.</li>
      <li><a id="HA2FHEM_CLIENT-set-open">open</a>,
          <a id="HA2FHEM_CLIENT-set-close">close</a>,
          cover's own <code>stop</code>,
          <a id="HA2FHEM_CLIENT-set-pct">pct &lt;0-100&gt;</a>
          — cover.</li>
      <li><a id="HA2FHEM_CLIENT-set-on">on</a>/<a id="HA2FHEM_CLIENT-set-off">off</a>
          — switch and light (light's brightness is mirrored read-only,
          not yet settable).</li>
    </ul>
  </ul><br>

  <a id="HA2FHEM_CLIENT-attr"></a>
  <b>Attributes</b>
  <ul>
    <li><a id="HA2FHEM_CLIENT-attr-disable">disable</a><br>
      <code>0</code>/<code>1</code>, standard FHEM disable.</li>
  </ul>
</ul>

=end html

=cut
