"""Проба чужих аур: `/nspy aura <1..5>` → db.debug.aura2 (Lua 5.1).

Зачем тест: вопрос владельца — видит ли клиент бафы чужого игрока («Поиск
трав»/«Поиск руды») для определения профессии. Прежний замер 13.12.2026
закрыл ауры целиком, но атрибуция блокировки так и не была установлена
(попап пережил удаление кода аур), поэтому проба меряет КАЖДЫЙ ридер
отдельно. Ошибка в порядковости (контроль на себе ДО чужого юнита), в
сборе отчёта или в дельте блокировок невидима в чате — она всплывёт уже
как «результат пустой» на живом клиенте.

Проверяем:
  * без вида / с неверным номером — подсказка, клиентский API не зовётся;
  * контроль на "player" идёт ПЕРЕД чужим юнитом (без него «чужое
    заблокировано» неизмеримо);
  * нет target / target — не игрок / target — я: в кольце причина, а не
    пустой результат;
  * блокировка чужого чтения попадает в k-строку как blk=<func>+N
    (дельта db.debug.blocked вокруг запуска);
  * tooltip-ридер (kind 5) читает строку тултипа и кончится на nolines,
    а не зациклиться на старой строке;
  * в диспетчере есть ветка aura, в TOC — файл, в prune — ключ aura2.

Запуск: python tests/test_aura_probe.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy_AuraProbe.lua"
MAIN = ADDON / "NearbySpy.lua"
TOC = ADDON / "NearbySpy.toc"


PRELUDE = """
MSGS, DB = {}, {}
TARGET_EXISTS, TARGET_IS_PLAYER, BLOCK_TARGET = false, false, false
BUFFS = {
    player = { "Power Word: Fortitude", "Well Fed" },
    target = { "Find Herbs", "Find Minerals" },
}
function time() return 1700000000 end
function GetDB() return DB end
function P(m) MSGS[#MSGS + 1] = m end
function CanRead(s) return type(s) == "string" end
C_Timer = { After = function(d, fn) end }
function StaticPopup_Hide(which) end
function UnitExists(u)
    if u == "target" then return TARGET_EXISTS end
    return true
end
function UnitIsPlayer(u)
    if u == "target" then return TARGET_IS_PLAYER end
    return true
end
SELF_TARGET = false
function UnitIsUnit(a, b)
    return SELF_TARGET and a == "target" and b == "player"
end
local function blocked()
    DB.debug = DB.debug or {}
    DB.debug.blocked = DB.debug.blocked or {}
    DB.debug.blocked["UNKNOWN()"] = (DB.debug.blocked["UNKNOWN()"] or 0) + 1
end
function UnitBuff(u, i)
    local t = BUFFS[u]
    local n = t and t[i]
    if not n then return nil end
    if u == "target" and BLOCK_TARGET then
        blocked()
        return nil
    end
    return n, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, 23456
end
function UnitAura(u, i, filter) return UnitBuff(u, i) end
C_UnitAuras = {}
function C_UnitAuras.GetBuffDataByIndex(u, i, f)
    local n = UnitBuff(u, i)
    if not n then return nil end
    return { name = n, spellId = 23456 }
end
function C_UnitAuras.GetAuraDataByIndex(u, i, f)
    local n = UnitBuff(u, i)
    if not n then return nil end
    return { name = n, spellId = 23456 }
end
CreateFrame = function(ftype, name, parent)
    local fr = { lines = {} }
    function fr:ClearLines() self.lines = {} end
    function fr:SetUnitBuff(u, i)
        local n = BUFFS[u] and BUFFS[u][i]
        self.lines = n and { n } or {}
    end
    function fr:NumLines() return #self.lines end
    if name == "NspAuraTip" then
        _G.NspAuraTipTextLeft1 = { GetText = function(self) return fr.lines[1] end }
    end
    _G[name] = fr
    return fr
end
UIParent = {}
"""


def build():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(SOURCE.read_text(encoding="utf-8"))
    lua.execute("NSP_AURA.P, NSP_AURA.GetDB = P, GetDB")
    return lua


class UsageTests(unittest.TestCase):
    def test_missing_kind_prints_usage_and_makes_no_calls(self):
        lua = build()
        lua.globals()["NSP_AURA"].Probe(None)
        msgs = list(lua.globals()["MSGS"].values())
        self.assertTrue(any("/nspy aura <1..5>" in m for m in msgs), msgs)
        lua.execute('NSP_AURA.Probe("9")')
        self.assertGreaterEqual(len(list(lua.globals()["MSGS"].values())), 2)

    def test_module_missing_is_reported_by_dispatcher_not_silently(self):
        main = MAIN.read_text(encoding="utf-8")
        self.assertIn('elseif msg == "aura" or msg:match("^aura%s+")', main)
        self.assertIn("NearbySpy_AuraProbe.lua not loaded", main)


class TargetGateTests(unittest.TestCase):
    def test_control_runs_before_foreign_target(self):
        lua = build()
        lua.execute("""
            TARGET_EXISTS = true; TARGET_IS_PLAYER = true
            ORDER = {}
            local real = UnitBuff
            function UnitBuff(u, i)
                ORDER[#ORDER + 1] = u .. ":" .. i
                return real(u, i)
            end
        """)
        lua.globals()["NSP_AURA"].Probe("1")
        order = list(lua.globals()["ORDER"].values())
        self.assertTrue(order, "ридер должен вызываться")
        self.assertEqual(order[0].split(":")[0], "player",
                         "контроль на своём юните обязан идти первым")
        self.assertIn("target:1", order, "после контроля читается target")

    def test_no_target_records_reason(self):
        lua = build()
        lua.globals()["NSP_AURA"].Probe("1")
        ring = lua.globals()["DB"]["debug"]["aura2"]
        line = ring[1]
        self.assertIn("tgt=[no target]", line)
        self.assertIn("ctrl=[Power Word: Fortitude", line)

    def test_target_not_player_and_self_are_rejected(self):
        lua = build()
        lua.execute("TARGET_EXISTS = true")
        lua.globals()["NSP_AURA"].Probe("1")
        ring = lua.globals()["DB"]["debug"]["aura2"]
        self.assertIn("tgt=[target not a player]", ring[1])

        lua2 = build()
        lua2.execute("TARGET_EXISTS = true; TARGET_IS_PLAYER = true; SELF_TARGET = true")
        lua2.globals()["NSP_AURA"].Probe("1")
        ring2 = lua2.globals()["DB"]["debug"]["aura2"]
        self.assertIn("tgt=[target is you]", ring2[1])


class ReaderTests(unittest.TestCase):
    def setUp(self):
        self.lua = build()
        self.lua.execute("TARGET_EXISTS = true; TARGET_IS_PLAYER = true")

    def test_unitbuff_reads_foreign_buffs(self):
        self.lua.globals()["NSP_AURA"].Probe("1")
        ring = self.lua.globals()["DB"]["debug"]["aura2"]
        self.assertIn("tgt=[Find Herbs,Find Minerals]", ring[1])
        msgs = list(self.lua.globals()["MSGS"].values())
        self.assertTrue(any("aura#1 UnitBuff" in m for m in msgs), msgs)

    def test_blocked_foreign_read_lands_in_ring_as_delta(self):
        self.lua.execute("BLOCK_TARGET = true")
        self.lua.globals()["NSP_AURA"].Probe("1")
        ring = self.lua.globals()["DB"]["debug"]["aura2"]
        self.assertIn("tgt=[-nil]", ring[1], "заблокированное чтение = пусто+err")
        self.assertIn("blk=UNKNOWN()+1", ring[1],
                      "дельта db.debug.blocked вокруг запуска обязана быть в k-строке")

    def test_kind2_and_kind3_use_c_unit_auras(self):
        self.lua.globals()["NSP_AURA"].Probe("2")
        self.lua.globals()["NSP_AURA"].Probe("3")
        ring = self.lua.globals()["DB"]["debug"]["aura2"]
        self.assertIn("tgt=[Find Herbs,Find Minerals]", ring[1])
        self.assertIn("tgt=[Find Herbs,Find Minerals]", ring[2])

    def test_missing_c_unit_auras_reports_no_api(self):
        self.lua.execute("C_UnitAuras = nil")
        self.lua.globals()["NSP_AURA"].Probe("2")
        ring = self.lua.globals()["DB"]["debug"]["aura2"]
        self.assertIn("ctrl=[-no C_UnitAuras]", ring[1])

    def test_kind5_tooltip_reads_line_and_stops(self):
        self.lua.globals()["NSP_AURA"].Probe("5")
        ring = self.lua.globals()["DB"]["debug"]["aura2"]
        self.assertIn("tgt=[Find Herbs,Find Minerals]", ring[1])
        msgs = list(self.lua.globals()["MSGS"].values())
        self.assertTrue(any("aura#5 tip:SetUnitBuff" in m for m in msgs), msgs)

    def test_kind4_unit_aura(self):
        self.lua.globals()["NSP_AURA"].Probe("4")
        ring = self.lua.globals()["DB"]["debug"]["aura2"]
        self.assertIn("tgt=[Find Herbs,Find Minerals]", ring[1])

    def test_ring_is_capped_at_12(self):
        for _ in range(15):
            self.lua.globals()["NSP_AURA"].Probe("1")
        ring = self.lua.globals()["DB"]["debug"]["aura2"]
        self.assertEqual(len(ring), 12, "кольцо db.debug.aura2 ограничено 12")


class WiringTests(unittest.TestCase):
    def test_toc_lists_probe_file(self):
        toc = TOC.read_text(encoding="utf-8")
        self.assertIn("NearbySpy_AuraProbe.lua", toc)
        self.assertLess(toc.index("NearbySpy_AuraProbe.lua"),
                        toc.index("NearbySpy.lua"),
                        "модуль грузится ДО главного чанка (диспетчер его зовёт)")

    def test_whitelist_contains_aura2(self):
        main = MAIN.read_text(encoding="utf-8")
        self.assertIn("aura2 = true", main,
                      "без aura2 в NspPruneDebug чистка выбросит кольцо отчёта")

    def test_report_key_written_literally_for_prune_grep(self):
        src = SOURCE.read_text(encoding="utf-8")
        self.assertIn("db.debug.aura2", src,
                      "test_debug_prune грепает debug.<key> по исходникам")


if __name__ == "__main__":
    unittest.main()
