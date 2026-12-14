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


PRELUDE = """
PEER_CHANNEL_BASE = "nearbyspy"
function UnitFactionGroup() return FACTION end
-- os.date подменяем целиком: в тесте нужна заданная дата
os = { date = function(fmt) return DAY end }
"""


def build(day="20261214", faction="Alliance"):
    lua = LuaRuntime(unpack_returned_tuples=True)
    chunk = (
        'DAY = "%s"\nFACTION = "%s"\n' % (day, faction)
        + PRELUDE
        + name_block()
        + "\nreturn { name = PeerChannelName(), legacy = PeerChannelLegacy(),\n"
        + "  b36 = PeerB36(20261214), b36zero = PeerB36(0), b36edge = PeerB36(35) }\n"
    )
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("name", "legacy", "b36", "b36zero", "b36edge")}


class ChannelNameRotationTest(unittest.TestCase):
    def test_base36_is_correct(self):
        out = build()
        self.assertEqual(out["b36"], "c29ni", "неверный base36 для даты: %s" % out["b36"])
        self.assertEqual(out["b36zero"], "0", "ноль должен давать '0': %s" % out["b36zero"])
        self.assertEqual(out["b36edge"], "z", "35 должен давать 'z': %s" % out["b36edge"])

    def test_name_contains_day_hash_and_faction(self):
        out = build()
        self.assertEqual(out["name"], "nspyc29nia",
                         "имя канала не совпало с ожидаемым: %s" % out["name"])

    def test_next_day_gives_new_channel(self):
        a = build(day="20261214")["name"]
        b = build(day="20261215")["name"]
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
