"""Overlapping republish requests must not corrupt discovery or subscriptions.

Drives the real async_setup_entry / async_unload_entry with stubbed
`homeassistant` modules (not installed here). The stubbed publish yields to
the event loop like HA's does, which is what lets requests overlap.
"""

import asyncio
import importlib.util
import sys
import types
from pathlib import Path
from unittest.mock import MagicMock

import pytest

_INTEGRATION = Path(__file__).resolve().parents[2] / "custom_components" / "ha2fhem"
_PACKAGE = "ha2fhem_republish_test"
_HA_MODULES = (
    "homeassistant",
    "homeassistant.components",
    "homeassistant.config_entries",
    "homeassistant.const",
    "homeassistant.core",
    "homeassistant.helpers",
    "homeassistant.helpers.device_registry",
    "homeassistant.helpers.entity_registry",
    "homeassistant.helpers.event",
)
_ENTITY_COUNT = 10


class _Harness:
    """The integration plus a fake HA that records publishes and subscriptions."""

    def __init__(self, monkeypatch) -> None:
        for name in _HA_MODULES:
            monkeypatch.setitem(sys.modules, name, MagicMock())
        sys.modules["homeassistant.core"].callback = lambda func: func

        spec = importlib.util.spec_from_file_location(
            _PACKAGE, _INTEGRATION / "__init__.py", submodule_search_locations=[str(_INTEGRATION)]
        )
        self.module = importlib.util.module_from_spec(spec)
        monkeypatch.setitem(sys.modules, _PACKAGE, self.module)
        spec.loader.exec_module(self.module)
        publisher = sys.modules[f"{_PACKAGE}.publisher"]

        self.published: list[tuple[str, str]] = []
        self.active_subscriptions: list[str] = []
        self.mqtt_callbacks: dict[str, object] = {}
        self.started_listeners: list = []
        self.entities = {
            i: types.SimpleNamespace(
                domain="switch",
                platform="demo",
                device_id=f"dev{i}",
                entity_id=f"switch.s{i}",
                translation_key=None,
                device_class=None,
                original_device_class=None,
                name=None,
                original_name="s",
            )
            for i in range(_ENTITY_COUNT)
        }

        async def _publish(_hass, topic, payload, qos=0, retain=False):
            await asyncio.sleep(0)
            self.published.append((topic, payload))

        async def _subscribe(_hass, topic, handler, qos=0):
            self.mqtt_callbacks[topic] = handler
            return lambda: self.mqtt_callbacks.pop(topic)

        async def _wait_for_client(_hass):
            return True

        def _track_state(_hass, entity_ids, _handler):
            self.active_subscriptions.extend(entity_ids)
            return lambda: [self.active_subscriptions.remove(e) for e in entity_ids]

        for mqtt in (self.module.mqtt, publisher.mqtt):
            monkeypatch.setattr(mqtt, "async_publish", _publish)
            monkeypatch.setattr(mqtt, "async_subscribe", _subscribe)
            monkeypatch.setattr(mqtt, "async_wait_for_mqtt_client", _wait_for_client)
        monkeypatch.setattr(publisher, "async_track_state_change_event", _track_state)
        publisher.er.async_get = lambda _hass: types.SimpleNamespace(entities=self.entities)
        publisher.dr.async_get = lambda _hass: types.SimpleNamespace(
            async_get=lambda device_id: types.SimpleNamespace(name_by_user=None, name=device_id)
        )

        self.hass = MagicMock()
        self.hass.data = {}
        self.hass.state = self.module.CoreState.running
        self.hass.states.get = lambda _entity_id: None
        self.hass.bus.async_listen_once = lambda _event, func: self.started_listeners.append(func)
        self.entry = MagicMock(entry_id="entry", options={}, data={})

    async def setup(self) -> None:
        await self.module.async_setup_entry(self.hass, self.entry)

    async def unload(self) -> None:
        await self.module.async_unload_entry(self.hass, self.entry)

    def ha_online(self) -> asyncio.Task:
        """Deliver a `homeassistant/status` birth message, as its own task like HA does."""
        handler = self.mqtt_callbacks["homeassistant/status"]
        return asyncio.create_task(handler(types.SimpleNamespace(payload="online")))

    async def published_at_least(self, count: int) -> None:
        while len(self.published) < count:
            await asyncio.sleep(0)

    def discovery_deletes(self) -> list[str]:
        return [topic for topic, payload in self.published if payload == ""]


@pytest.fixture
def ha(monkeypatch):
    harness = _Harness(monkeypatch)
    yield harness
    for name in [n for n in sys.modules if n.startswith(f"{_PACKAGE}.")]:
        del sys.modules[name]


@pytest.mark.parametrize("overlap_after", [1, 7, 12, 19])
def test_overlapping_online_keeps_existing_entities(ha, overlap_after):
    """A second (and third) `online` mid-republish deletes nothing and subscribes once."""

    async def scenario():
        await ha.setup()
        ha.published.clear()
        first = ha.ha_online()
        await ha.published_at_least(overlap_after)
        assert not first.done()
        await asyncio.gather(first, ha.ha_online(), ha.ha_online())

    asyncio.run(scenario())

    assert ha.discovery_deletes() == []
    assert sorted(ha.active_subscriptions) == sorted(e.entity_id for e in ha.entities.values())


def test_unload_during_republish_stays_stopped(ha):
    """Neither the running nor a queued republish may outlive the unload."""

    async def scenario():
        await ha.setup()
        ha.published.clear()
        running = ha.ha_online()
        await ha.published_at_least(5)
        queued = ha.ha_online()
        await asyncio.sleep(0)  # let it reach the wait behind the running one
        late = ha.ha_online()  # task exists, but has not run yet when unload starts
        await ha.unload()
        published_at_unload = len(ha.published)
        await asyncio.gather(running, queued, late)
        assert ha.published[published_at_unload:] == []

    asyncio.run(scenario())

    assert ha.published[-1] == ("ha2fhem/status", "offline")
    assert ha.active_subscriptions == []
    assert ha.discovery_deletes() == []


def test_started_event_after_unload_does_not_publish(ha):
    """Entry unloaded while HA still boots: the STARTED listener must stay inert."""

    async def scenario():
        ha.hass.state = ha.module.CoreState.starting
        await ha.setup()
        await ha.unload()
        ha.published.clear()
        for listener in ha.started_listeners:
            await listener(None)

    asyncio.run(scenario())

    assert ha.started_listeners
    assert ha.published == []
    assert ha.active_subscriptions == []


def test_republish_still_deletes_removed_entity(ha):
    """Serializing must not cost us the real cleanup of a removed entity."""

    async def scenario():
        await ha.setup()
        ha.published.clear()
        del ha.entities[3]
        await asyncio.gather(ha.ha_online(), ha.ha_online())

    asyncio.run(scenario())

    assert ha.discovery_deletes() == ["ha2fhem/discovery/switch/dev3_switch/config"]
    assert "switch.s3" not in ha.active_subscriptions
