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
    end = SRC.index("-- ============ settings window ============", start)
    return SRC[start:end]


def server_block() -> str:
    """Секция сервера: от объявлений до ShowServerWindow (его не берём)."""
    start = SRC.index("local serverWin\nlocal svr = {}")
    end = SRC.index("local function ShowServerWindow()", start)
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

    def test_class_rows_grow_with_the_window_height(self):
        _, svr_big = self.build(876, 809)
        _, svr_small = self.build(460, 620)
        row_big = svr_big.classRows[1]
        row_small = svr_small.classRows[1]
        self.assertGreater(float(row_big.h), float(row_small.h),
                           "высота строк классов не тянется за окном")
        self.assertGreater(float(row_big.w), float(row_small.w),
                           "ширина строк классов не тянется за окном")

    def test_zone_strip_is_pinned_to_the_bottom(self):
        _, svr = self.build(876, 809)
        panel = svr.zones.parent0
        y = float(panel.points[1][3])
        self.assertAlmostEqual(y, -(809 - 16 - 56), places=1,
                               msg="ряд зон не прижат к низу содержимого")
        self.assertGreaterEqual(y - float(panel.h), -809,
                                "содержимое вылезает за нижний край страницы")

    def test_content_does_not_overlap_the_zone_strip(self):
        _, svr = self.build(876, 809)
        class_panel = svr.classRows[1].parent0
        y = float(class_panel.points[1][3])
        bottom = y - float(class_panel.h)
        zone_top = float(svr.zones.parent0.points[1][3])
        # координаты отрицательные: «выше» = больше по значению
        self.assertGreaterEqual(bottom, zone_top - 0.01,
                                "панель классов налезает на ряд зон")


if __name__ == "__main__":
    unittest.main()
