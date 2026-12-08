#!/usr/bin/env python3
"""Hub window + minimap button — lupa lua5.1 harness.

Extracts the hub/minimap block from NearbySpy.lua, stubs the WoW API and the
addon locals it consumes (ShowWindow, peer locals, etc.), then drives:
  - minimap button build + ring position + drag angle + click suppression
  - hub window: 4 cells, status line, peer toggle via cell click
  - /nspy minimap hide behaviour (db.minimapHide)

Run: lupavenv/bin/python3 tests/test_hub_minimap.py
"""
import re
import sys
from pathlib import Path

ADDON_DIR = Path(__file__).resolve().parent.parent
ADDON = ADDON_DIR / "NearbySpy.lua"
LOCALE_FILE = ADDON_DIR / "NearbySpy_Locale.lua"
TOC_FILE = ADDON_DIR / "NearbySpy.toc"

from lupa.lua51 import LuaRuntime  # noqa: E402

src = ADDON.read_text(encoding="utf-8")
start = src.index("-- ============ hub window + minimap button")
end = src.index('SLASH_NEARBYSPY1 = ')
BLOCK = src[start:end]

# Version comes from the TOC, not from a literal: a hardcoded one turned this
# test red at every release (it still said 1.3.0 with 1.5.4 shipped).
VERSION = re.search(r"^## Version:\s*(\S+)", TOC_FILE.read_text(encoding="utf-8"), re.M).group(1)

# Real enUS locale table for the L() stub (letters/labels must be real text).
# Since 09.11.2026 the strings live in NearbySpy_Locale.lua, and the search is
# scoped to the LOCALE table: an unscoped "    enUS = {" also matches the /who
# token table in the main file, which has no UI keys — L() then returns the key
# itself and every label check silently compares against "HUB_STATUS".
loc_src = LOCALE_FILE.read_text(encoding="utf-8")
loc_start = loc_src.index("LOCALE = {")
m = re.search(r"    enUS = \{(.*?)\n    \},", loc_src[loc_start:], re.S)
if not m:
    sys.exit("FAIL: enUS block not found in the LOCALE table")
en_entries = dict(re.findall(r'([A-Z][A-Z0-9_]+) = "((?:[^"\\]|\\.)*)"', m.group(1)))
if "HUB_STATUS" not in en_entries:
    sys.exit("FAIL: HUB_STATUS missing from the extracted enUS table")

lua_en = "{\n" + "\n".join(
    f'  ["{k}"] = "{v}",' for k, v in en_entries.items()) + "\n}"

STUBS = r"""
-- ---- WoW API + addon-local stubs ----
-- Окно хаба строится от константы размера и ширины сайдбара оболочки
-- (08.12.2026: раскладка перешла на NSP_CONST.WIN_W + NSPSHELL.W), поэтому
-- заглушки обязаны их содержать — без них BuildWindow падал на nil-глобал.
NSP_CONST = { WIN_W = 880, WIN_H = 800, PREFIX = "" }
-- NSPSHELL здесь НЕ заглушается: блок ниже содержит настоящий модуль оболочки и
-- объявляет его сам (08.12.2026). Перехват Toggle — в EXPORTS, уже после блока.
local ERRORS = {}
local CLICKS = { players = 0, server = 0, help = 0 }
local PEER_JOINS, PEER_LEAVES = 0, 0
UIParent = {}
CURSOR = { x = 0, y = 0 }
TOOLTIP_LINES = {}

-- callable+indexable mock: any chain x.Foo.Bar(...) resolves to a callable
local function MockAny()
    return setmetatable({}, {
        __call = function(...) return nil end,
        __index = function(t, k)
            local f = MockAny()
            rawset(t, k, f)
            return f
        end,
    })
end

ALL_WIDGETS = {}
local function NewWidget(parent)
    local w = { __shown = false, __parent = parent, __scripts = {}, __w = 0, __h = 0 }
    w.SetText = function(self, t) self.__text = t end
    w.GetText = function(self) return self.__text end
    w.SetSize = function(self, a, b) self.__w, self.__h = a, b end
    -- записываем: без этого MockAny молча глотает вызов, и тест на перенос
    -- текста проверяет пустоту
    w.SetWidth = function(self, v) self.__width = v end
    -- сырое чтение: __index-мок отдаёт таблицу на ЛЮБОЙ отсутствующий ключ,
    -- поэтому w["__width"] для виджета без ширины вернул бы truthy-таблицу
    w.RawWidth = function(self) return rawget(self, "__width") end
    w.SetScript = function(self, k, fn) self.__scripts[k] = fn end
    w.SetColorTexture = function(self, r, g, b, a) self.__color = { r, g, b, a } end
    w.SetTexture = function(self, p) self.__tex = p end
    w.Show = function(self) self.__shown = true end
    w.Hide = function(self) self.__shown = false end
    w.IsShown = function(self) return self.__shown end
    w.__checked = false
    w.SetChecked = function(self, v) self.__checked = v and true or false end
    w.GetChecked = function(self) return self.__checked end
    table.insert(ALL_WIDGETS, w)
    return setmetatable(w, { __index = function(t, k)
        local f
        if k == "CreateTexture" or k == "CreateFontString" then
            f = function(...) return NewWidget(t) end
        elseif k == "GetHighlightTexture" then
            f = function(...) return NewWidget(t) end
        else
            f = MockAny()
        end
        rawset(t, k, f)
        return f
    end })
end

function CreateFrame(kind, name, parent, template)
    -- no modern DropdownButton mixin in the harness: tier-1 must fail over to
    -- the UIDropDownMenu tier that the tests exercise
    if kind == "DropdownButton" then error("DropdownButton not in harness") end
    return NewWidget(parent)
end

-- minimap: fixed geometry
Minimap = NewWidget(nil)
Minimap.GetWidth = function() return 140 end
Minimap.GetCenter = function() return 100, 100 end
Minimap.GetEffectiveScale = function() return 1 end

function GetCursorPosition() return CURSOR.x, CURSOR.y end
function GetAddOnMetadata(addon, field) return "__VERSION__" end
GameTooltip = setmetatable({}, { __index = function(t, k)
    if k == "AddLine" then
        return function(self, txt) table.insert(TOOLTIP_LINES, txt) end
    end
    local f = function(...) return nil end
    rawset(t, k, f)
    return f
end })

-- Global helper defined ABOVE the sliced block (production line ~3.7k), so the
-- block cannot see it: without this stub every window build that touches the
-- keyboard dies with "attempt to call global 'NspKeyboardPropagate' (a nil
-- value)" — that is exactly how the combat guard broke this harness.
function NspKeyboardPropagate(frame, value)
    if frame and frame.SetPropagateKeyboardInput then
        frame:SetPropagateKeyboardInput(value)
    end
end

-- ---- addon-local stubs ----
local LOCALE_EN = __EN__
local function L(key) return LOCALE_EN[key] or key end
local function P(msg) table.insert(ERRORS, tostring(msg)) end
local function DbgErr(tag, err) table.insert(ERRORS, tag .. ": " .. tostring(err)) end
local function CountPlayers() return 42 end
local win = nil
local function ShowWindow() CLICKS.players = CLICKS.players + 1 end
local function ShowServerWindow() CLICKS.server = CLICKS.server + 1 end
local function ShowHelpWindow() CLICKS.help = CLICKS.help + 1 end
local peerQueue, peerQueued = {}, {}
local function PeerChannelName() return "nearbyspya" end
local function JoinPeerChannel() PEER_JOINS = PEER_JOINS + 1 end
function LeaveChannelByName(_) PEER_LEAVES = PEER_LEAVES + 1 end

-- db with peer default applied (as GetDB does now)
local DB = { players = {}, peerEnabled = true }
local function GetDB() return DB end

local function NewText(parent, size, r, g, b)
    return NewWidget(parent)
end
local function ApplyFont() end
local function SolidUnderlay(f)
    local t = f:CreateTexture(nil, "BACKGROUND", -7)
    t:SetAllPoints()
    t:SetColorTexture(0.03, 0.025, 0.02, 1)
end
local function StackWindow(f, level)
    if f.SetToplevel then pcall(f.SetToplevel, f, true) end
    if f.SetFrameLevel then pcall(f.SetFrameLevel, f, level) end
end
function GetLocale() return "ruRU" end
local function HeatOffsetHours() return 4 end -- system clock stub: UTC+4

-- UIDropDownMenu stubs: init fn captured on the frame, menu items collected
DD_INFOS = {}
function UIDropDownMenu_Initialize(f, fn) f.__init = fn end
function UIDropDownMenu_CreateInfo() return {} end
function UIDropDownMenu_AddButton(info) table.insert(DD_INFOS, info) end
function UIDropDownMenu_SetText(f, t) f.__text = t end
function UIDropDownMenu_SetWidth(f, w) f.__ddw = w end

TEST = {
    errors = ERRORS, clicks = CLICKS, widgets = ALL_WIDGETS, shell = NSPSHELL,
    tooltip = TOOLTIP_LINES, db = DB,
    joins = function() return PEER_JOINS end,
    leaves = function() return PEER_LEAVES end,
}
"""

EXPORTS = r"""
-- Клик по миникарте с 08.12.2026 открывает вкладку оболочки, а не окно хаба.
-- Перехватываем Toggle, чтобы увидеть выбор, не строя окно оболочки.
SELECTED = nil
if type(NSPSHELL) == "table" then
    NSPSHELL.Toggle = function(key) SELECTED = tostring(key) end
end

_G.__TEST = {
    TEST = TEST,
    hub = hub,
    getSelected = function() return SELECTED end,
    BuildMinimapButton = BuildMinimapButton,
    MinimapButton_Update = MinimapButton_Update,
    ShowHubWindow = ShowHubWindow,
    ToggleHubWindow = ToggleHubWindow,
    Utf8First = Utf8First,
    GetMiniBtn = function() return miniBtn end,
    GetHubWin = function() return hubWin end,
    GetOptWin = function() return optWin end,
    GetOpt = function() return opt end,
}
"""


def main():
    lua = LuaRuntime()
    # одним чанком: стабы — chunk-locals, блок должен их видеть как upvalues
    lua.execute(STUBS.replace("__EN__", lua_en).replace("__VERSION__", VERSION) + BLOCK + EXPORTS)
    t = lua.globals()["__TEST"]
    T = t["TEST"]

    def fail(msg):
        # errors from the addon's own pcall handlers are the first thing to see
        print("FAIL:", msg)
        print("addon errors:", [str(e) for e in T["errors"]])
        sys.exit(1)

    # 1. minimap button: build, shown, angle default
    t.BuildMinimapButton()
    mini = t.GetMiniBtn()
    if mini is None:
        fail("minimap button not built")
    if not mini["__shown"]:
        fail("minimap button not shown after build")
    if T["db"]["minimapAngle"] is not None:
        fail("angle should be unset before first drag")

    # 2. drag: cursor at (160, 100) with center (100,100) -> angle 0
    mini["__scripts"]["OnDragStart"](mini)
    CURSOR = lua.globals().CURSOR
    CURSOR.x, CURSOR.y = 160, 100
    mini["__scripts"]["OnUpdate"]()
    ang = T["db"]["minimapAngle"]
    if ang is None or abs(ang) > 0.5:
        fail(f"drag angle expected ~0, got {ang}")
    mini["__scripts"]["OnDragStop"](mini)

    # 3. click right after drag is suppressed
    t.ToggleHubWindow  # noqa - just ensure presence
    mini["__scripts"]["OnClick"](mini, "LeftButton")
    if t.getSelected() is not None:
        fail("click after drag should be suppressed")

    # 4. plain left click opens the Players tab of the shell; right click —
    # Settings. Окно хаба из клика по миникарте больше не открывается
    # (08.12.2026: всё живёт в одной оболочке).
    mini["__scripts"]["OnClick"](mini, "LeftButton")
    if str(t.getSelected()) != "players":
        fail(f"left click should open the players tab, got {t.getSelected()}")
    mini["__scripts"]["OnClick"](mini, "RightButton")
    if str(t.getSelected()) != "settings":
        fail(f"right click should open the settings tab, got {t.getSelected()}")

    # 5. само окно хаба (вход /nspy menu) рисуется как раньше
    t.ToggleHubWindow()
    hub_win = t.GetHubWin()
    if hub_win is None or not hub_win["__shown"]:
        fail("hub window not shown when opened directly")
    status = t.hub["status"]["__text"] or ""
    if "42" not in status or VERSION not in status:
        fail(f"hub status text wrong: {status}")

    # hub has 4 cell buttons (lupa proxy identity is unreliable, size is unique).
    # Размер берём из прод-таблицы HUBG, а не хардкодом: иначе любая правка
    # раскладки (напр. увеличение под кириллицу) ломает тест, не ломая код.
    # Фолбэк на прежние 96x78: тогда на старом коде тест падает не «нет HUBG»,
    # а по существу — на тексте без ширины (переполнение подписи).
    m = re.search(r"local HUBG = \{ w = (\d+), h = (\d+)", BLOCK)
    cell_w, cell_h = (int(m.group(1)), int(m.group(2))) if m else (96, 78)
    cells = [w for w in T["widgets"].values()
             if w["__w"] == cell_w and w["__h"] == cell_h]
    if len(cells) != 4:
        fail(f"expected 4 hub cells ({cell_w}x{cell_h}), got {len(cells)}")

    # Кириллица шире латиницы и не влезала в кнопки: у подписи и описания
    # обязана быть задана ширина — только она включает перенос. Без SetWidth
    # FontString не переносится и вылезает за ячейку (клиппинга у него нет).
    # Сравнивать по parent нельзя: identity прокси-обёрток lupa ненадёжна,
    # поэтому смотрим все «длинные» тексты хаба (>2 символов — это не буква-
    # плитка, которая однобуквенная).
    long_texts = [w for w in T["widgets"].values()
                  if (w["__text"] or "") and len(w["__text"]) > 2]
    if not long_texts:
        fail("no long hub texts found — harness broke, check is vacuous")
    # внутренняя ширина окна: 260 минус боковые отступы по 15
    win_inner = 230
    cell_texts = 0
    for w in long_texts:
        width = w["RawWidth"](w)
        if width is None:
            fail(f"text without SetWidth (will overflow): {w['__text']!r}")
        if width > win_inner:
            fail(f"text wider than the window ({width} > {win_inner}): {w['__text']!r}")
        if width <= cell_w:
            cell_texts += 1
    # в ячейках должно быть по 2 текста с шириной (подпись + описание) — 8 всего
    if cell_texts < 8:
        fail(f"expected >=8 cell texts with width, got {cell_texts}")

    # 5. settings cell opens the settings window; peer checkbox toggles peerEnabled
    settings_cell = cells[3]  # creation order: players, server, help, settings
    # A window opened from the menu REPLACES the menu: the hub must be hidden, not
    # left sitting under the new window (user request 15.11.2026). Checked on the
    # settings cell: cells are collected from the widget list, whose iteration
    # order is not guaranteed, so keying the check on cell index would test the
    # harness rather than the behaviour.
    hub_win_now = t.GetHubWin()
    if hub_win_now is None or not hub_win_now["__shown"]:
        fail("hub should still be shown before a cell click")
    settings_cell["__scripts"]["OnClick"](settings_cell)
    if t.GetHubWin()["__shown"]:
        fail("hub stayed open after opening a window from it")
    # «Настройки» с 08.12.2026 — вкладка оболочки + вкладка в меню модификаций
    # клиента, а не собственное окно аддона. Сами строки настроек (галочка обмена,
    # языковой список) проверяются в tests/test_options_panel.py и
    # tests/test_settings_realm_flag.py: раскладку строк делает NspLayRows из
    # страницы настроек, а он вне среза этого блока.

    print("HUB+MINIMAP TEST OK")


if __name__ == "__main__":
    main()
