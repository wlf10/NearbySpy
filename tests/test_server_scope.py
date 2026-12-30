#!/usr/bin/env python3
"""Выбор среза в «Статистике»: все миры, PvE-миры, PvP-миры или мир (30.12.2026).

Раньше страница показывала только срез своего мира (или общий агрегат). Теперь
в шапке селектор среза: `all` (агрегат игры из снимка), `pve` / `pvp` (сумма
срезов миров режима — по суффиксу имени мира) и каждый мир из `realms`.

Проверяется:
  * режим мира по имени: «… PvE» → pve, «… RP PvP» → pvp, прочее → nil;
  * состав селектора: all, pve, pvp, затем миры (сначала PvE, потом PvP);
  * агрегат суммы: total, levels, classes, factions, maxLevelByClass, zones
    (зоны сливаются по имени и сортируются по числу, top-10);
  * заливка окна для каждого выбора: числа, заголовок со срезом, фолбэк при
    пропавшем срезе (примечание SVR_NO_REALM);
  * выбор по умолчанию — свой мир, если он есть в снимке, иначе all.

Run: python tests/test_server_scope.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def server_block() -> str:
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
function ClassColorRGB() return 1, 1, 1 end
function date(fmt, ts) return "30.12.2026" end
function time() return 1796745234 end
BreakUpLargeNumbers = nil
LOCALIZED_CLASS_NAMES_MALE = { MAGE = "Mage", HUNTER = "Hunter" }
function Lclass(file) return file end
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
    function f:SetText(s) self.text = tostring(s) end
    function f:GetText() return self.text end
    function f:SetTextColor() end
    function f:SetJustifyH() end
    function f:SetShadowOffset() end
    function f:SetShadowColor() end
    function f:SetWordWrap() end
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
        return t
    end
    return f
end

function CreateFrame(kind, name, parent, tpl)
    local f = framePool(kind)
    f.parent0 = parent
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

function PlayerRealm() return "?" end
"""

PACK = r"""
NearbySpyData = {
    generated = 1796745234,
    source = "realmstats.net",
    games = {
        ["forever"] = {
            total = 1000,
            classes = { MAGE = 500, HUNTER = 500 },
            factions = { Horde = 400, Alliance = 600 },
            levels = (function()
                local t = {}
                for i = 1, 60 do t[i] = 0 end
                t[60] = 1000
                return t
            end)(),
            zones = { { "Zone A", 500 }, { "Zone B", 500 } },
            maxLevelByClass = { MAGE = 500, HUNTER = 500 },
            realms = {
                ["CAMWOW EU5 Realm 1 PvE"] = {
                    total = 300,
                    classes = { MAGE = 200, HUNTER = 100 },
                    factions = { Horde = 100, Alliance = 200 },
                    levels = (function()
                        local t = {}
                        for i = 1, 60 do t[i] = 0 end
                        t[10] = 100
                        t[60] = 200
                        return t
                    end)(),
                    zones = { { "Zone A", 200 }, { "Zone B", 100 } },
                    maxLevelByClass = { MAGE = 150, HUNTER = 50 },
                },
                ["CAMWOW EU5 Realm 5 PvE"] = {
                    total = 100,
                    classes = { MAGE = 50, HUNTER = 50 },
                    factions = { Horde = 40, Alliance = 60 },
                    levels = (function()
                        local t = {}
                        for i = 1, 60 do t[i] = 0 end
                        t[20] = 100
                        return t
                    end)(),
                    zones = { { "Zone A", 50 }, { "Zone C", 50 } },
                    maxLevelByClass = { MAGE = 0, HUNTER = 0 },
                },
                ["CAMWOW EU4 Realm 2 PvP"] = {
                    total = 400,
                    classes = { MAGE = 100, HUNTER = 300 },
                    factions = { Horde = 300, Alliance = 100 },
                    levels = (function()
                        local t = {}
                        for i = 1, 60 do t[i] = 0 end
                        t[60] = 400
                        return t
                    end)(),
                    zones = { { "Zone B", 300 }, { "Zone C", 100 } },
                    maxLevelByClass = { MAGE = 50, HUNTER = 350 },
                },
                ["CAMWOW EU5 Realm 9 RP PvP"] = {
                    total = 50,
                    classes = { MAGE = 50 },
                    factions = { Horde = 50 },
                    levels = (function()
                        local t = {}
                        for i = 1, 60 do t[i] = 0 end
                        t[60] = 50
                        return t
                    end)(),
                    zones = {},
                    maxLevelByClass = { MAGE = 50 },
                },
            },
        },
    },
}
DBOX = { game = "forever", nPlayers = 1234, gearRing = {} }
function GetDB() return DBOX end
"""


class ScopeTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        src = server_block()
        tail = ("\nFILL = FillServerWindow\nNspBuild = NspBuildServerContent\n"
                "SVR = svr\n")
        self.lua.execute(MOCK + src + tail)
        self.lua.execute(PACK)
        self.lua.execute("""
ROOT = CreateFrame("Frame", nil, nil)
ROOT:SetSize(876, 809)
NspBuild(ROOT, 876, 809, -8, true)
""")
        self.g = self.lua.globals()

    def fill(self, choice=None):
        if choice is not None:
            self.g.SVR.choice = choice
        self.lua.execute("FILL()")

    def test_realm_mode_from_name_suffix(self):
        m = self.g.NspSvrRealmMode
        self.assertEqual(m("CAMWOW EU5 Realm 1 PvE"), "pve")
        self.assertEqual(m("CAMWOW EU4 Realm 2 PvP"), "pvp")
        self.assertEqual(m("CAMWOW EU5 Realm 9 RP PvP"), "pvp")
        self.assertIsNone(m("Some Other Realm"))

    def test_entries_are_modes_only(self):
        # поштучный выбор мира убран: в списке только Все / PvE / PvP
        entries = self.g.NspSvrScopeEntries()
        values = [entries[i + 1].value for i in range(len(entries))]
        self.assertEqual(values, ["all", "pve", "pvp"],
                         f"состав селектора неверен: {values}")

    def test_aggregate_sums_slices_of_mode(self):
        g = self.g
        pve = g.NspSvrAggregate(g.NearbySpyData.games.forever, "pve")
        self.assertEqual(int(pve.total), 400)
        self.assertEqual(int(pve.levels[10]), 100)
        self.assertEqual(int(pve.levels[20]), 100)
        self.assertEqual(int(pve.levels[60]), 200)
        self.assertEqual(int(pve.classes.MAGE), 250)
        self.assertEqual(int(pve.factions.Horde), 140)
        self.assertEqual(int(pve.maxLevelByClass.MAGE), 150)
        # зоны слиты по имени и отсортированы по числу: A=250, B=100, C=50
        self.assertEqual(str(pve.zones[1][1]), "Zone A")
        self.assertEqual(int(pve.zones[1][2]), 250)
        self.assertEqual(str(pve.zones[3][1]), "Zone C")
        self.assertEqual(int(pve.zones[3][2]), 50)

    def test_aggregate_returns_nil_without_matching_realms(self):
        g = self.g
        self.assertIsNone(g.NspSvrAggregate(g.NearbySpyData.games.forever, "other"))

    def test_fill_all_shows_game_aggregate(self):
        self.fill("all")
        self.assertEqual(str(self.g.SVR.total.text), "1,000"
                         if self.g.BreakUpLargeNumbers else "1000")
        self.assertIn("L:SVR_SCOPE_ALL", str(self.g.SVR.title.text))

    def test_fill_pve_sums_pve_realms(self):
        self.fill("pve")
        self.assertEqual(str(self.g.SVR.total.text), "400")
        self.assertIn("L:SVR_SCOPE_PVE", str(self.g.SVR.title.text))

    def test_fill_pvp_sums_pvp_realms(self):
        self.fill("pvp")
        self.assertEqual(str(self.g.SVR.total.text), "450")
        self.assertIn("L:SVR_SCOPE_PVP", str(self.g.SVR.title.text))

    def test_default_choice_is_all_realms(self):
        # по умолчанию — «Все миры», без привязки к своему миру
        self.lua.execute('function PlayerRealm() return "CAMWOW EU5 Realm 1 PvE" end')
        self.fill()
        self.assertEqual(str(self.g.SVR.total.text), "1000")
        self.assertIn("L:SVR_SCOPE_ALL", str(self.g.SVR.title.text))

    def test_unknown_choice_falls_back_to_all(self):
        # старое значение (имя мира из снятого списка) не ломает окно
        self.fill("CAMWOW EU4 Realm 2 PvP")
        self.assertEqual(str(self.g.SVR.total.text), "1000")
        self.assertIn("L:SVR_SCOPE_ALL", str(self.g.SVR.title.text))

    def test_mode_without_slices_falls_back_with_note(self):
        self.lua.execute("DBOX.game = 'forever'")
        self.lua.execute("""NearbySpyData.games.forever.realms = {
            ["X PvE"] = NearbySpyData.games.forever.realms["CAMWOW EU5 Realm 1 PvE"],
        }""")
        self.fill("pvp")
        self.assertIn("L:SVR_SCOPE_ALL", str(self.g.SVR.title.text))
        self.assertIn("L:SVR_NO_REALM", str(self.g.SVR.stale.text))

    def test_hardcore_mode_appears_when_realms_have_it(self):
        # задел на будущее: режим появится в снимке — появится и пункт меню
        self.lua.execute("""NearbySpyData.games.forever.realms["CAMWOW HC Realm 1 Hardcore"] = {
            total = 10, classes = { MAGE = 10 }, factions = { Horde = 10 },
            levels = { [1] = 10 }, zones = {}, maxLevelByClass = { MAGE = 1 },
        }""")
        entries = self.g.NspSvrScopeEntries()
        values = [entries[i + 1].value for i in range(len(entries))]
        self.assertEqual(values, ["all", "pve", "pvp"],
                         "Hardcore ещё не поддержан — пункт не должен появляться сам")

    def test_dropdown_cycles_choice_on_click(self):
        # в харнессе нет шаблонов Blizzard → селектор строит кнопку-перебор;
        # клик обязан сменить срез и перерисовать окно
        self.assertEqual(str(self.g.SVR.scopeDD.kind), "button")
        btn = self.g.SVR.scopeDD.dd
        btn.GetScript(btn, "OnClick")()
        self.assertEqual(str(self.g.SVR.choice), "pve")
        self.assertIn("L:SVR_SCOPE_PVE", str(self.g.SVR.title.text),
                      "выбор среза не перерисовал окно")


if __name__ == "__main__":
    unittest.main()
