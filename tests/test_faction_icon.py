"""Faction crest in the player list (Alliance/Horde), Lua 5.1 harness.

The row already carries a class icon; the faction crest is a SECOND, narrower
column between it and the name. Two things can break silently and neither is
visible in a green compile:

  - the column is reserved only for rows that HAVE a faction → rows jump by
    16px from record to record while scrolling;
  - a recycled row keeps the previous player's crest, because the texture is
    cached by value and "Horde" after "Horde" never redraws.

The crest itself comes from the client: the atlas names below are the ones the
client's own TargetFrame.lua / PartyMemberFrame.lua pass to SetAtlas. The older
texture path is only a fallback, and SetAtlas owns the tex coords — resetting
them after a successful SetAtlas would crop the wrong part of the sheet.

Run: lupavenv/bin/python3 tests/test_faction_icon.py
"""

from pathlib import Path
import re
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import CONST_PRELUDE, LOCALE_FILE

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"

ALLIANCE_ATLAS = "UI-HUD-UnitFrame-Player-PVP-AllianceIcon"
HORDE_ATLAS = "UI-HUD-UnitFrame-Player-PVP-HordeIcon"
HORDE_TEX = "Interface\\TargetingFrame\\UI-PVP-Horde"
ALLIANCE_FALLBACK = "Interface\\TargetingFrame\\UI-PVP-Alliance"


def const(name):
    """NSP_CONST.<name> from the locale file (same reader as the geometry test)."""
    src = LOCALE_FILE.read_text(encoding="utf-8")
    m = re.search(r"\b%s\s*=\s*(-?\d+(?:\.\d+)?)\s*," % name, src)
    if not m:
        raise AssertionError("NSP_CONST.%s не найдена" % name)
    raw = m.group(1)
    return float(raw) if "." in raw else int(raw)


def faction_source() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("function TacticalFactionIcon(texture, faction)")
    end = src.index("-- Compact realm tag for the list", start)
    return src[start:end]


def row_source() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("local function TacticalRow(parent, index)")
    end = src.index("local function TacticalRows()", start)
    return src[start:end]


TEXTURE_STUB = r"""
-- Texture stub: records what was asked of it, in the order that matters.
function NewTex(opts)
    local t = { calls = {} }
    local function note(name) t.calls[#t.calls + 1] = name end
    t.SetSize = function(self, w, h) note("SetSize"); self.size = { w, h } end
    t.SetVertexColor = function(self) note("SetVertexColor") end
    t.Show = function(self) self.shown = true; note("Show") end
    t.Hide = function(self) self.shown = false; note("Hide") end
    if not opts or opts.atlas ~= "missing" then
        t.SetAtlas = function(self, a, useSize)
            note("SetAtlas")
            -- tostring, not the raw value: a nil argument would simply vanish
            -- from the table and "no flag" would read the same as "false"
            self.atlas, self.useSize = a, tostring(useSize)
            if opts and opts.atlas == "raise" then error("SetAtlas exploded") end
            if opts and opts.atlas == "false" then return false end
        end
    end
    t.SetTexture = function(self, tex) note("SetTexture"); self.tex = tex end
    t.SetTexCoord = function(self, a, b, c, d)
        note("SetTexCoord")
        self.texcoord = { a, b, c, d }
    end
    return t
end
"""

ROW_PRELUDE = r"""
tactical = {rows = {}, bars = {}, classes = {}, filters = {}, filter = "all", started = 1000}
TACTICAL_ROW_H = 36
winList = { SetHeight = function() end }
function PlayerRealm() return "MyRealm PvE" end
function L(k) return k end
function time() return 1000 end
function date() return "01.01" end
function ClassColorRGB() return 1, 1, 1 end
function ClassDisplayName(c) return c end
function ZoneDisplay() return "Zone" end
function NewText(parent, size)
    local w = { __size = {}, __sizePt = size }
    w.SetPoint = function(self, ...) self.__point = { ... } end
    w.SetWidth = function(self, x) self.__size.w = x end
    w.SetText = function(self, t) self.__text = t end
    w.SetTextColor = function(self) end
    w.SetJustifyH = function() end
    w.SetShadowOffset = function() end
    w.SetShadowColor = function() end
    w.Show = function(self) self.__shown = true end
    w.Hide = function(self) self.__shown = false end
    return w
end
FACTION_CALLS = {}
function TacticalFactionIcon(tex, faction)
    FACTION_CALLS[#FACTION_CALLS + 1] = { tex = tex, faction = faction }
end
function TacticalClassIcon() end
local function Widget()
    local w = { __size = {}, __shown = false }
    w.SetSize = function(self, a, b) self.__size.w, self.__size.h = a, b end
    w.SetPoint = function(self, ...) self.__point = { ... } end
    w.SetWidth = function(self, x) self.__size.w = x end
    w.SetScript = function(self, ev, fn) self.__scripts = self.__scripts or {}; self.__scripts[ev] = fn end
    w.EnableMouse = function() end
    w.SetAllPoints = function() end
    w.SetColorTexture = function() end
    w.Show = function(self) self.__shown = true end
    w.Hide = function(self) self.__shown = false end
    w.CreateTexture = function(self, name, layer) return Widget() end
    return w
end
function CreateFrame() return Widget() end
"""


class FactionIconFunctionTests(unittest.TestCase):
    """Что именно рисуется в колонке — гоняем настоящую функцию, не копию."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + TEXTURE_STUB + "\n"
                         + faction_source() + "\n"
                         "TestIcon = TacticalFactionIcon\n")

    def draw(self, faction, opts=None):
        lua = self.lua
        lua.globals()["opts"] = None if opts is None else lua.table_from(opts)
        lua.globals()["fac"] = faction
        lua.execute("tex = NewTex(opts); ret = TestIcon(tex, fac)")
        return lua.globals()["tex"], lua.globals()["ret"]

    def test_alliance_uses_the_client_atlas(self):
        tex, ret = self.draw("Alliance")
        self.assertEqual(ALLIANCE_ATLAS, tex["atlas"], "герб Альянса — атлас клиента")
        self.assertTrue(tex["shown"], "герб обязан быть виден")

    def test_horde_uses_the_client_atlas(self):
        tex, ret = self.draw("Horde")
        self.assertEqual(HORDE_ATLAS, tex["atlas"], "герб Орды — атлас клиента")
        self.assertTrue(tex["shown"])

    def test_atlas_is_not_allowed_to_resize_the_texture(self):
        # SetAtlas(name, TRUE) подгоняет текстуру под нативный размер атласа, и
        # заданные в строке 12 px молча теряются — ровно так герб и оставался
        # «всё ещё большим» при любой правке константы.
        tex, _ = self.draw("Alliance")
        self.assertEqual("false", tex["useSize"],
                         "SetAtlas не должен растягивать текстуру (нужен явный false)")

    def test_icon_size_is_forced_after_the_atlas(self):
        tex, _ = self.draw("Alliance")
        size = tex["size"]
        self.assertIsNotNone(size, "размер обязан выставляться явно")
        self.assertEqual(const("COL_FACTION_W"), size[1], "ширина герба из NSP_CONST")
        self.assertEqual(const("COL_FACTION_W"), size[2], "герб квадратный")
        calls = []
        i = 1
        while tex["calls"][i] is not None:
            calls.append(tex["calls"][i])
            i += 1
        self.assertLess(calls.index("SetAtlas"), calls.index("SetSize"),
                        "SetSize обязан идти ПОСЛЕ SetAtlas: %r" % (calls,))

    def test_fallback_path_also_applies_the_size(self):
        tex, _ = self.draw("Horde", {"atlas": "missing"})
        self.assertEqual(const("COL_FACTION_W"), tex["size"][1],
                         "на текстовом пути размер тоже обязателен")

    def test_texcoords_are_left_to_the_atlas(self):
        # SetAtlas отвечает за кроп; сброс texcoord поверх него рисует чужой
        # кусок листа — это и был бы «герб не тот».
        tex, _ = self.draw("Horde")
        self.assertIsNone(tex["texcoord"], "после SetAtlas texcoord трогать нельзя")

    def test_unknown_faction_draws_nothing(self):
        for faction in (None, "", "Unknown", "?"):
            tex, ret = self.draw(faction)
            self.assertFalse(tex["shown"], "без фракции герб скрыт (%r)" % faction)
            self.assertFalse(ret, "функция обязана вернуть false для %r" % faction)
            self.assertIsNone(tex["atlas"])

    def test_missing_setatlas_falls_back_to_the_texture_path(self):
        tex, ret = self.draw("Horde", {"atlas": "missing"})
        self.assertEqual(HORDE_TEX, tex["tex"], "фолбэк — путь текстуры")
        tc = tex["texcoord"]
        self.assertIsNotNone(tc, "на фолбэке texcoord обязателен")
        # iterating a lua table yields KEYS, so read the four slots by index
        self.assertEqual((0, 1, 0, 1), tuple(tc[i] for i in (1, 2, 3, 4)),
                         "на фолбэке texcoord = весь лист (0,1,0,1)")
        self.assertTrue(tex["shown"])

    def test_setatlas_error_does_not_leave_a_blank_icon(self):
        tex, ret = self.draw("Horde", {"atlas": "raise"})
        self.assertEqual(HORDE_TEX, tex["tex"], "ошибка SetAtlas → путь текстуры")

    def test_setatlas_returning_false_falls_back(self):
        tex, ret = self.draw("Alliance", {"atlas": "false"})
        self.assertEqual(ALLIANCE_FALLBACK, tex["tex"], "false от SetAtlas — тот же фолбэк")


class FactionColumnTests(unittest.TestCase):
    """Колонка герба существует на КАЖДОЙ строке и стоит между иконкой и именем."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + ROW_PRELUDE + "\n" + row_source() + "\n"
                         "TestRow = TacticalRow\n")

    def row(self):
        return self.lua.globals()["TestRow"](self.lua.globals()["winList"], 1)

    def test_row_has_a_faction_texture(self):
        row = self.row()
        self.assertIsNotNone(row["faction"], "у строки обязана быть текстура фракции")

    def test_faction_column_is_reserved_even_without_a_faction(self):
        row = self.row()
        size = row["faction"]["__size"]
        self.assertEqual(const("COL_FACTION_W"), size["w"], "ширина из NSP_CONST")
        self.assertEqual(const("COL_FACTION_W"), size["h"], "герб квадратный")
        self.assertFalse(row["faction"]["__shown"], "без фракции текстура скрыта")

    def test_faction_sits_between_class_icon_and_name(self):
        row = self.row()
        class_x = row["icon"]["__point"][2]
        class_w = row["icon"]["__size"]["w"]
        fac_x = row["faction"]["__point"][2]
        fac_w = row["faction"]["__size"]["w"]
        name_x = row["name"]["__point"][2]
        self.assertLessEqual(class_x + class_w, fac_x,
                             "герб налезает на иконку класса")
        self.assertLessEqual(fac_x + fac_w, name_x,
                             "имя налезает на колонку герба")

    def test_class_icon_reads_its_size_from_constants(self):
        row = self.row()
        self.assertEqual(const("COL_CLASS_ICON"), row["icon"]["__size"]["w"],
                         "размер иконки класса задан числом, а не константой")
        self.assertEqual(const("COL_CLASS_X"), row["icon"]["__point"][2],
                         "позиция иконки класса задана числом")

    def test_name_keeps_the_column_width_from_constants(self):
        row = self.row()
        self.assertEqual(const("COL_NAME_X"), row["name"]["__point"][2])
        self.assertEqual(const("COL_NAME_W"), row["name"]["__size"]["w"])


class RowTypeSizeTests(unittest.TestCase):
    """Текст строки — крупный объект клиента, и строка под него достаточно высока.

    12pt (GameFontNormal) читался как «мелко», поэтому строка переведена на
    GameFontNormalLarge (16pt по GameFonts.xml: SystemFont_Large height=16).
    Размер передаётся ЧИСЛОМ во внутренний FontObjectFor, а не пикселями, так
    что проверять надо и вход, и сам маппинг.
    """

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + ROW_PRELUDE + "\n" + row_source() + "\n"
                         "TestRow = TacticalRow\n")
        self.src = SOURCE.read_text(encoding="utf-8")

    def row(self):
        return self.lua.globals()["TestRow"](self.lua.globals()["winList"], 1)

    def test_every_row_cell_asks_for_the_large_font(self):
        row = self.row()
        for field in ("name", "profile", "zone", "seen"):
            self.assertGreaterEqual(row[field]["__sizePt"], 14,
                                    "ячейка %s рисуется не крупным объектом" % field)

    def test_row_height_fits_the_large_text_and_the_icons(self):
        m = re.search(r"local TACTICAL_ROW_H = (\d+)", self.src)
        self.assertIsNotNone(m, "TACTICAL_ROW_H не найдена")
        row_h = int(m.group(1))
        self.assertGreaterEqual(row_h, 34, "строка ниже крупного текста")
        biggest = max(const("COL_CLASS_ICON"), const("COL_FACTION_W"))
        self.assertLessEqual(biggest, row_h - 8,
                             "иконка %dpx не влезает в строку %dpx с полями" % (biggest, row_h))

    def test_font_size_maps_to_the_client_large_object(self):
        blk_start = self.src.index("function FontObjectFor(size)")
        blk_end = self.src.index("local function ApplyFont", blk_start)
        self.lua.execute("""
-- tags, not identity: lupa hands back a NEW wrapper object for the same Lua
-- table on every access, so `is` would fail even when the mapping is right
local GameFontNormal, GameFontNormalSmall, GameFontNormalLarge = {tag = "normal"}, {tag = "small"}, {tag = "large"}
_G = { GameFontNormal = GameFontNormal, GameFontHighlightSmall = GameFontNormalSmall,
       GameFontNormalLarge = GameFontNormalLarge }
"""
                         + self.src[blk_start:blk_end]
                         + "\nTestFontFor = FontObjectFor\n")
        font_for = self.lua.globals()["TestFontFor"]
        self.assertEqual("large", font_for(15)["tag"],
                         "15 должен давать GameFontNormalLarge (16pt), а не Normal")
        self.assertEqual("normal", font_for(12)["tag"],
                         "12 остаётся нормальным объектом")
        self.assertEqual("small", font_for(7)["tag"], "7 — мелкий объект")


class FactionWiringTests(unittest.TestCase):
    """Связка строки с отрисовкой: без неё герб просто не появится."""

    def setUp(self):
        self.src = SOURCE.read_text(encoding="utf-8")

    def test_rows_paint_the_crest_from_the_record(self):
        # assertTrue, not assertIn: a failed assertIn prints the WHOLE 700KB
        # source into the test log, which buries the message it was meant for.
        self.assertTrue("TacticalFactionIcon(row.faction, p.faction)" in self.src,
                        "TacticalRows обязан передавать фракцию записи")
        self.assertTrue("if row._nspFaction ~= p.faction then" in self.src,
                        "кэш герба — по значению записи")

    def test_recycled_row_drops_the_previous_faction_cache(self):
        start = self.src.index("local function TacticalRows()")
        body = self.src[start:]
        self.assertTrue("row._nspFaction = nil" in body,
                        "переехавшая строка не должна помнить чужую фракцию")

    def test_logic_compares_the_file_key_not_a_localised_label(self):
        block = faction_source()
        self.assertTrue('faction == "Alliance"' in block,
                        "сравнение идёт по файл-ключу, а не по L(...)")
        self.assertFalse('L("ALLIANCE")' in block,
                         "локализованную строку нельзя сравнивать с фракцией")


class FactionGeometryTests(unittest.TestCase):
    """Колонки не разъезжаются: шапка и строки читают одни константы."""

    def test_faction_column_fits_before_the_name(self):
        self.assertLessEqual(const("COL_FACTION_X") + const("COL_FACTION_W"),
                             const("COL_NAME_X"),
                             "колонка герба налезает на колонку имени")

    def test_last_column_still_fits_the_row(self):
        self.assertLessEqual(const("COL_SEEN_X") + const("COL_SEEN_W"),
                             const("LIST_W"), "последняя колонка выходит за строку")

    def test_faction_column_is_smaller_than_the_class_icon(self):
        # Герб — вторичный признак: если он окажется крупнее иконки класса,
        # глаз цепляется за него раньше, чем за класс.
        self.assertLess(const("COL_FACTION_W"), const("COL_CLASS_ICON"),
                        "герб должен быть мельче иконки класса")

    def test_icons_fit_a_compact_row(self):
        # Обе иконки живут в строке 30 px и не должны её заполнять: 16 + 12
        # с зазорами читаются как метки, а не как плашки.
        self.assertLessEqual(const("COL_CLASS_ICON"), 20,
                             "иконка класса крупнее 20 px")
        self.assertLessEqual(const("COL_FACTION_W"), 16,
                             "герб крупнее 16 px")


if __name__ == "__main__":
    unittest.main()
