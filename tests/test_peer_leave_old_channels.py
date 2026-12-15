"""При входе аддон явно выходит из ПРЕЖНИХ каналов обмена.

Канал на сутки: вчерашний `nspy<base36>` и старый `nearbyspya` никто не
покидает — аддон остаётся их членом до перезахода в игру, и список каналов
растёт. Владелец (14.12.2026): «выходить явно из nearbyspya и всех возможных
каналов с датами nspy----».

Тест держит: выход из старого и вчерашних, НЕвыход из сегодняшнего, чужие
каналы (Общий, Оборона) не трогаются, отсутствие API не роняет вызов.
"""
import re
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

SOURCE = (Path(__file__).resolve().parents[1] / "NearbySpy.lua").read_text(encoding="utf-8")


def leave_block() -> str:
    start = SOURCE.index("function PeerLeaveOldChannels()")
    end = SOURCE.index("function PeerChannelLegacy()", start)
    return SOURCE[start:end]


def run(channels, today="nspy222a", legacy="nearbyspya", has_api=True, day_code="2"):
    """day_code — base36 сегодняшних суток (от него считается ядро имени)."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    ch_lua = ",".join('"%s"' % c for c in channels)
    prelude = """
    peerStats = {}
    CHANNELS = { %s }
    TODAY = "%s"
    LEGACY = "%s"
    DAY_CODE = "%s"
    function PeerChannelName() return TODAY end
    function PeerChannelLegacy() return LEGACY end
    function PeerB36() return DAY_CODE end
    function PeerDayKey() return 1 end
    LEFT = {}
    CALLS = {}
    function LeaveChannelByName(n) CALLS[#CALLS + 1] = n end
    -- как живой клиент: по индексу возвращает ДВА значения (id, имя)
    function GetChannelName(i)
        local nm = CHANNELS[i]
        if nm then return i, nm end
        return nil
    end
    """ % (ch_lua, today, legacy, day_code)
    if not has_api:
        prelude = re.sub(r"\n    function GetChannelName\(i\).*?\n    end", "", prelude, flags=re.S)
    chunk = (
        prelude
        + leave_block()
        + "\nlocal left = PeerLeaveOldChannels()\n"
        + "return { left = table.concat(CALLS, ','), n = tostring(#CALLS) }\n"
    )
    res = lua.execute(chunk)
    return res["left"] if res["left"] else "", int(res["n"])


class LeaveOldChannelsTest(unittest.TestCase):
    def test_leaves_legacy_and_yesterdays_but_not_today(self):
        # nspyg1uh — сегодняшний канал Орды: сегодняшний по дню, остаётся
        left, n = run(["1. Общий", "nearbyspya", "nspyg1ta", "nspyg1ua", "nspyg1uh", "nspyg1th"],
                      today="nspyg1ua", day_code="g1u")
        got = sorted(left.split(",")) if left else []
        self.assertEqual(got, ["nearbyspya", "nspyg1ta", "nspyg1th"],
                         "покинуты не те каналы: %s" % got)
        self.assertEqual(n, 3, "счётчик покинутых: %s" % n)

    def test_today_channel_survives_when_faction_is_unknown(self):
        """Если UnitFactionGroup не отдал фракцию, today = "nspy1" без суффикса,
        а канал называется "nspy1h" — выходить из него нельзя."""
        left, n = run(["nspyg1uh", "nspyg1ta"], today="nspyg1u", day_code="g1u")
        got = sorted(left.split(",")) if left else []
        self.assertEqual(got, ["nspyg1ta"],
                         "сегодняшний канал покинут при пустом суффиксе фракции: %s" % got)

    def test_hand_made_nspya_channel_is_not_ours(self):
        """Владелец создал себе канал "nspya" вручную (15.12.2026) — его
        покидать нельзя: формат дня = nspy + base36(номер суток) + a/h."""
        left, n = run(["nspya", "nspyg1ua", "nspyg1ta"], today="nspyg1ua", day_code="g1u")
        got = sorted(left.split(",")) if left else []
        self.assertEqual("nspya" in got, False, "ручной канал покинут: %s" % got)

    def test_index_lookup_uses_the_name_second_value(self):
        """GetChannelName(i) отдаёт (id, имя) — раньше бралось первое (число).

        Живой SV 15.12.2026 после релиза 1.7.7: в списке остались nspy176a и
        nspy177a, chanLeft пуст — перебор не выходил ни из одного канала.
        """
        left, n = run(["nearbyspya", "nspyg1ua"], today="nspyg1ua", day_code="g1u")
        got = sorted(left.split(",")) if left else []
        self.assertEqual(got, ["nearbyspya"],
                         "выход из старого канала не сработал: %s" % got)

    def test_version_named_old_channel_is_left(self):
        """Смена версии: nspy176a покидается, nspy177a остаётся."""
        src = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
        text = src.read_text(encoding="utf-8")
        our = text[text.index("function NspIsOurChannel(nm)"):text.index("local chatFrame = CreateFrame")]
        prelude = """
peerStats = {}
CHANNELS = { "nspy176a", "nspy177a" }
TODAY = "nspy177a"
LEGACY = "nearbyspya"
DAY_CODE = "g1u"
PEER_CHANNEL_LEGACY = { 'nearbyspydata' }
PEER_CHANNEL_BASE = 'nearbyspy'
function PeerChannelName() return TODAY end
function PeerChannelLegacy() return LEGACY end
function PeerB36() return DAY_CODE end
function PeerDayKey() return 1 end
CALLS = {}
function LeaveChannelByName(n) CALLS[#CALLS + 1] = n end
function GetChannelName(i)
    if type(i) == "number" then
        local nm = CHANNELS[i]
        if nm then return i, nm end
        return nil
    end
    for idx, nm in ipairs(CHANNELS) do
        if nm == i then return idx, nm end
    end
    return nil
end
"""
        lua = LuaRuntime(unpack_returned_tuples=True)
        chunk = (
            prelude + our + leave_block()
            + "\nPeerLeaveOldChannels()\n"
            + "return table.concat(CALLS, ',')\n"
        )
        got = str(lua.execute(chunk))
        self.assertIn("nspy176a", got, "старый канал по версии не покинут: %s" % got)
        self.assertNotIn("nspy177a", got, "покинут текущий канал: %s" % got)

    def test_foreign_channels_are_untouched(self):
        left, n = run(["1. Общий", "2. ОборонаЛокальный", "nspy222a"])
        self.assertEqual(left, "", "тронуты чужие каналы: %s" % left)
        self.assertEqual(n, 0)

    def test_no_api_is_safe(self):
        left, n = run(["nearbyspya"], has_api=False)
        self.assertEqual(left, "", "без GetChannelName что-то покинуто: %s" % left)
        self.assertEqual(n, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
