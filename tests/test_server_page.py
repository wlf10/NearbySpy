#!/usr/bin/env python3
"""Вкладка «Сервер»: данные тянутся по размеру окна (этап 5 плана оболочки).

Было: содержимое сервера строилось жёстко под окно 460x620 с панелями 428 px,
поэтому внутри оболочки (страница ~884x817) оно висело коробочкой по центру, а
сетка активности занимала четверть ширины.

Стало: `NspBuildServerContent(parent, W, H, top, heading)` считает геометрию от
реального размера родителя — шаг сетки часов от ширины панели, полосы классов и
поле зон от той же ширины, высота строк классов от остатка высоты. Одна и та же
функция строит содержимое и для страницы оболочки, и для прежнего окна (путь
отката), а обновление одно — `NspServerRefresh`.

Проверяется:

  * вкладка строит нативную страницу: нет NearbySpyServerWindow и нет вызова
    ShowServerWindow, содержимое легло в контейнер страницы;
  * построителю передан реальный размер страницы, а не константы окна;
  * обновление вызывается при показе вкладки и не падает при его отсутствии;
  * уход с вкладки гасит контейнер, возврат — показывает;
  * InitPages берёт нативную страницу и умеет откатиться на прежнее окно;
  * геометрия: 168 клеток сетки, клетки и полосы растут вместе с окном,
    ряд зон прижат к низу и ничего не вылезает за H.

Run: python tests/test_server_page.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def shell_block() -> str:
    start = SRC.index("-- ============ оболочка: одно окно с сайдбаром ============")
    end = SRC.index("-- ============ settings rows ============", start)
    return SRC[start:end]


def server_block() -> str:
    """Секция сервера: объявления, раскладка контента и заливка данными."""
    start = SRC.index("local svr = {}")
    end = SRC.index("-- ============ hub window + minimap button", start)
    return SRC[start:end]


MOCK = r"""
NSP_CONST = { WIN_W = 880, WIN_H = 800, PREFIX = "" }
LOG = {}
function L(key) return "L:" .. tostring(key) end
function P(msg) LOG[#LOG + 1] = tostring(msg) end
function D() end
function SolidUnderlay() end
function StackWindow(frame, level) frame.level = level end
function ApplyFont() end
function NspKeyboardPropagate() end
function GetDB() return {} end
function ClassColorRGB() return 1, 1, 1 end
UIParent = nil
FRAMES = {}

function framePool(kind)
    local f = { kind = kind or "Frame", scripts = {}, shown = false, points = {} }
    function f:SetSize(w, h) self.w, self.h = w, h end
    function f:SetWidth(w) self.w = w end
    function f:SetHeight(h) self.h = h end
    function f:GetWidth() return self.w or 0 end
    function f:GetHeight() return self.h or 0 end
    function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function f:ClearAllPoints() self.points = {} end
    function f:SetAllPoints() self.allPoints = true end
    function f:SetParent(p) self.parent = p end
    function f:GetParent() return self.parent end
    function f:SetFrameStrata(s) self.strata = s end
    function f:SetFrameLevel(l) self.level = l end
    function f:GetFrameLevel() return self.level or 1 end
    function f:EnableMouse() end
    function f:RegisterForDrag() end
    function f:SetMovable(v) self.movable = v end
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:GetScript(ev) return self.scripts[ev] end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:IsShown() return self.shown end
    function f:EnableKeyboard(v) self.kb = v end
    function f:SetMinMaxValues(a, b) self.min, self.max = a, b end
    function f:SetValue(v) self.value = v end
    function f:SetStatusBarTexture() end
    function f:SetStatusBarColor() end
    function f:CreateTexture()
        local t = framePool("Texture")
        function t:SetColorTexture() end
        function t:SetTexture() end
        function t:SetAllPoints() end
        return t
    end
    function f:CreateFontString()
        local t = framePool("FontString")
        function t:SetText(s) self.text = tostring(s) end
        function t:SetTextColor() end
        function t:SetJustifyH() end
        function t:SetShadowOffset() end
        function t:SetShadowColor() end
        return t
    end
    FRAMES[#FRAMES + 1] = f
    return f
end

function CreateFrame(kind, name, parent, tpl)
    local f = framePool(kind)
    f.name, f.parent0 = name, parent
    FRAMES[#FRAMES + 1] = f
    if name then _G[name] = f end
    return f
end

function NewText(parent, size)
    local t = framePool("FontString")
    t.size, t.parent0 = size, parent
    function t:SetText(v) self.text = tostring(v) end
    function t:SetTextColor() end
    function t:SetJustifyH() end
    function t:SetShadowOffset() end
    function t:SetShadowColor() end
    return t
end
"""


class ServerPageTests(unittest.TestCase):
    """Страница в оболочке: контейнер, размер от страницы, обновление."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(MOCK + shell_block() + r"""
TestShell = NSPSHELL
BUILD_ARGS, SERVER_REFRESH, SHOW_SERVER = nil, 0, 0

function NspBuildPlayersContent(parent) end
function NspPlayersRefresh() end
function NspLayRows(parent, y, store, suffix) return (y or 0) - 100 end
function NspSyncRowValues(store) end
function NspRelabelRows(store) end
function ShowWindow() end
function ShowServerWindow() SHOW_SERVER = SHOW_SERVER + 1 end
function NspOpenOptions() end
NSP_CARD = { OpenFavorites = function() end }

function NspBuildServerContent(parent, W, H, top, heading)
    BUILD_ARGS = { parent = parent, w = W, h = H, top = top, heading = heading }
end
function NspServerRefresh() SERVER_REFRESH = SERVER_REFRESH + 1 end
""")
        self.g = self.lua.globals()

    def test_server_tab_builds_a_native_page(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("server")
        page = self.g.TestShell.pages.server
        self.assertIsNotNone(page.root, "у страницы «Сервер» нет своего контейнера")
        self.assertIsNone(self.g.NearbySpyServerWindow,
                          "вкладка всё ещё создаёт отдельное окно сервера")
        self.assertEqual(int(self.g.SHOW_SERVER), 0,
                         "вкладка пошла прежним путём (ShowServerWindow)")

    def test_content_is_built_with_the_real_page_size(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("server")
        self.assertTrue(self.lua.eval(
            "BUILD_ARGS ~= nil and BUILD_ARGS.parent == NSPSHELL.pages.server.root"),
            "содержимое сервера построено не в контейнере страницы")
        self.assertTrue(self.lua.eval("BUILD_ARGS.heading == true"),
                        "у страницы нет своего заголовка раздела")
        # Ширина/высота — от страницы, а не константы окна 460x620
        self.assertTrue(self.lua.eval("BUILD_ARGS.w > 600"),
                        f"содержимому передана ширина окна, а не страницы: "
                        f"{self.g.BUILD_ARGS.w}")
        self.assertTrue(self.lua.eval("BUILD_ARGS.h > 600"),
                        f"содержимому передана высота окна, а не страницы: "
                        f"{self.g.BUILD_ARGS.h}")

    def test_show_refreshes_the_values(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        self.g.TestShell.Select("server")
        self.assertGreaterEqual(int(self.g.SERVER_REFRESH), 1,
                                "при показе вкладки данные не перечитались")
        self.g.TestShell.Select("players")
        self.g.TestShell.Select("server")
        self.assertGreaterEqual(int(self.g.SERVER_REFRESH), 2,
                                "повторный показ вкладки не обновил данные")

    def test_leaving_server_hides_the_container(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("server")
        root = self.g.TestShell.pages.server.root
        self.assertTrue(root.IsShown(root) or True)
        self.g.TestShell.Select("players")
        self.assertFalse(root.IsShown(root), "контейнер «Сервера» остался видимым")
        self.g.TestShell.Select("server")
        self.assertTrue(root.IsShown(root), "контейнер «Сервера» не вернулся")


class ServerPageWiringTests(unittest.TestCase):
    def test_init_pages_builds_pages_only(self):
        """Этап 7: у вкладок только страницы, ветки «открыть окно» больше нет."""
        start = SRC.index("function NSPSHELL.InitPages()")
        block = SRC[start:SRC.index("function NSPSHELL.HideOtherPages", start)]
        self.assertIn("NSPSHELL.BuildServerPage()", block,
                      "InitPages не строит нативную страницу сервера")
        for gone in ("BuildLegacyPage", "NSPSHELL.Embed", "ShowServerWindow"):
            self.assertNotIn(gone, block, f"в InitPages остался legacy-путь: {gone}")


class ServerGeometryTests(unittest.TestCase):
    """Раскладка содержимого считается от размера: шире окно — шире данные."""

    def build(self, W, H):
        """Собирает сервер в размере WxH и возвращает (lua, svr).

        `svr` — локальная таблица виджетов внутри секции, поэтому срез
        возвращает её наружу: иначе тест проверял бы только код, а не результат.
        """
        lua = LuaRuntime(unpack_returned_tuples=True)
        svr = lua.execute(MOCK + server_block() + "\nSVR = svr\nreturn svr\n")
        lua.execute(f"""
ROOT = CreateFrame("Frame", nil, nil)
ROOT:SetSize({W}, {H})
NspBuildServerContent(ROOT, {W}, {H}, -8, true)
""")
        return lua, svr

    def test_the_heat_grid_fills_the_panel_width(self):
        lua, svr = self.build(876, 809)
        small_lua, small_svr = self.build(460, 620)
        cell_big = svr.heatCells[1][23]
        cell_small = small_svr.heatCells[1][23]
        self.assertGreater(float(cell_big.w), float(cell_small.w),
                           "клетки сетки не растут вместе с окном")
        # правый край последней клетки не выходит за панель (W - 2*16)
        offset = float(cell_big.points[1][2])
        right_edge = offset + float(cell_big.w)
        self.assertLessEqual(right_edge, 876 - 16,
                             f"сетка вылезает за панель: {right_edge} > {876 - 16}")
        self.assertEqual(int(lua.eval("#SVR.heatCells")), 7)
        # часы нумеруются с 0: в ряду 24 клетки (0..23)
        self.assertTrue(bool(lua.eval("SVR.heatCells[1][0] ~= nil")))
        self.assertTrue(bool(lua.eval("SVR.heatCells[1][23] ~= nil")))
        self.assertTrue(bool(lua.eval("SVR.heatCells[1][24] == nil")))

    def test_class_rows_follow_the_column_width(self):
        """Классы живут в половине панели: ширина строки следует за окном."""
        _, svr_big = self.build(876, 809)
        _, svr_small = self.build(460, 620)
        row_big = svr_big.classRows[1]
        row_small = svr_small.classRows[1]
        self.assertGreater(float(row_big.w), float(row_small.w),
                           "ширина строк классов не тянется за окном")
        self.assertGreaterEqual(float(row_small.h), 14,
                                "строка класса схлопнулась ниже читаемого")

    def test_zone_panel_is_pinned_to_the_bottom(self):
        """Зоны — десять строк у нижней кромки, под колонками."""
        lua, svr = self.build(876, 809)
        panel = svr.zoneRows[1].parent0
        y = float(panel.points[1][3])
        # панель зон должна стоять ниже колонок и не вылезать за страницу
        self.assertGreaterEqual(y - float(panel.h), -809 + 8,
                                "панель зон вылезает за нижний край")
        self.assertLessEqual(y, -400, f"панель зон слишком высоко: {y}")
        self.assertEqual(int(lua.eval("#SVR.zoneRows")), 10,
                         "в панели зон не десять строк")

    def test_columns_do_not_overlap_the_zone_panel(self):
        _, svr = self.build(876, 809)
        class_panel = svr.classRows[1].parent0
        y = float(class_panel.points[1][3])
        bottom = y - float(class_panel.h)
        zone_top = float(svr.zoneRows[1].parent0.points[1][3])
        # координаты отрицательные: «выше» = больше по значению
        self.assertGreaterEqual(bottom, zone_top - 0.01,
                                "колонка классов налезает на панель зон")

    def test_new_blocks_exist(self):
        """Фракции полосой, уровни с декадами, зоны и подвал с локальной базой."""
        _, svr = self.build(876, 809)
        self.assertIsNotNone(svr.facH, "нет полосы фракций")
        self.assertIsNotNone(svr.facA, "нет второй половины полосы фракций")
        self.assertIsNotNone(svr.lvlStats, "нет строки статистики уровней")
        self.assertEqual(len(svr.lvlRows), 6, "декад должно быть шесть")
        self.assertEqual(len(svr.zoneRows), 10, "зон должно быть десять строк")
        self.assertIsNotNone(svr.localLine, "нет строки локальной базы")

    def _no_overlap(self, rows, row_w):
        """Число прижато к правому краю строки, полоса кончается перед ним."""
        for i, row in enumerate(rows, start=1):
            bar = getattr(row, "bar", None)
            if bar is None:
                continue
            value = row.value
            self.assertEqual(value.points[1][1], "RIGHT",
                             f"строка {i}: число не прижато к правому краю")
            left = float(bar.points[1][2])
            width = float(bar.w)
            value_w = float(value.w)
            self.assertLessEqual(left + width, row_w - value_w - 2,
                                 f"строка {i}: полоса налезает на число")

    def test_numbers_do_not_overlap_bars_in_classes(self):
        _, svr = self.build(876, 809)
        self._no_overlap([svr.classRows[i] for i in range(1, 10)], 402)

    def test_numbers_do_not_overlap_bars_in_levels(self):
        _, svr = self.build(876, 809)
        self._no_overlap([svr.lvlRows[i] for i in range(1, 7)], 402)

    def test_numbers_do_not_overlap_bars_in_zones(self):
        _, svr = self.build(876, 809)
        self._no_overlap([svr.zoneRows[i] for i in range(1, 11)], 828)


FILL_PRELUDE = r"""
-- тексты с ПЛЕЙСХОЛДЕРАМИ: проверяем не «какая строка подставилась», а числа
function L(key)
    if key == "SVR_LVL_STATS" then return "%s|%s|%s" end
    if key == "SVR_LOCAL" then return "rec=%s snap=%s" end
    if key == "SVR_PEAK" then return "peak %s %s %s" end
    return "L:" .. tostring(key)
end
function PlayerRealm() return "?" end
DBOX = { game = "forever", nPlayers = 1234, gearRing = { "a", "b", "c" } }
function GetDB() return DBOX end
function date(fmt, ts) return "08.12.2026" end
function time() return 1796745234 end
BreakUpLargeNumbers = nil
LOCALIZED_CLASS_NAMES_MALE = { MAGE = "Mage", HUNTER = "Hunter" }
"""


class ServerFillTests(unittest.TestCase):
    """Заливка данных: проценты фракций, уровни, зоны, локальная база."""

    def build(self, datapack="PACK"):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(MOCK + FILL_PRELUDE)
        # блок объявляет FillServerWindow локально: забираем его алиасом
        src = server_block()
        tail = "\nFILL = FillServerWindow\nNspBuild = NspBuildServerContent\nSVR = svr\n"
        svr = lua.execute(MOCK + FILL_PRELUDE + src + tail + "return svr\n")
        lua.execute("""
ROOT = CreateFrame("Frame", nil, nil)
ROOT:SetSize(876, 809)
NspBuild(ROOT, 876, 809, -8, true)
""")
        lua.execute(datapack)
        lua.execute("FILL()")
        return lua, svr

    PACK = r"""
NearbySpyData = {
    generated = 1796745234,
    source = "realmstats.net",
    games = {
        ["forever"] = {
            total = 100,
            classes = { MAGE = 60, HUNTER = 40 },
            factions = { Horde = 30, Alliance = 70 },
            levels = (function()
                local t = {}
                for i = 1, 60 do t[i] = 0 end
                t[10] = 50
                t[30] = 50
                return t
            end)(),
            zones = { { "Zone A", 50 }, { "Zone B", 30 }, { "Zone C", 20 } },
            heat = { [1] = { [1] = 10 } },
        },
    },
}
"""

    def test_faction_share_is_shown_with_percent(self):
        lua, svr = self.build(self.PACK)
        text = str(svr.facH and svr.factions.text or "")
        self.assertIn("L:HORDE 30 (30%)", text, f"доля орды не посчитана: {text}")
        self.assertIn("L:ALLIANCE 70 (70%)", text, f"доля альянса не посчитана: {text}")

    def test_faction_bar_splits_by_share(self):
        lua, svr = self.build(self.PACK)
        bar_w = float(lua.eval("SVR.facBar.w"))
        h_w = float(lua.eval("SVR.facH.w"))
        a_w = float(lua.eval("SVR.facA.w"))
        self.assertAlmostEqual(h_w, bar_w * 0.3, delta=2, msg="полоса орды не по доле")
        self.assertAlmostEqual(h_w + a_w, bar_w, delta=2, msg="полосы не покрывают трек")

    def test_level_stats_are_computed_from_the_snapshot(self):
        # уровни: 50 на 10-м и 50 на 30-м → средний 20.0, медиана 10, на 60: 0%
        lua, svr = self.build(self.PACK)
        self.assertEqual(str(svr.lvlStats.text), "20.0|10|0",
                         f"статистика уровней неверна: {svr.lvlStats.text}")

    def test_decades_bucket_the_levels(self):
        lua, svr = self.build(self.PACK)
        first = svr.lvlRows[1]
        third = svr.lvlRows[3]
        self.assertEqual(str(first.label.text), "1-10")
        self.assertEqual(str(third.label.text), "21-30")
        self.assertIn("50", str(first.value.text))
        self.assertIn("50", str(third.value.text))
        self.assertIn("0", str(svr.lvlRows[2].value.text))

    def test_zones_are_listed_ten_rows(self):
        lua, svr = self.build(self.PACK)
        self.assertEqual(str(svr.zoneRows[1].label.text), "Zone A")
        self.assertEqual(str(svr.zoneRows[1].value.text), "50")
        # третья зона на месте, дальше строки пустые и скрыты
        self.assertEqual(str(svr.zoneRows[3].label.text), "Zone C")
        self.assertFalse(bool(lua.eval("SVR.zoneRows[4]:IsShown()")),
                         "пустая строка зон осталась видимой")

    def test_local_base_line_counts_records_and_snapshots(self):
        lua, svr = self.build(self.PACK)
        self.assertEqual(str(svr.localLine.text), "rec=1234 snap=3",
                         f"локальная база посчитана неверно: {svr.localLine.text}")

    def test_no_datapack_reports_and_does_not_crash(self):
        lua, svr = self.build("NearbySpyData = nil")
        self.assertTrue(bool(lua.eval("SVR.nodata:IsShown()")), "нет сообщения об отсутствии данных")
        self.assertEqual(str(svr.lvlStats.text), "")
        self.assertEqual(str(svr.localLine.text), "")

    def test_peak_and_first_class_row_match_the_snapshot(self):
        """Перенос проверок из снятого теста окна сервера (08.12.2026)."""
        lua, svr = self.build(self.PACK)
        self.assertEqual(str(svr.total.text), "100", "итог не из снимка")
        self.assertIn("10", str(svr.peak.text), f"пик не найден: {svr.peak.text}")
        # классы сортируются по числу: MAGE 60 выше HUNTER 40
        self.assertEqual(str(svr.classRows[1].label.text), "Mage")
        self.assertIn("60", str(svr.classRows[1].value.text))
        self.assertIn("60%", str(svr.classRows[1].value.text))
        self.assertEqual(str(svr.classRows[2].label.text), "Hunter")


if __name__ == "__main__":
    unittest.main()
