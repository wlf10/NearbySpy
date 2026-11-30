"""Автоопределение мира: перебор всех путей и отсев мусора (30.11.2026).

Задача владельца: «надо только авто определение». Клиент в Forever не отдаёт
имя мира штатно, поэтому определение перебирает несколько источников и
принимает значение ТОЛЬКО если оно совпало с именем мира из снимка сайта.

Тесты стерегут три вещи:
  * каждый источник действительно проверяется (подмена одного другим ломает);
  * мусор (пустая строка, огрызок, чужой кластер) НЕ принимается;
  * гильдейский ростер принимается только единогласный — иначе это догадка.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"

AUTO_BLOCK = None


def auto_block() -> str:
    global AUTO_BLOCK
    if AUTO_BLOCK is None:
        src = SOURCE.read_text(encoding="utf-8")
        AUTO_BLOCK = src[src.index("function NspAutoRealm()"):src.index("\nfunction NspRealmRules(name)")]
    return AUTO_BLOCK


KNOWN = ["CAMWOW EU5 Realm 1 PvE", "CAMWOW EU4 Realm 6 PvP", "CAMWOW EU5 Realm 9 RP PvP"]


class AutoRealmTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        g = self.lua.globals()

        # Минимум клиента: всё, что трогает перебор.
        self.lua.execute("""
            REALM_GET = ""           -- что вернёт GetRealmName
            NORMALIZED = ""          -- GetNormalizedRealmName
            GUID_REALM = ""          -- 7-й возврат GetPlayerInfoByGUID
            HAS_BN = false
            BN_REALM = ""
            HAS_BN_GAME = false
            BN_GAME_REALM = ""
            HAS_GUILD_INFO = false
            GUILD_INFO_REALM = ""
            ROSTER = {}              -- список миров ростера
            IN_GUILD = true

            function UnitGUID() return "Player-1-00000001" end
            function GetRealmName() return REALM_GET end
            function GetNormalizedRealmName() return NORMALIZED end
            function GetPlayerInfoByGUID()
                return "Wolfy", "WARRIOR", "Human", 2, nil, "Alliance", GUID_REALM
            end
            function IsInGuild() return IN_GUILD end
            function GetNumGuildMembers() return #ROSTER end
            function GetGuildRosterInfo(i) return "name" .. i, "rank", 1, 60, "WARRIOR",
                "Zone", "", "", true, 0, "WARRIOR", 0, 0, false, ROSTER[i] end
            function GetGuildInfo() return "Guild", "Rank", 0, GUILD_INFO_REALM end
        """)

        # C_BattleNet создаём только когда тест этого хочет: код обязан
        # проверять существование, а не падать.
        self.lua.execute("""
            function SETUP_BN()
                C_BattleNet = {}
                C_BattleNet.GetAccountInfoByGUID = function()
                    if not HAS_BN then return nil end
                    return { battleTag = "Wolfy#1",
                             gameAccountInfo = { normalizedRealmName = BN_REALM } }
                end
                C_BattleNet.GetGameAccountInfoByGUID = function()
                    if not HAS_BN_GAME then return nil end
                    return { normalizedRealmName = BN_GAME_REALM }
                end
            end
        """)
        self.lua.execute(auto_block())
        g["NspKnownRealms"] = lambda: self.lua.table_from(KNOWN)
        self.auto = g["NspAutoRealm"]

    def setv(self, name, value):
        self.lua.globals()[name] = value

    def test_first_source_wins(self):
        self.setv("REALM_GET", KNOWN[0])
        self.assertEqual(KNOWN[0], str(self.auto()))

    def test_normalized_realm_used_when_plain_is_empty(self):
        self.setv("NORMALIZED", KNOWN[1])
        self.assertEqual(KNOWN[1], str(self.auto()))

    def test_guid_realm_used(self):
        self.setv("GUID_REALM", KNOWN[2])
        self.assertEqual(KNOWN[2], str(self.auto()))

    def test_battlenet_account_realm_used(self):
        self.lua.execute("SETUP_BN()")
        self.setv("HAS_BN", True)
        self.setv("BN_REALM", KNOWN[1])
        self.assertEqual(KNOWN[1], str(self.auto()))

    def test_battlenet_game_account_realm_used(self):
        self.lua.execute("SETUP_BN()")
        self.setv("HAS_BN_GAME", True)
        self.setv("BN_GAME_REALM", KNOWN[0])
        self.assertEqual(KNOWN[0], str(self.auto()))

    def test_guild_info_realm_used(self):
        self.setv("GUILD_INFO_REALM", KNOWN[2])
        self.assertEqual(KNOWN[2], str(self.auto()))

    def test_unanimous_roster_is_accepted(self):
        self.setv("ROSTER", self.lua.table_from([KNOWN[0], KNOWN[0], KNOWN[0]]))
        self.assertEqual(KNOWN[0], str(self.auto()))

    def test_split_roster_is_rejected(self):
        # Кросс-реалмовая гильдия: два мира — значит про СВОЙ мир это не говорит.
        self.setv("ROSTER", self.lua.table_from([KNOWN[0], KNOWN[1]]))
        self.assertIsNone(self.auto())

    def test_garbage_is_never_accepted(self):
        # Ни один источник не даёт имени из списка — ответа нет, а не догадка.
        self.setv("REALM_GET", "Realm 1")
        self.setv("NORMALIZED", "?")
        self.setv("GUID_REALM", "CAMWOW EU4 Realm 6 PVP")  # регистр другой
        self.setv("ROSTER", self.lua.table_from(["", "?"]))
        self.assertIsNone(self.auto())

    def test_not_in_guild_does_not_crash(self):
        self.setv("IN_GUILD", False)
        self.setv("ROSTER", self.lua.table_from([KNOWN[0]]))
        self.assertIsNone(self.auto())

    def test_empty_known_list_gives_nothing(self):
        self.lua.globals()["NspKnownRealms"] = lambda: self.lua.table_from([])
        self.setv("REALM_GET", KNOWN[0])
        self.assertIsNone(self.auto())

    def test_missing_battlenet_is_survivable(self):
        # C_BattleNet в этом билде может отсутствовать целиком.
        self.lua.execute("C_BattleNet = nil")
        self.setv("NORMALIZED", KNOWN[1])
        self.assertEqual(KNOWN[1], str(self.auto()))


if __name__ == "__main__":
    unittest.main()
