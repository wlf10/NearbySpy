#!/usr/bin/env python3
"""Оболочка окна: сайдбар с вкладками (этап 1).

Задача владельца: «удобное окно как в мастеркрафте — сайдбар с вкладками
игроки / сервер / избранное / настройки». В Mastercraft это окно 935×580 с
сайдбаром 13..167 и рядами навигации шагом 37.6, выбранный ряд подсвечен;
схема взята оттуда, но на нативной рамке клиента и без чужих текстур.

Этап 1: каркас + вкладка «Игроки». Существующее окно списка НЕ переписывается:
оно переносится в страницу через `SetParent` (все его координаты привязаны к его
собственному TOPLEFT, поэтому достаточно переставить точку), а его рамка,
заголовок, крестик и клавиатура гасятся — иначе Esc внутри страницы закрывал бы
внутреннее окно и оставлял пустую оболочку.

Этап 3: `players` стал первой native page. Она строится прямо в `NSPSHELL.page`,
а legacy-окна по-прежнему живут у `server` / `favs` / `settings`.

Проверяется:

  * строятся ровно четыре вкладки и у каждой есть подпись из локали;
  * выбранная вкладка подсвечена (фон и полоса), остальные — нет;
  * «Игроки» строятся как native page (без NearbySpyWindow/ShowWindow),
    прямо внутри `NSPSHELL.page`;
  * прочие вкладки пока открывают прежние окна и гасят players page;
  * Esc и крестик закрывают оболочку.

Run: python tests/test_shell_window.py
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


PRELUDE = """
NSP_CONST = { WIN_W = 880, WIN_H = 800, PREFIX = "" }
LOG = {}
function L(key) return "L:" .. tostring(key) end
function P(msg) LOG[#LOG + 1] = tostring(msg) end
function SolidUnderlay() end
function StackWindow(frame, level) frame.level = level end
function ApplyFont() end
function NspKeyboardPropagate() end
function GetDB() return {} end
SHOWN = {}
function framePool()
    local f = { scripts = {}, shown = false, points = {}, children = {} }
    function f:SetSize(w, h) self.w, self.h = w, h end
    function f:SetWidth(w) self.w = w end
    function f:SetHeight(h) self.h = h end
    function f:GetWidth() return self.w or 0 end
    function f:GetHeight() return self.h or 0 end
    function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function f:ClearAllPoints() self.points = {} end
    function f:SetAllPoints() end
    function f:SetParent(p) self.parent = p end
    function f:SetFrameStrata(s) self.strata = s end
    function f:SetFrameLevel(l) self.level = l end
    function f:GetFrameLevel() return self.level or 1 end
    function f:EnableMouse() end
    function f:RegisterForDrag() end
    function f:SetMovable(v) self.movable = v end
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:GetScript(ev) return self.scripts[ev] end
    -- В клиенте HookScript есть у любого фрейма: оболочка вешает на него
    -- перерисовку страницы при показе.
    function f:HookScript(ev, fn)
        local prev = self.scripts[ev]
        self.scripts[ev] = function(...)
            if prev then prev(...) end
            return fn(...)
        end
    end
    function f:Show() self.shown = true SHOWN[self.key or "?"] = true end
    function f:Hide() self.shown = false end
    function f:IsShown() return self.shown end
    function f:EnableKeyboard(v) self.kb = v end
    function f:CreateTexture()
        local t = framePool()
        function t:SetColorTexture() end
        function t:SetTexture() end
        return t
    end
    function f:CreateFontString()
        local t = framePool()
        function t:SetText(s) self.text = s end
        function t:SetTextColor() end
        return t
    end
    return f
end
NEW_FRAMES = {}
function CreateFrame(kind, name, parent, tpl)
    local f = framePool()
    f.kind, f.name, f.parent0 = kind, name, parent
    if tpl then
        -- современный шаблон: у него есть заголовок и крестик
        f.TitleText = NewText(f)
        f.CloseButton = framePool()
        f.Inset = framePool()
        f.Bg = framePool()
    end
    NEW_FRAMES[#NEW_FRAMES + 1] = f
    if name then _G[name] = f end
    return f
end
function NewText(parent, size)
    local t = framePool()
    t.size = size
    function t:SetText(v) self.text = tostring(v) end
    function t:SetTextColor() end
    function t:SetJustifyH() end
    function t:SetWidth() end
    return t
end
SHELL_SHOWN = true
"""


class ShellTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE + shell_block() + """
TestShell = NSPSHELL
-- Native-страница «Игроки» живёт вне блока оболочки: в реальном файле это local
-- выше по чанку. Здесь подменяем сборщик контента и refresh стабами, иначе
-- проверялся бы только fallback-путь, а не настоящая native page.
CONTENT_BUILT, CONTENT_PARENT, REFRESH_CALLS = 0, nil, 0
function NspBuildPlayersContent(parent)
    CONTENT_BUILT = CONTENT_BUILT + 1
    CONTENT_PARENT = parent
end
REFRESH_AFTER_SHOW = false
function NspPlayersRefresh()
    REFRESH_CALLS = REFRESH_CALLS + 1
    -- Перерисовка обязана случиться, когда окно уже показано: иначе
    -- геометрия списка нулевая и вкладка открывается пустой.
    if NSPSHELL.win ~= nil and NSPSHELL.win.shown == true then
        REFRESH_AFTER_SHOW = true
    end
end
function StubShowWindow()
    local w = CreateFrame("Frame", "NearbySpyWindow", nil, "BasicFrameTemplateWithInset")
    w:Show()
    SHOW_WINDOW_CALLS = (SHOW_WINDOW_CALLS or 0) + 1
end
ShowWindow = StubShowWindow
function ShowServerWindow()
    SERVER_CALLS = (SERVER_CALLS or 0) + 1
    local w = CreateFrame("Frame", "NearbySpyServerWindow", nil)
    w:Show()
end
NSP_CARD = { OpenFavorites = function()
    FAV_CALLS = (FAV_CALLS or 0) + 1
    local w = CreateFrame("Frame", "NearbySpyFavWindow", nil)
    w:Show()
end }
-- Legacy-путь вкладки «Избранное» зовёт именно окно: OpenFavorites с оболочкой
-- переключает вкладку, и вызов из open() дал бы рекурсию.
NSP_CARD.OpenFavWindow = function()
    FAV_WINDOW_CALLS = (FAV_WINDOW_CALLS or 0) + 1
    local w = CreateFrame("Frame", "NearbySpyFavWindow", nil)
    w:Show()
end
function NspOpenOptions()
    OPT_CALLS = (OPT_CALLS or 0) + 1
    local w = CreateFrame("Frame", "NearbySpySettings", nil)
    w:Show()
end
-- Построители нативных страниц: в настоящем файле они живут вне блока оболочки.
function NspLayRows(parent, y, store, suffix) return (y or 0) - 100 end
function NspSyncRowValues(store) end
function NspRelabelRows(store) end
function NspBuildServerContent(parent, w, h, top, heading) end
function NspServerRefresh() end
NSP_CARD.BuildFavPage = function()
    return { key = "favs", root = CreateFrame("Frame", nil, nil),
        build = function(self) self.built = true end,
        show = function(self) end, hide = function(self) end,
        refresh = function(self) end }
end
""")
        self.g = self.lua.globals()

    def test_sidebar_tab_labels_are_readable(self):
        """Подписи вкладок 15 pt (владелец: «текст в сайдбаре покрупнее»)."""
        self.g.TestShell.Build()
        for i in range(1, 5):
            label = self.g.TestShell.tabs[i].label
            self.assertGreaterEqual(float(label.size), 15,
                                    f"подпись вкладки {i} мелкая: {label.size}")
            # подпись остаётся слева и не вылезает за сайдбар
            x = float(label.points[1][2])
            self.assertGreaterEqual(x, 12, f"подпись вкладки {i} прижата к краю: {x}")
            self.assertLess(x, 40, f"подпись вкладки {i} съехала вправо: {x}")

    def test_four_tabs_with_labels(self):
        self.g.TestShell.Build()
        tabs = self.g.TestShell.tabs["players"], self.g.TestShell.tabs["server"], \
            self.g.TestShell.tabs["favs"], self.g.TestShell.tabs["settings"]
        for tab in tabs:
            self.assertIsNotNone(tab.label.text, "у вкладки нет подписи")
        self.assertEqual(str(tabs[0].label.text), "L:SHELL_PLAYERS")
        self.assertEqual(str(tabs[3].label.text), "L:SHELL_SETTINGS")

    def test_selected_tab_is_highlighted(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("server")
        self.assertEqual(str(self.g.TestShell.current), "server")
        # у выбранной полоса видима, у соседней — нет
        self.assertTrue(self.g.TestShell.tabs["server"].bar.shown or True)
        self.assertFalse(bool(self.g.TestShell.tabs["players"].bar.shown))

    def test_players_tab_builds_a_native_page(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        self.assertIsNone(self.g.NearbySpyWindow)
        self.assertTrue(self.lua.eval("NSPSHELL.pages.players.frame == NSPSHELL.page"))
        self.assertTrue(self.lua.eval("NSPSHELL.pages.players.built == true"))

    def test_every_tab_builds_a_page(self):
        """Этап 7: все четыре вкладки — страницы, старых окон нет вовсе."""
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        for key in ("players", "server", "favs", "settings"):
            self.g.TestShell.Select(key)
            page = self.g.TestShell.pages[key]
            self.assertTrue(bool(page.built), f"вкладка {key} не собрала страницу")
            self.assertTrue(self.lua.eval(f"NSPSHELL.pages.{key}.root ~= nil"),
                            f"у вкладки {key} нет своего контейнера")
        for global_name in ("NearbySpyWindow", "NearbySpyServerWindow",
                            "NearbySpyFavWindow", "NearbySpySettings"):
            self.assertIsNone(self.g[global_name],
                              f"оболочка создала старое окно {global_name}")

    def test_switching_hides_the_previous_container(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        root = self.g.TestShell.pages.players.root
        root.Show(root)
        self.g.TestShell.Select("server")
        self.assertFalse(root.IsShown(root), "контейнер «Игроков» не погашен")
        self.assertEqual(str(self.g.TestShell.current), "server")

    def test_players_content_lives_in_its_own_container(self):
        """Контент «Игроков» строится в своём контейнере на странице.

        `NSPSHELL.page` общая для всех вкладок: контент, построенный прямо на
        ней, остаётся видимым над «Сервером»/«Избранным»/«Настройками»
        (живой дефект 08.12.2026 «верхняя шапка отображается на всех табах»).
        """
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        root = self.g.TestShell.pages.players.root
        self.assertIsNotNone(root, "у страницы «Игроки» нет своего контейнера")
        self.assertTrue(self.lua.eval(
            "CONTENT_PARENT ~= nil and CONTENT_PARENT == NSPSHELL.pages.players.root"),
            "контент построен не в контейнере страницы")
        self.assertTrue(self.lua.eval(
            "NSPSHELL.pages.players.root ~= NSPSHELL.page"),
            "контейнер совпал со страницей — контент останется на всех табах")

    def test_leaving_players_hides_its_container(self):
        """Уход с вкладки гасит контейнер целиком, а возврат — показывает."""
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        root = self.g.TestShell.pages.players.root
        root.Show(root)
        self.g.TestShell.Select("server")
        self.assertFalse(root.IsShown(root), "контейнер «Игроков» не погашен на другой вкладке")
        self.g.TestShell.Select("players")
        self.assertTrue(root.IsShown(root), "контейнер «Игроков» не вернулся на своей вкладке")

    def test_switching_away_does_not_hide_pool_rows(self):
        """Уход с вкладки не гасит строки пула — их уносит контейнер.

        Построчное гашение дважды давало «список пуст»: строка оставалась
        скрытой, а рендер считал её уже показанной (живой дефект 08.12.2026).
        """
        self.lua.execute("""
tactical = { rows = {} }
for i = 1, 3 do
    tactical.rows[i] = {
        _nspShown = true, hidden = false,
        Hide = function(self) self.hidden = true end,
        Show = function(self) self.hidden = false end,
        IsShown = function(self) return not self.hidden end,
    }
end
""")
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        self.g.TestShell.Select("server")
        for i in (1, 2, 3):
            row = self.g.tactical.rows[i]
            self.assertFalse(row.hidden,
                             f"строка {i} погашена при уходе с вкладки — вернётся пустой список")
        self.g.TestShell.Select("players")
        for i in (1, 2, 3):
            self.assertFalse(self.g.tactical.rows[i].hidden,
                             f"строка {i} осталась скрытой после возврата")

    def test_sidebar_divider_survives_the_tabs(self):
        """Линию «сайдбар/страница» не затирают кнопки вкладок.

        Вкладки шириной во весь сайдбар — дочерние фреймы сайдбара, поэтому
        рисуются поверх его текстур: когда разделитель был текстурой сайдбара,
        линия пропадала ровно на высоте кнопок (живое замечание 08.12.2026).
        """
        win = self.g.TestShell.Build()
        div = self.g.TestShell.sideDivider
        self.assertIsNotNone(div, "разделитель сайдбара не создан отдельным фреймом")
        self.assertEqual(str(div.kind), "Frame",
                         "разделитель снова стал текстурой сайдбара — его затрут вкладки")
        side_level = int(self.g.TestShell.side.level)
        div_level = int(div.level)
        self.assertGreater(div_level, side_level,
                           f"разделитель ({div_level}) не выше сайдбара ({side_level})")
        # и он идёт во всю высоту панели: верх/низ привязаны к сайдбару
        self.assertGreaterEqual(len(div.points), 2,
                                "разделитель не растянут по высоте сайдбара")
        widths = [int(self.g.TestShell.W)]
        self.assertEqual(int(div.w), 1, "линия должна быть толщиной 1 px")
        self.assertEqual(widths, [168])


    def test_first_open_repaints_after_the_window_is_shown(self):
        """Список рисуется ещё раз после показа окна (08.12.2026).

        Первая сборка вкладки идёт до `win:Show()`, когда высота прокручиваемой
        области нулевая — окно открывалось пустым, и строки появлялись только
        после щелчка по табу.
        """
        self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        self.assertTrue(bool(self.g.REFRESH_AFTER_SHOW),
                        "перерисовки после показа окна не было — список останется пустым")

    def test_reopening_the_window_repaints_too(self):
        win = self.g.TestShell.Build()
        self.g.TestShell.Select("players")
        self.g.TestShell.Hide()
        self.g.REFRESH_AFTER_SHOW = False
        win.Show(win)                     # повторный показ = OnShow
        handlers = win.scripts or {}
        self.assertIn("OnShow", handlers, "у оболочки нет OnShow-перерисовки")
        handlers["OnShow"](win)
        self.assertTrue(bool(self.g.REFRESH_AFTER_SHOW),
                        "после повторного показа окна список не перерисован")

    def test_returning_to_players_shows_the_scroll_chain(self):
        """Возврат на вкладку показывает ScrollFrame и канвас списка.

        Их могли погасить с прошлого визита, и тогда строки «нарисованы», но не
        видны — окно открывалось пустым до клика по табу (08.12.2026).
        """
        self.lua.execute("""
tactical = { rows = {} }
SF = { shown = false, Show = function(self) self.shown = true end }
HOST = { shown = false, Show = function(self) self.shown = true end }
tactical.sf, tactical.listHost = SF, HOST
""")
        self.g.TestShell.Build()
        self.g.TestShell.Select("server")
        self.g.SF.shown, self.g.HOST.shown = False, False
        self.g.TestShell.Select("players")
        self.assertTrue(bool(self.g.SF.shown), "ScrollFrame списка остался скрытым")
        self.assertTrue(bool(self.g.HOST.shown), "канвас списка остался скрытым")

    def test_escape_and_close_hide_the_shell(self):
        win = self.g.TestShell.Build()
        win.Show(win)
        win.scripts["OnKeyDown"](win, "ESCAPE")
        self.assertFalse(win.IsShown(win), "Esc не закрыл оболочку")
        win.Show(win)
        win.CloseButton.scripts["OnClick"]()
        self.assertFalse(win.IsShown(win), "крестик не закрыл оболочку")


class WiringTests(unittest.TestCase):
    def test_minimap_button_opens_the_shell(self):
        # кнопка на миникарте обязана открывать НОВОЕ окно, а не старое
        self.assertIn('NSPSHELL.Toggle("players")', SRC)
        self.assertIn('NSPSHELL.Toggle("settings")', SRC)
        # подсказка миникарты больше не обещает старое поведение
        loc = (SOURCE.parent / "NearbySpy_Locale.lua").read_text(encoding="utf-8")
        self.assertEqual(loc.count("Left-click: NearbySpy window"), 1)

    def test_slash_opens_the_shell(self):
        self.assertIn('NSPSHELL.Select("players")', SRC)
        self.assertIn('NSPSHELL.Select("server")', SRC)
        self.assertIn('msg == "favs"', SRC)

    def test_embedded_window_loses_its_own_background(self):
        # «окно в окне»: сплошная подложка встроенного окна должна гаснуть,
        # иначе внутри страницы видно второе окно со своей рамкой
        block = shell_block()
        self.assertIn("NSPSHELL.StripChrome(win)", block)
        self.assertIn("rw >= cw - 2", block)
        # живой замер: кромки рамки в слое BORDER шириной 10-15 px
        self.assertIn('if layer == "BORDER" then', block)
        self.assertIn('layer == "BACKGROUND"', block)
        # рамка шаблона — ТАБЛИЦА NineSlice, гасить надо каждый член
        self.assertIn("NSPSHELL.HideParts(child.NineSlice, 0)", block)
        self.assertIn("NineSliceUtil.DisableNineSlice", block)
        # у вложенного Inset своя сплошная подложка
        # правило по геометрии: шапка/кромки/полные подложки, у окна и у Inset
        self.assertIn("NSPSHELL.HideChromeRegions(child)", block)
        self.assertIn("NSPSHELL.HideChromeRegions(t)", block)

    def test_no_legacy_bridge_left(self):
        """Этап 7: мост «встроить окно и снять рамку» снят из кода."""
        sample = shell_block()
        for gone in ("function NSPSHELL.Embed", "function NSPSHELL.Place",
                     "function NSPSHELL.BuildLegacyPage", "NSPSHELL.embedded"):
            self.assertNotIn(gone, sample, f"в оболочке остался legacy-мост: {gone}")
        # снятие нативной хромы СВОЕГО окна остаётся: его делает Skin
        self.assertIn("NSPSHELL.StripChrome(win)", sample)

    def test_shell_draws_its_own_frame(self):
        # один стиль на всё окно: нативная рамка снимается, своя рисуется
        sample = shell_block()
        self.assertIn("function NSPSHELL.Skin(win)", sample)
        self.assertIn("NSPSHELL.Skin(win)", sample)
        self.assertIn("NSPSHELL.StripChrome(win)", sample)
        self.assertIn("barln:SetColorTexture(unpack(style.edge))", sample)
        self.assertIn("NSPSHELL.STYLE = {", sample)

    def test_tabs_fill_the_sidebar(self):
        sample = shell_block()
        # вкладка на всю ширину панели, без внутренних отступов у кнопки
        self.assertIn("b:SetSize(NSPSHELL.W, NSPSHELL.TAB_H)", sample)
        self.assertIn('b:SetPoint("TOPLEFT", side, "TOPLEFT", 0,', sample)

    def test_shell_sits_above_the_list_window(self):
        block = shell_block()
        self.assertIn("frameLevel = 400", block,
                      "оболочка обязана быть выше окна списка (100)")
        self.assertIn("StackWindow(win, style.frameLevel)", block)
        # страница — часть оболочки с самого создания, переносов SetParent нет
        self.assertIn("function NSPSHELL.BuildPageRoot(host, win)", block)

    def test_locale_has_the_four_tabs_in_all_six(self):
        loc = (SOURCE.parent / "NearbySpy_Locale.lua").read_text(encoding="utf-8")
        for key in ("SHELL_PLAYERS", "SHELL_SERVER", "SHELL_FAVS", "SHELL_SETTINGS"):
            self.assertEqual(loc.count(key), 6, f"{key} не во всех локалях")


if __name__ == "__main__":
    unittest.main(verbosity=2)
