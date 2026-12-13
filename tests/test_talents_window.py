"""Окно дерева талантов: рисует ветви по сохранённой строке билда.

Проверяем поведение, а не текст исходника: срез окна исполняется в Lua 5.1 с
заглушками клиентских API, поэтому тест ловит «нарисовали пусто», «ранг не тот»,
«взятый узел не подсвечен» и «открыли по записи без билда».

Данные берём настоящие (NearbySpy_TalentsData.lua — снимок с клиента), строку
билда — настоящую: тот билд друида, который сверяли с окном талантов игры.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]

STUB = """
UIParent = {}
_created = 0
function CreateFrame(kind, name, parent)
    _created = _created + 1
    local f = {
        _kind = kind, _scripts = {}, _points = {}, _children = {},
        Show = function(self) self._shown = true end,
        Hide = function(self) self._shown = false end,
        IsShown = function(self) return self._shown ~= false end,
        SetShown = function(self, v) self._shown = v and true or false end,
        SetSize = function(self, w, h) self._w, self._h = w, h end,
        GetWidth = function(self) return self._w or 0 end,
        GetHeight = function(self) return self._h or 0 end,
        GetPoint = function(self) return unpack(self._points[1] or {}) end,
        SetPoint = function(self, ...) self._points[#self._points + 1] = {...} end,
        SetAllPoints = function(self) end,
        SetScript = function(self, ev, fn) self._scripts[ev] = fn end,
        EnableMouse = function(self) end,
        SetMovable = function(self) end,
        RegisterForDrag = function(self) end,
        SetFrameStrata = function(self) end,
        CreateTexture = function(self)
            return { SetTexture = function(_, t) return t end,
                     SetColorTexture = function(self2, r, g, b, a) self2._color = {r, g, b, a} end,
                     SetPoint = function() end, SetAllPoints = function() end,
                     SetDesaturated = function(self2, v) self2._desat = v end,
                     SetAlpha = function(self2, v) self2._alpha = v end }
        end,
        CreateFontString = function(self)
            return { SetPoint = function() end, SetText = function(self2, t) self2._text = t end,
                     SetTextColor = function(self2, r, g, b) self2._color = {r, g, b} end }
        end,
    }
    if parent and parent._children then parent._children[#parent._children + 1] = f end
    return f
end
GameFontNormal, GameFontNormalSmall, GameFontNormalLarge, GameFontDisableSmall = 1, 1, 1, 1
function GetLocale() return "ruRU" end
function GetSpellTexture(id) return "spell_" .. tostring(id) end
GameTooltip = { SetOwner = function() end, AddLine = function(self, t) self._last = t end,
                Show = function() end, Hide = function() end }
C_Timer = { After = function(_, fn) fn() end }
function CreateFont() return {} end
"""



def children(parent, key):
    """Дети фрейма по индексам: итерация Lua-таблицы в Python даёт ключи."""
    tbl = parent[key]
    return [tbl[i] for i in range(1, len(tbl) + 1)]


class TalentWindowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.base = {}
        for name in ("NearbySpy_TalentsData.lua", "NearbySpy_Talents.lua", "NearbySpy_TalentsUI.lua"):
            cls.base[name] = (ADDON / name).read_text(encoding="utf-8")

    def open_window(self, rec):
        """rec — Lua-таблица: питоновский dict в Lua приходит userdata, и окно
        справедливо откажет ему «no record»."""
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(STUB)
        lua.execute(self.base["NearbySpy_TalentsData.lua"])
        lua.execute(self.base["NearbySpy_Talents.lua"])
        lua.execute(self.base["NearbySpy_TalentsUI.lua"])
        ui = lua.globals().NSP_TALENTUI
        rec = lua.table_from({"name": rec["name"], "class": rec.get("class", "DRUID"),
                              "gear": lua.table_from({"imp": rec["gear"]["imp"]})})
        ok, res = lua.execute("return function(r) return NSP_TALENTUI.Show(r) end")(rec)
        return lua, ui, bool(ok), res

    def record(self, imp):
        return {"name": "Волк", "class": "DRUID", "gear": {"imp": imp}}

    DRUID_BUILD = "CwcBpUhv2/yOLN4UI7kXaviD2CAgHAAghLYAA4DA"

    def test_window_is_anchored_to_the_screen(self):
        """Без якоря фрейм существует, но невидим — это и был баг «не открывается»."""
        lua, ui, ok, res = self.open_window(self.record(self.DRUID_BUILD))
        self.assertTrue(ok)
        win = ui.Window()
        self.assertTrue(len(win["_points"]) >= 1, "окно создано без единой точки привязки")
        self.assertTrue(res["anchored"], "Show сообщает окно без якоря")

    def test_window_opens_and_draws_the_branch_cells(self):
        lua, ui, ok, res = self.open_window(self.record(self.DRUID_BUILD))
        self.assertTrue(ok, "окно не открылось: %r" % (res,))
        win = ui.Window and ui.Window() or None
        self.assertIsNotNone(win, "окно не создано")
        trees = children(win, "trees")
        self.assertEqual(3, len(trees), "должно быть три ветви")
        cells = sum(len(children(t, "_children")) for t in trees)
        self.assertGreater(cells, 40, "узлов нарисовано подозрительно мало: %d" % cells)

    def test_bought_nodes_show_rank_and_gold_border(self):
        lua, ui, ok, res = self.open_window(self.record(self.DRUID_BUILD))
        self.assertTrue(ok)
        win = ui.Window()
        labelled = []
        for tree in children(win, "trees"):
            for btn in children(tree, "_children"):
                text = btn["rankText"]["_text"]
                if text and text != "":
                    labelled.append((text, btn["border"]["_color"]))
        # порядок обхода — раскладка дерева, а не поток билда: сравниваем набор
        self.assertEqual(sorted(["1/5", "5/5", "2/3", "2/2", "3/5"]),
                         sorted([t for t, _ in labelled]),
                         "ранги взятых узлов не совпали")
        # те же 13 очков, что в окне талантов игры: 1+5+2+2+3
        self.assertEqual(13, sum(int(t.split("/")[0]) for t, _ in labelled))
        for _text, color in labelled:
            self.assertAlmostEqual(1.0, color[1], places=2, msg="рамка взяточного узла не золотая")

    def test_unbought_nodes_are_dimmed_without_rank(self):
        lua, ui, ok, res = self.open_window(self.record(self.DRUID_BUILD))
        self.assertTrue(ok)
        win = ui.Window()
        dimmed = 0
        for tree in children(win, "trees"):
            for btn in children(tree, "_children"):
                if not btn["rankText"]["_text"] or btn["rankText"]["_text"] == "":
                    self.assertTrue(btn["icon"]["_desat"], "невзятый узел не притушен")
                    dimmed += 1
        self.assertGreater(dimmed, 20, "невзятых узлов должно быть много")

    def test_record_without_build_does_not_open_a_window(self):
        lua, ui, ok, res = self.open_window({"name": "Безбилд", "gear": {"imp": ""}})
        self.assertFalse(ok, "открыли окно по записи без билда")
        self.assertEqual("no build", str(res))

    def test_unknown_build_is_reported_not_silent(self):
        lua, ui, ok, res = self.open_window(self.record("AAAAAAAAAAAAAAAA"))
        # строка валидного алфавита, но не наш билд: окно не открывается, причина — словами
        self.assertFalse(ok)
        self.assertIn(str(res), ("undecoded", "no build"))

    def test_tooltip_names_the_node_and_rank(self):
        lua, ui, ok, res = self.open_window(self.record(self.DRUID_BUILD))
        self.assertTrue(ok)
        win = ui.Window()
        btn = None
        for tree in children(win, "trees"):
            for candidate in children(tree, "_children"):
                if candidate["rankText"]["_text"] not in (None, ""):
                    btn = candidate
                    break
            if btn: break
        self.assertIsNotNone(btn, "не нашли взятого узла")
        btn["_scripts"]["OnEnter"](btn)
        self.assertTrue(GameTooltipText(lua).endswith("/5") or "/" in GameTooltipText(lua),
                        "в подсказке нет ранга: %r" % GameTooltipText(lua))


def GameTooltipText(lua):
    """В заглушке AddLine запоминает только последнюю строку, поэтому читаем её."""
    return str(lua.globals().GameTooltip._last or "")


if __name__ == "__main__":
    unittest.main()
