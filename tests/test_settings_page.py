#!/usr/bin/env python3
"""Вкладка «Настройки» как настоящая страница оболочки (этап 4 плана).

Задача: «Настройки» больше не создают отдельное окно 380x412 по центру страницы,
а строятся внутри shell-page, как «Игроки».

Строки настроек уже собираются одной таблицей (`NspSetRows`) и раскладываются
функцией `NspLayRows(parent, y, store, nameSuffix)`, которая умеет работать в
любом родителе: второй хозяин строк (панель в меню модификаций) использует её
именно с суффиксом имени, чтобы у дропдаунов не было duplicate name. Поэтому
странице нужен только собственный контейнер и суффикс.

Проверяется:

  * вкладка «Настройки» строит нативную страницу (никакого NearbySpySettings
    и никакого вызова NspOpenOptions через оболочку);
  * строки раскладываются в контейнер страницы, а не в саму страницу и не в окно;
  * суффикс имени строк на странице не пустой (иначе duplicate name с панелью
    клиента и со старым окном);
  * значения и подписи синхронизируются по тому же хранилищу, что строили строки;
  * уход с вкладки гасит контейнер, возврат — показывает;
  * при отсутствии раскладчика строк вкладка падает на прежний путь (панель
    клиента и обрезанные харнессы не должны ломаться).

Run: python tests/test_settings_page.py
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


PRELUDE = r"""
NSP_CONST = { WIN_W = 880, WIN_H = 800, PREFIX = "" }
LOG = {}
function L(key) return "L:" .. tostring(key) end
function P(msg) LOG[#LOG + 1] = tostring(msg) end
function SolidUnderlay() end
function StackWindow(frame, level) frame.level = level end
function ApplyFont() end
function NspKeyboardPropagate() end
function GetDB() return {} end
function Print() end
SHOWN = {}

function framePool()
    local f = { scripts = {}, shown = false, points = {}, children = {} }
    function f:SetSize(w, h) self.w, self.h = w, h end
    function f:SetWidth(w) self.w = w end
    function f:SetHeight(h) self.h = h end
    function f:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function f:ClearAllPoints() self.points = {} end
    function f:SetAllPoints() self.allPoints = true end
    function f:SetParent(p) self.parent = p end
    function f:GetParent() return self.parent end
    function f:SetFrameStrata(s) self.strata = s end
    function f:SetFrameLevel(l) self.level = l end
    function f:GetFrameLevel() return self.level or 1 end
    function f:GetWidth() return self.w or 0 end
    function f:GetHeight() return self.h or 0 end
    function f:EnableMouse() end
    function f:RegisterForDrag() end
    function f:SetMovable(v) self.movable = v end
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:GetScript(ev) return self.scripts[ev] end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:IsShown() return self.shown end
    function f:EnableKeyboard(v) self.kb = v end
    function f:CreateTexture()
        local t = framePool()
        function t:SetColorTexture() end
        function t:SetTexture() end
        function t:SetAllPoints() end
        return t
    end
    function f:CreateFontString()
        local t = framePool()
        function t:SetText(s) self.text = tostring(s) end
        function t:SetTextColor() end
        function t:SetJustifyH() end
        function t:SetWidth() end
        return t
    end
    return f
end

CREATE_PARENTS = {}
function CreateFrame(kind, name, parent, tpl)
    local f = framePool()
    f.kind, f.name, f.parent0 = kind, name, parent
    CREATE_PARENTS[f] = parent
    if tpl then
        f.TitleText = NewText(f)
        f.CloseButton = framePool()
        f.Inset = framePool()
        f.Bg = framePool()
    end
    if name then _G[name] = f end
    return f
end

function NewText(parent, size)
    local t = framePool()
    t.size = size
    t.parent0 = parent
    function t:SetText(v) self.text = tostring(v) end
    function t:SetTextColor() end
    function t:SetJustifyH() end
    function t:SetWidth() end
    function t:SetShadowOffset() end
    function t:SetShadowColor() end
    return t
end
"""


class SettingsPageTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE + shell_block() + r"""
TestShell = NSPSHELL

-- Заглушки того, что живёт вне блока оболочки в настоящем файле.
function NspBuildPlayersContent(parent) end
function NspPlayersRefresh() end
function ShowWindow() end
function ShowServerWindow()
    local w = CreateFrame("Frame", "NearbySpyServerWindow", nil)
    w:Show()
end
NSP_CARD = { OpenFavorites = function()
    local w = CreateFrame("Frame", "NearbySpyFavWindow", nil)
    w:Show()
end }
OPEN_OPTIONS, LAY_PARENT, LAY_SUFFIX, LAY_STORE, SYNC_STORE, RELABEL_STORE = 0, nil, nil, nil, nil, nil
function NspOpenOptions() OPEN_OPTIONS = OPEN_OPTIONS + 1 end
function NspLayRows(parent, y, store, suffix)
    LAY_PARENT, LAY_SUFFIX, LAY_STORE = parent, suffix, store
    return (y or 0) - 300
end
function NspSyncRowValues(store) SYNC_STORE = store end
function NspRelabelRows(store) RELABEL_STORE = store end
""")
        self.g = self.lua.globals()

    def test_settings_tab_builds_a_native_page(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("settings")
        page = self.g.TestShell.pages.settings
        self.assertIsNotNone(page.root, "у страницы «Настройки» нет своего контейнера")
        self.assertIsNone(self.g.NearbySpySettings,
                          "вкладка всё ещё создаёт отдельное окно настроек")
        self.assertEqual(int(self.g.OPEN_OPTIONS), 0,
                         "вкладка пошла прежним путём (NspOpenOptions) вместо страницы")

    def test_rows_are_laid_into_two_columns_of_the_page(self):
        """Страница настроек занимает всю площадь: галочки слева, списки справа."""
        self.g.TestShell.Build()
        self.g.TestShell.Select("settings")
        page = self.g.TestShell.pages.settings
        self.assertIsNotNone(page.root, "у страницы нет контейнера")
        self.assertTrue(self.lua.eval(
            "NSPSHELL.pages.settings.root ~= NSPSHELL.page"),
            "контейнер совпал со страницей — содержимое останется на всех табах")
        cols = page.columns
        self.assertIsNotNone(cols, "у страницы нет двух колонок")
        n = int(self.lua.eval("function(t) return #t end")(cols))
        self.assertEqual(n, 2, "ожидались две колонки (галочки и списки)")
        self.assertTrue(self.lua.eval(
            "LAY_PARENT ~= nil and (LAY_PARENT == NSPSHELL.pages.settings.columns[1]"
            " or LAY_PARENT == NSPSHELL.pages.settings.columns[2])"),
            "строки разложены не в колонках страницы")
        # оба вида строк (галочки и дропдауны) разложены — вызовов было два
        self.assertTrue(self.lua.eval(
            "NSPSHELL.pages.settings.lastY ~= nil and NSPSHELL.pages.settings.lastY2 ~= nil"),
            "разложен только один вид строк")

    def test_page_uses_the_full_width(self):
        """Колонки делят ширину страницы, а не сидят в полосе 420 px."""
        self.g.TestShell.Build()
        self.g.TestShell.Select("settings")
        page = self.g.TestShell.pages.settings
        root_w = float(self.lua.eval("function() return NSPSHELL.pages.settings.root.w end")())
        col_w = float(self.lua.eval("function() return NSPSHELL.pages.settings.columns[1].w end")())
        self.assertGreater(root_w, 700, f"контейнер не растянут: {root_w}")
        self.assertGreater(col_w, 300, f"колонка слишком узкая: {col_w}")
        # две колонки с зазором почти заполняют ширину
        self.assertGreaterEqual(2 * col_w + 20, root_w - 60,
                                f"колонки не занимают ширину страницы: {2*col_w} из {root_w}")

    def test_rows_get_their_own_name_suffix(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("settings")
        suffix = str(self.g.LAY_SUFFIX or "")
        self.assertTrue(suffix, "у строк страницы нет суффикса имени — будет duplicate name")

    def test_refresh_syncs_the_same_store_that_built_the_rows(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("settings")
        self.assertTrue(self.lua.eval("LAY_STORE ~= nil"), "строки построены без хранилища")
        self.g.TestShell.Select("players")
        self.g.TestShell.Select("settings")
        self.assertTrue(self.lua.eval("SYNC_STORE ~= nil and SYNC_STORE == LAY_STORE"),
                        "при показе значения синхронизируются по чужому хранилищу")
        self.assertTrue(self.lua.eval("RELABEL_STORE ~= nil and RELABEL_STORE == LAY_STORE"),
                        "подписи обновляются по чужому хранилищу")

    def test_leaving_settings_hides_the_container(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("settings")
        root = self.g.TestShell.pages.settings.root
        root.Show(root)
        self.g.TestShell.Select("players")
        self.assertFalse(root.IsShown(root),
                         "контейнер «Настроек» остался видимым на другой вкладке")
        self.g.TestShell.Select("settings")
        self.assertTrue(root.IsShown(root),
                        "контейнер «Настроек» не вернулся на своей вкладке")


class SettingsPageWiringTests(unittest.TestCase):
    """Источник: страница подключается к оболочке с откатом на прежний путь."""

    def test_init_pages_builds_pages_only(self):
        """Этап 7: у вкладок только страницы, ветки «открыть окно» больше нет."""
        start = SRC.index("function NSPSHELL.InitPages()")
        block = SRC[start:SRC.index("function NSPSHELL.HideOtherPages", start)]
        self.assertIn("NSPSHELL.BuildSettingsPage()", block,
                      "InitPages не строит нативную страницу настроек")
        for gone in ("BuildLegacyPage", "NspOpenOptions"):
            self.assertNotIn(gone, block, f"в InitPages остался legacy-путь: {gone}")


if __name__ == "__main__":
    unittest.main()
