"""Подсказка мира: читается из файла, сверяется со снимком, ставится в базу."""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "NearbySpy.lua"
HINT = ROOT / "NearbySpy_Data" / "NearbySpy_Realm.lua"
SNAPSHOT = ROOT / "NearbySpy_Data" / "NearbySpyData.lua"

REALM = "CAMWOW EU5 Realm 1 PvE"


def auto_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index("function NspAutoRealm()"):src.index("\nfunction NspRealmRules")]


class RealmHintTests(unittest.TestCase):
    """Клиент имя мира не отдаёт — значит оно приходит из файла (30.11.2026)."""

    def build(self, with_hint: bool, hint_realm: str | None = None):
        lua = LuaRuntime(unpack_returned_tuples=True)
        g = lua.globals()
        lua.execute("""
            function GetRealmName() return '' end
            function GetNormalizedRealmName() return '' end
            function SelectedRealmName() return '' end
            function GetPlayerInfoByGUID() return nil end
            function UnitGUID() return 'Player-6855-00AB48A0' end
            C_BattleNet = nil
        """)
        lua.execute(auto_block())
        # список миров — настоящий, из снимка сайта
        self._install_realms(lua)
        if with_hint:
            if hint_realm is None:
                lua.execute(HINT.read_text(encoding="utf-8"))
            else:
                g["NearbySpyRealmHint"] = lua.table_from({"realm": hint_realm})
        return lua, g["NspAutoRealm"]

    def _install_realms(self, lua):
        """Список миров — из настоящего снимка, в том же виде, что отдаёт NspKnownRealms."""
        import re
        names = sorted(set(re.findall(r'"(CAMWOW[^"]*)"',
                                      SNAPSHOT.read_text(encoding="utf-8"))))
        tbl = lua.table_from(names)
        lua.globals()["KEEP"] = tbl
        lua.execute("function NspKnownRealms() return KEEP end")

    def test_hint_file_is_shipped_and_valid(self):
        self.assertTrue(HINT.exists(), "файл подсказки должен лежать в аддоне данных")
        text = HINT.read_text(encoding="utf-8")
        self.assertIn("NearbySpyRealmHint", text)
        snap = SNAPSHOT.read_text(encoding="utf-8")
        self.assertIn(REALM, snap, "подсказка обязана быть миром из снимка")

    def test_hint_is_in_the_data_addon_toc(self):
        toc = (ROOT / "NearbySpy_Data" / "NearbySpy_Data.toc").read_text(encoding="utf-8")
        self.assertIn("NearbySpy_Realm.lua", toc,
                      "без строки в .toc файл не загрузится и мир не появится")

    def test_hint_is_used_when_client_is_silent(self):
        lua, auto = self.build(with_hint=True)
        self.assertEqual(REALM, str(auto()),
                         "при молчащем клиенте мир должен браться из подсказки")

    def test_no_hint_and_silent_client_gives_nothing(self):
        lua, auto = self.build(with_hint=False)
        self.assertIsNone(auto(), "без подсказки и без API мира нет — не выдумываем")

    def test_hint_outside_the_snapshot_is_rejected(self):
        # Опечатка или устаревшее имя не должно попасть в ключи записей.
        lua, auto = self.build(with_hint=True, hint_realm="CAMWOW EU9 Realm 99 PvE")
        self.assertIsNone(auto(), "имя вне снимка обязано отбрасываться")

    def test_client_value_wins_over_hint(self):
        # Если клиент когда-нибудь начнёт отдавать мир сам, он главнее подсказки.
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("""
            function SelectedRealmName() return 'CAMWOW EU5 Realm 9 RP PvP' end
            function GetRealmName() return '' end
            function GetNormalizedRealmName() return '' end
            function GetPlayerInfoByGUID() return nil end
            function UnitGUID() return 'Player-6855-00AB48A0' end
            C_BattleNet = nil
        """)
        lua.execute(auto_block())
        self._install_realms(lua)
        lua.execute("NearbySpyRealmHint = { realm = 'CAMWOW EU5 Realm 1 PvE' }")
        self.assertEqual("CAMWOW EU5 Realm 9 RP PvP", str(lua.globals()["NspAutoRealm"]()),
                         "живой ответ клиента важнее подсказки из файла")


if __name__ == "__main__":
    unittest.main()
