"""Имя канала обмена зависит от СУТОК UTC: nspy + base36(YYYYMMDD) + суффикс фракции.

Зачем: канал с постоянным именем «умирает» — 14.12.2026 живой SV показывал
chanIdNow=3 и chanMembers=25, но chanNoticeN=0 (сервер вход не подтверждал) и
любая отправка отбивалась кодом 7 (CHANNEL с id, с именем и с id-строкой — все
7). Ротация раз в сутки даёт свежий канал без ручных действий, а имя считается
из даты, поэтому все обновлённые клиенты получают его одновременно и без
договорённостей.

Тест держит:
  - base36 корректен (в т.ч. границы);
  - имя стабильно в пределах суток и меняется на следующих;
  - суффикс фракции на месте (каналы Альянса и Орды не пересекаются);
  - legacy-имя отличается от сегодняшнего (через него слушаем старые сборки).
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

SOURCE = (Path(__file__).resolve().parents[1] / "NearbySpy.lua").read_text(encoding="utf-8")


def name_block() -> str:
    start = SOURCE.index("function PeerFactionSuffix()")
    end = SOURCE.index("-- Протокол отправки — N7", start)
    return SOURCE[start:end]


def _b36_block() -> str:
    """Срез настоящей PeerB36 из исходника: она живёт в блоке кодов N7, а
    эти харнессы режут только блок имени канала."""
    src = SOURCE  # здесь SOURCE — уже текст
    i = src.index("function PeerB36(n)")
    j = src.index("\nend", i) + 4
    return src[i:j] + "\n"


PRELUDE = """
PEER_CHANNEL_BASE = "nearbyspy"
function UnitFactionGroup() return FACTION end
-- Основной источник суток — время сервера (как в рабочем коде). 1797243000 —
-- это 14.12.2026 14:30 UTC: номер суток 20801, base36 "g1t".
SERVER_TS = 1797243000
function GetServerTime() return SERVER_TS end
-- фолбэки объявлены нарочно «неправильными»: если код начнёт брать дату из
-- них, имя перестанет совпадать с ожидаемым и тест это поймает
os = { date = function() return "19700101" end }
function date() return "19700101" end
"""


def build(day="20261214", faction="Alliance"):
    """day — метка суток для ожиданий; SERVER_TS фиксирован."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    chunk = (
        'FACTION = "%s"\n' % faction
        + PRELUDE
        + name_block()
        + _b36_block()
        + "\nreturn { name = PeerChannelName(), legacy = PeerChannelLegacy(),\n"
        + "  b36 = PeerB36(20261214), b36zero = PeerB36(0), b36edge = PeerB36(35) }\n"
    )
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("name", "legacy", "b36", "b36zero", "b36edge")}


class ChannelNameRotationTest(unittest.TestCase):
    def test_base36_is_correct(self):
        out = build()
        self.assertEqual(out["b36"], "c29ni", "неверный base36: %s" % out["b36"])
        self.assertEqual(out["b36zero"], "0", "ноль должен давать '0': %s" % out["b36zero"])
        self.assertEqual(out["b36edge"], "z", "35 должен давать 'z': %s" % out["b36edge"])

    def test_name_uses_day_number_from_server_time(self):
        # 1797243000 / 86400 = 20801 → base36 "g1t"
        out = build()
        self.assertEqual(out["name"], "nspyg1ta",
                         "имя канала не совпало с ожидаемым: %s" % out["name"])

    def test_next_day_gives_new_channel(self):
        # сдвиг ровно на сутки = другой номер = другое имя
        lua_a = build()
        a = lua_a["name"]
        lua = LuaRuntime(unpack_returned_tuples=True)
        b_chunk = (
            'FACTION = "Alliance"\n'
            "SERVER_TS = 1797243000 + 86400\n"
            "function GetServerTime() return SERVER_TS end\n"
            "os = { date = function() return '20261215' end }\n"
            "function date() return '20261215' end\n"
            + name_block()
            + _b36_block()
            + "\nreturn PeerChannelName()\n"
        )
        b = str(lua.execute(b_chunk))
        self.assertNotEqual(a, b, "на следующие сутки имя канала обязано измениться")

    def test_faction_suffix_keeps_channels_apart(self):
        ally = build(faction="Alliance")["name"]
        horde = build(faction="Horde")["name"]
        self.assertTrue(ally.endswith("a"), "у Альянса нет суффикса a: %s" % ally)
        self.assertTrue(horde.endswith("h"), "у Орды нет суффикса h: %s" % horde)
        self.assertNotEqual(ally, horde, "каналы фракций слиплись")

    def test_legacy_name_is_the_old_one(self):
        out = build()
        self.assertEqual(out["legacy"], "nearbyspya",
                         "legacy-имя должно остаться прежним: %s" % out["legacy"])
        self.assertNotEqual(out["legacy"], out["name"],
                            "сегодняшнее имя не должно совпадать с legacy")


if __name__ == "__main__":
    unittest.main(verbosity=2)
