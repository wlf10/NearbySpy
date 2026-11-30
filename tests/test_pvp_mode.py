"""Тип PvP: разбор правил из имени мира и догадка по флагу игрока (30.11.2026).

Почему не «просто спросить клиент»: в дампе API клиента (272 пространства,
4950 функций, снят зондом 25.11) НЕТ ни одной функции, отдающей тип реалма.
`GetRealmName`, `GetNormalizedRealmName`, `GetPlayerInfoByGUID` и
`C_AutoComplete.GetAutoCompleteRealms` в билде 1.60.1.71139 возвращают пустоту.
Есть только признаки:

    C_PvP.GetZonePVPInfo()      тип PvP ЗОНЫ, а не мира
    C_PvP.IsPVPMap()            карта помечена как PvP
    C_PvP.IsWarMode*            в classic — заглушки
    флаг PvP игрока             на PvP-мире держится включённым сам

Отсюда два независимых источника, и тесты стерегут оба:
  * тип правил ВЫБРАННОГО мира — из имени (`... PvE` / `... PvP`), это факт;
  * режим ПО ФЛАГУ — догадка, и она обязана молчать там, где признак не
    работает (инстанс, санктуарий, своя столица).
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"


def cut(start: str, end: str) -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index(start):src.index(end)]


RULES_BLOCK = lambda: cut("function NspRealmRules(name)", "\n-- NspSetRealm(db, name)")
GUESS_BLOCK = lambda: cut("function NspPvpModeGuess()", "\n-- Автоопределение: перебираем ВСЕ")


class RulesParsingTests(unittest.TestCase):
    """Тип правил берётся из имени мира — единственное поле, где он есть."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(RULES_BLOCK())
        self.rules = self.lua.globals()["NspRealmRules"]

    def check(self, name, expected):
        got = self.rules(name)
        self.assertEqual(expected, None if got is None else str(got),
                         "неверный тип правил для %r" % name)

    def test_pve_world(self):
        self.check("CAMWOW EU5 Realm 1 PvE", "PvE")

    def test_pvp_world(self):
        self.check("CAMWOW EU4 Realm 6 PvP", "PvP")

    def test_rp_pvp_world(self):
        # "RP PvP" обязан не превратиться в "PvP": это другой тип мира.
        self.check("CAMWOW EU5 Realm 9 RP PvP", "RP PvP")

    def test_lowercase_still_parsed(self):
        self.check("camwow eu5 realm 1 pve", "PvE")

    def test_unknown_name_gives_nothing(self):
        # Не выдумываем: имя без суффикса правил — это nil, а не "PvE" по умолчанию.
        self.check("Some Other Realm", None)

    def test_empty_and_non_string_give_nothing(self):
        self.assertIsNone(self.rules(""))
        self.assertIsNone(self.rules(self.lua.table_from({})))
        self.assertIsNone(self.rules(None))


class PvpFlagGuessTests(unittest.TestCase):
    """Догадка по флагу PvP: молчит там, где признак не работает."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute("""
ZONE = "contested"
INSTANCE_TYPE = "none"
PVP_FLAG = false
HAVE_UNITISPVP = true
C_PvP = {
    GetZonePVPInfo = function() return ZONE, false, nil end,
}
function GetInstanceInfo() return "World", INSTANCE_TYPE, 0 end
        """)
        if True:
            self.lua.execute("function UnitIsPVP(unit) return PVP_FLAG end")
        self.lua.execute(GUESS_BLOCK())
        self.guess = self.lua.globals()["NspPvpModeGuess"]

    def mode(self):
        got = self.guess()
        return None if got is None else str(got)

    def test_flag_on_outside_town_means_pvp_world(self):
        self.lua.execute("PVP_FLAG = true")
        self.assertEqual("pvp", self.mode())

    def test_flag_off_outside_town_means_pve_world(self):
        self.lua.execute("PVP_FLAG = false")
        self.assertEqual("pve", self.mode())

    def test_sanctuary_says_nothing(self):
        # В санктуарии флаг гасится на ЛЮБОМ мире: признак не значит ничего.
        self.lua.execute('ZONE = "sanctuary" PVP_FLAG = false')
        self.assertIsNone(self.mode())

    def test_own_capital_says_nothing(self):
        self.lua.execute('ZONE = "friendly" PVP_FLAG = true')
        self.assertIsNone(self.mode())

    def test_inside_instance_says_nothing(self):
        self.lua.execute('INSTANCE_TYPE = "party" PVP_FLAG = true')
        self.assertIsNone(self.mode())

    def test_no_flag_api_says_nothing(self):
        # Без UnitIsPVP и GetPVPDesired определять нечем — nil, а не выдумка.
        self.lua2 = LuaRuntime(unpack_returned_tuples=True)
        self.lua2.execute("""
ZONE = "contested"
C_PvP = { GetZonePVPInfo = function() return ZONE, false, nil end }
function GetInstanceInfo() return "World", "none", 0 end
        """)
        self.lua2.execute(GUESS_BLOCK())
        self.assertIsNone(self.lua2.globals()["NspPvpModeGuess"]())

    def test_falls_back_to_getpvpdesired(self):
        # В 1.60 UnitIsPVP может отсутствовать — тогда работает GetPVPDesired.
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("""
ZONE = "contested"
DESIRED = true
C_PvP = { GetZonePVPInfo = function() return ZONE, false, nil end }
function GetInstanceInfo() return "World", "none", 0 end
function GetPVPDesired() return DESIRED end
        """)
        lua.execute(GUESS_BLOCK())
        self.assertEqual("pvp", str(lua.globals()["NspPvpModeGuess"]()))


class ProbeListTests(unittest.TestCase):
    """Зонд обязан покрывать все известные кандидаты, а не один GetRealmName."""

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")
        self.block = cut("function NspRealmProbe()", "\n-- PvE/PvP мира по признакам")

    def test_probe_covers_realm_sources(self):
        for name in ("GetRealmName", "GetNormalizedRealmName", "GetPlayerInfoByGUID",
                     "C_AutoComplete.GetAutoCompleteRealms"):
            self.assertIn('add("%s"' % name, self.block,
                          "зонд не проверяет %s — а это один из четырёх путей к имени мира"
                          % name)

    def test_probe_covers_pvp_zone_type(self):
        self.assertIn('add("C_PvP.GetZonePVPInfo"', self.block)
        self.assertIn('add("C_PvP.IsPVPMap"', self.block)

    def test_probe_checks_that_a_global_exists_before_calling(self):
        # Иначе в билде без UnitIsPVP зонд печатает "attempt to call a nil value"
        # вместо ответа — и вопрос «есть ли функция» остаётся без ответа.
        self.assertIn('local fn = rawget(_G, name)', self.block)
        self.assertIn('if type(fn) ~= "function" then return "no api" end', self.block)

    def test_empty_table_is_reported_as_empty(self):
        # C_AutoComplete.GetAutoCompleteRealms вернул {} и это важный факт, а не
        # «пустая строка»: пустой список означает, что миров клиент не отдаёт.
        self.assertIn('or "{}"', self.block)


if __name__ == "__main__":
    unittest.main()
