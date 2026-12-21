"""Проба API аукциона: `/nspy ahprobe` → db.debug.ahProbe (Lua 5.1).

Зачем тест: проба — единственный способ узнать, отдаёт ли ReplicateItems полный
дамп АХ на этой сборке. Её результат читается из SavedVariables, а не глазами,
поэтому ошибка в упаковке возвратов или в опросе невидима в чате — она всплывёт
уже как «дамп пустой» на сканере.

Проверяем:
  * inv-режим не вызывает клиентский API (инвентарь — только имена);
  * полная проба опрашивает GetNumReplicateItems и пишет рост/итог;
  * поля строк НАЧИНАЮТСЯ с первого возврата, а не с `true` от pcall
    (ловушка {pcall(fn, i)} — сдвиг всех возвратов на единицу);
  * ошибка ReplicateItems и отсутствие C_AuctionHouse попадают в отчёт,
    а не роняют команду.

Запуск: python tests/test_ah_probe.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy_AH.lua"


PRELUDE = """
QUEUE, CLOCK, CALLS = {}, 0, 0
MSGS = {}
DB = {}
NOW_T = 1700000000
function time() return NOW_T end
function GetDB() return DB end
function P(m) MSGS[#MSGS + 1] = m end
function GetTime() return CLOCK end
C_Timer = {}
function C_Timer.After(d, fn) QUEUE[#QUEUE + 1] = fn end
function Drive(maxSteps)
    local n = 0
    while #QUEUE > 0 and n < (maxSteps or 100) do
        local fn = table.remove(QUEUE, 1)
        CLOCK = CLOCK + 0.3
        fn()
        n = n + 1
    end
    return n
end
AuctionFrame = { shown = true }
function AuctionFrame:IsShown() return self.shown end
C_AuctionHouse = {}
function C_AuctionHouse.ReplicateItems() CALLS = CALLS + 1 end
function C_AuctionHouse.GetNumReplicateItems() return AH_N end
function C_AuctionHouse.IsThrottledMessageSystemReady() return true end
function C_AuctionHouse.GetReplicateItemInfo(i)
    return i * 100, "Owner" .. i, 3, 12345, nil, "x"
end
function C_AuctionHouse.GetReplicateItemLink(i) return "|Hitem:" .. i .. "|h" end
AH_N = 0
"""


def build():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(SOURCE.read_text(encoding="utf-8"))
    return lua


class ProbeInvTests(unittest.TestCase):
    def test_inv_mode_makes_no_client_calls(self):
        lua = build()
        lua.execute("NSP_AH.P, NSP_AH.GetDB = P, GetDB")
        lua.globals()["NSP_AH"].Probe("inv")
        g = lua.globals()
        self.assertEqual(g["CALLS"], 0, "inv-режим не должен вызывать клиентский API")
        rep = g["DB"]["debug"]["ahProbe"]
        self.assertIn("ReplicateItems", rep["inv"])
        self.assertIn("AuctionFrame: shown", rep["inv"])
        self.assertTrue(any("saved to db.debug.ahProbe" in m
                            for m in g["MSGS"].values()))

    def test_inventory_reports_missing_namespace(self):
        lua = build()
        lua.execute("C_AuctionHouse = nil")
        lua.execute("NSP_AH.P, NSP_AH.GetDB = P, GetDB")
        inv = lua.globals()["NSP_AH"].Inventory()
        self.assertIn("C_AuctionHouse: MISSING", inv)


class ProbeRunTests(unittest.TestCase):
    def run_probe(self, lua):
        lua.execute("NSP_AH.P, NSP_AH.GetDB = P, GetDB")
        lua.globals()["NSP_AH"].Probe(None)
        steps = lua.globals()["Drive"](50)
        return lua.globals()["DB"]["debug"]["ahProbe"], steps

    def test_polling_finishes_and_writes_report(self):
        lua = build()
        lua.execute("AH_N = 0")
        # Рост: 0, 5, 5, 5 — после двух равных ненулевых опросов проба кончается.
        # Мок считает сам: третий и четвёртый опрос отдают 5.
        lua.execute("""
            local polls = 0
            local real = C_AuctionHouse.GetNumReplicateItems
            C_AuctionHouse.GetNumReplicateItems = function()
                polls = polls + 1
                if polls <= 1 then return 0 end
                return 5
            end
        """)
        rep, steps = self.run_probe(lua)
        self.assertEqual(rep["n"], 5)
        self.assertGreaterEqual(steps, 4, "опрос должен дойти до стабильного счётчика")
        self.assertIn("5", rep["growth"])
        self.assertEqual(rep["mode"], "run")

    def test_row_fields_start_with_first_return_not_pcall_true(self):
        lua = build()
        lua.execute("""
            local polls = 0
            C_AuctionHouse.GetNumReplicateItems = function()
                polls = polls + 1
                if polls <= 1 then return 0 end
                return 5
            end
        """)
        rep, _ = self.run_probe(lua)
        row1 = rep["rows"][1]
        # Ловушка {pcall(fn, i)}: первым значением был бы boolean:true.
        self.assertTrue(row1.startswith("1=number:100"),
                        f"поля строки начинаются не с первого возврата: {row1}")
        self.assertNotIn("1=boolean:true", row1)
        self.assertIn("2=string:Owner1", row1)
        self.assertIn("5=nil", row1, "nil в середине возвратов должен сохранять позицию")
        self.assertTrue(rep["link"].startswith("|Hitem:1|h"))

    def test_cooldown_blocks_second_call_within_15_min(self):
        lua = build()
        lua.execute("NSP_AH.P, NSP_AH.GetDB = P, GetDB")
        lua.execute("DB.debug = { ahGetAllAt = NOW_T - 100 }")   # вызов 100 с назад
        lua.globals()["NSP_AH"].Probe(None)
        rep = lua.globals()["DB"]["debug"]["ahProbe"]
        self.assertIn("cooldown", rep["err"])
        self.assertEqual(lua.globals()["CALLS"], 0,
                         "внутри окна 15 минут ReplicateItems не вызывается")

    def test_successful_call_stamps_cooldown_timestamp(self):
        lua = build()
        # счётчик должен стабилизироваться, иначе опрос упрётся в потолок шагов
        lua.execute("""
            local polls = 0
            C_AuctionHouse.GetNumReplicateItems = function()
                polls = polls + 1
                if polls <= 1 then return 0 end
                return 5
            end
        """)
        rep, _ = self.run_probe(lua)
        db = lua.globals()["DB"]
        self.assertEqual(db["debug"]["ahGetAllAt"], lua.globals()["NOW_T"],
                         "время вызова пишется для кулдауна 15 минут")
        self.assertIsNone(rep["err"], "успешный вызов не должен нести ошибку")

    def test_replicate_error_is_recorded_not_raised(self):
        lua = build()
        lua.execute("""
            function C_AuctionHouse.ReplicateItems()
                error("blocked by the client")
            end
        """)
        lua.execute("NSP_AH.P, NSP_AH.GetDB = P, GetDB")
        lua.globals()["NSP_AH"].Probe(None)   # не должно бросить
        rep = lua.globals()["DB"]["debug"]["ahProbe"]
        self.assertIn("blocked by the client", rep["err"])
        self.assertTrue(any("ReplicateItems error" in m
                            for m in lua.globals()["MSGS"].values()))

    def test_missing_replicateitems_reports_and_returns(self):
        lua = build()
        lua.execute("""
            C_AuctionHouse = { GetNumReplicateItems = function() return 0 end }
        """)
        lua.execute("NSP_AH.P, NSP_AH.GetDB = P, GetDB")
        lua.globals()["NSP_AH"].Probe(None)
        rep = lua.globals()["DB"]["debug"]["ahProbe"]
        self.assertIn("ReplicateItems is not a function", rep["err"])


class DispatcherWiring(unittest.TestCase):
    """Ветка команды обязана существовать и звать NSP_AH.Probe с режимом."""

    def test_branch_registers_probe(self):
        src = (ADDON / "NearbySpy.lua").read_text(encoding="utf-8")
        self.assertIn('elseif msg == "ahprobe" or msg:match("^ahprobe%s") then', src)
        self.assertIn("pcall(NSP_AH.Probe, ahMode)", src)
        # модуль должен быть в TOC, иначе /reload его не подхватит
        toc = (ADDON / "NearbySpy.toc").read_text(encoding="utf-8")
        self.assertIn("NearbySpy_AH.lua", toc)


class PassiveCaptureTests(unittest.TestCase):
    """Пассивный путь: страница поиска, которую игрок открыл сам."""

    def capture(self, lua):
        lua.execute("NSP_AH.GetDB = nil")   # работаем на глобальном GetDB
        return lua.globals()["NSP_AH"].Capture()

    def test_capture_reads_item_search_page(self):
        lua = build()
        lua.execute("""
            function C_AuctionHouse.GetNumItemSearchResults() return 5 end
            function C_AuctionHouse.GetItemSearchResultInfo(i)
                return i, 99999, 12, "Seller" .. i
            end
        """)
        rep = self.capture(lua)
        self.assertEqual(rep["source"], "itemSearch")
        self.assertEqual(rep["n"], 5)
        self.assertEqual(rep["caps"], 1)
        row1 = rep["rows"][1]
        self.assertTrue(row1.startswith("1=number:1"),
                        f"поля не с первого возврата: {row1}")
        self.assertIn("2=number:99999", row1)
        # счётчик событий растёт независимо от caps
        self.capture(lua)
        self.assertEqual(lua.globals()["DB"]["debug"]["ahBrowse"]["events"], 2)

    def test_layout_dump_stops_after_caps(self):
        lua = build()
        lua.execute("""
            function C_AuctionHouse.GetNumItemSearchResults() return 5 end
            function C_AuctionHouse.GetItemSearchResultInfo(i) return i end
        """)
        for _ in range(6):
            self.capture(lua)
        rep = lua.globals()["DB"]["debug"]["ahBrowse"]
        self.assertEqual(rep["caps"], 3, "раскладка снимается только BROWSE_CAPS раз")
        self.assertEqual(rep["events"], 6, "счётчик событий продолжает расти")

    def test_capture_without_any_api_leaves_note(self):
        lua = build()
        lua.execute("""
            C_AuctionHouse.GetBrowseResults = nil
        """)
        rep = self.capture(lua)
        self.assertEqual(rep["note"], "no search-result API")

    def test_watcher_installs_when_createframe_exists(self):
        lua = build()
        lua.execute("""
            REGISTERED = {}
            HANDLERS = {}
            function CreateFrame(kind)
                local f = {}
                function f:RegisterEvent(ev) REGISTERED[#REGISTERED + 1] = ev end
                function f:SetScript(name, fn) HANDLERS[name] = fn end
                return f
            end
        """)
        # файл уже загружен без CreateFrame — ставим наблюдатель вручную;
        # split по строке вызова (определение функции его не содержит)
        lua.execute("NSP_AH.watchFrame = nil")
        lua.execute(SOURCE.read_text(encoding="utf-8").split("\ninstallWatcher()")[0]
                    + "\ninstallWatcher()\nreturn NSP_AH")
        g = lua.globals()
        self.assertIsNotNone(g["NSP_AH"]["watchFrame"])
        self.assertIn("REPLICATE_ITEM_LIST_UPDATE", g["REGISTERED"].values(),
                       "ответ на ReplicateItems — измеренное событие FullScan")
        # событие открытия аукциона пишет счётчик, не трогая capture
        g["HANDLERS"]["OnEvent"](None, "AUCTION_HOUSE_SHOW")
        rep = g["DB"]["debug"]["ahBrowse"]
        self.assertEqual(rep["shown"], 1)
        # событие страницы поиска уходит в Capture (наблюдатель без API — note)
        g["HANDLERS"]["OnEvent"](None, "AUCTION_ITEM_LIST_UPDATE")
        self.assertEqual(g["DB"]["debug"]["ahBrowse"]["events"], 1)
        # ответ репликата идёт в счётчик опроса, а не в browse-capture
        # (poll создаём из Lua: Python-словарь в поле Lua-таблицы — не таблица)
        lua.execute("NSP_AH.poll = {}")
        g["HANDLERS"]["OnEvent"](None, "REPLICATE_ITEM_LIST_UPDATE")
        self.assertEqual(g["NSP_AH"]["poll"]["repEvt"], 1)
        self.assertIsNone(g["DB"]["debug"]["ahBrowse"]["repEvt"],
                          "репликат-событие не должно попадать в browse-capture")


if __name__ == "__main__":
    unittest.main()
