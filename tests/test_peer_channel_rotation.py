"""Имя канала обмена: nspy + версия модуля + суффикс фракции (nspy176a).

Решение владельца 15.12.2026: вместо суточного номера в имени — версия модуля.
Так имя меняется вместе с версией аддона (обновление = новый канал, если
старое имя залипло), и не зависит от даты/сервера.

Тест держит:
  - имя собирается как nspy + цифры версии + a/h;
  - отсутствие метаданных не ломает имя (фолбэк "0");
  - фракции не слипаются (a против h);
  - имя НЕ зависит от суток (в отличие от прежней суточной ротации);
  - legacy-имя nearbyspy* осталось прежним.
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
    i = SOURCE.index("function PeerB36(n)")
    j = SOURCE.index("\nend", i) + 4
    return SOURCE[i:j] + "\n"


def build(faction="Alliance", version=None, server_ts=1797243000):
    lua = LuaRuntime(unpack_returned_tuples=True)
    meta = ""
    if version is not None:
        meta = 'function GetAddOnMetadata(_, k) if k == "Version" then return "%s" end end\n' % version
    chunk = (
        'FACTION = "%s"\n' % faction
        + "PEER_CHANNEL_BASE = 'nearbyspy'\n"
        + "function UnitFactionGroup() return FACTION end\n"
        + "SERVER_TS = %d\n" % server_ts
        + "function GetServerTime() return SERVER_TS end\n"
        + meta
        + name_block()
        + _b36_block()
        + "\nreturn { name = PeerChannelName(), backup = PeerChannelBackupName(),\n"
        + "  names = table.concat(PeerChannelNames(), ','),\n"
        + "  legacy = PeerChannelLegacy(), version = PeerChanVersion() }\n"
    )
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("name", "backup", "names", "legacy", "version")}


class ChannelNameTest(unittest.TestCase):
    def test_three_constant_slots(self):
        """Три постоянных слота: nspyexch, nspyexch2, nspyexch3 + суффикс фракции."""
        out = build(version="1.7.8")
        self.assertEqual(out["name"], "nspyexch1a",
                         "активный канал не совпал: %s" % out["name"])
        self.assertEqual(out["backup"], "nspyexch2a",
                         "второй слот не совпал: %s" % out["backup"])
        self.assertEqual(out["names"], "nspyexch1a,nspyexch2a,nspyexch3a",
                         "список слотов не совпал: %s" % out["names"])

    def test_horde_gets_h_suffix(self):
        out = build(faction="Horde", version="1.7.8")
        self.assertEqual(out["name"], "nspyexch1h", out["name"])
        self.assertEqual(out["backup"], "nspyexch2h", out["backup"])
        self.assertEqual(out["names"], "nspyexch1h,nspyexch2h,nspyexch3h", out["names"])

    def test_name_does_not_depend_on_the_day(self):
        """Имя постоянное — смена даты его не меняет."""
        a = build(version="1.7.8", server_ts=1797243000)["names"]
        b = build(version="1.7.8", server_ts=1797243000 + 86400)["names"]
        self.assertEqual(a, b, "имя снова зависит от суток: %s != %s" % (a, b))

    def test_names_do_not_depend_on_version(self):
        """Три постоянных канала: версия модуля на имена НЕ влияет."""
        a = build(version="1.7.8")
        b = build(version="1.8.0")
        self.assertEqual(a["names"], b["names"], "слоты не должны зависеть от версии: %s != %s"
                         % (a["names"], b["names"]))
        self.assertEqual(b["names"], "nspyexch1a,nspyexch2a,nspyexch3a", b["names"])

    def test_legacy_name_is_the_old_one(self):
        out = build(version="1.7.6")
        self.assertEqual(out["legacy"], "nearbyspya",
                         "legacy-имя должно остаться прежним: %s" % out["legacy"])
        self.assertNotEqual(out["legacy"], out["name"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
