"""Player card (NearbySpy_Card.lua) — Lua 5.1 harness.

The card is the first thing in the addon that shows the player something BACK,
so it must not be empty and must not lie:

  - gear comes from a snapshot that may be missing (the addon inspects at most
    once per encounter) — the card has to say so instead of drawing blanks;
  - item names live in a per-locale dictionary (NearbySpy_Items) and may be
    unknown — fall back to the item id, never to an empty line;
  - the whole chunk is separate and its helpers (L, GetDB, ClassColor, ...) are
    injected from the main file — tested both injected and absent.

Run: lupavenv/bin/python tests/test_player_card.py
"""

from pathlib import Path
import re
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import ADDON_DIR, CONST_PRELUDE

CARD_FILE = ADDON_DIR / "NearbySpy_Card.lua"
MAIN_FILE = ADDON_DIR / "NearbySpy.lua"
TOC_FILE = ADDON_DIR / "NearbySpy.toc"

MOCK = r"""
-- ── клиент: фреймы, текстуры, шрифтовые строки ──────────────────────────────
FS_LIST, TEX_LIST = {}, {}
UISpecialFrames = {}
UIParent = {}
GameFontNormal, GameFontNormalSmall, GameFontNormalLarge = {tag="normal"}, {tag="small"}, {tag="large"}

local function FontString(host)
    local fs = { __text = "", __shown = true }
    fs.SetFontObject = function(self, obj) self.__font = obj end
    fs.SetTextColor = function(self, r, g, b) self.__color = {r, g, b} end
    fs.SetJustifyH = function() end
    fs.SetWordWrap = function(self, v) self.__wrap = v end
    fs.SetPoint = function(self, ...) self.__point = { ... } end
    fs.SetWidth = function(self, w) self.__w = w end
    fs.SetText = function(self, t) self.__text = t end
    fs.GetText = function(self) return self.__text end
    -- Ширина как у реального шрифта: ~6 px на байт. Так Fit() реально режет.
    fs.GetStringWidth = function(self, t) return #tostring(t) * 6 end
    fs.Show = function(self) self.__shown = true end
    fs.Hide = function(self) self.__shown = false end
    FS_LIST[#FS_LIST + 1] = fs
    return fs
end

local function Texture()
    local t = {}
    t.SetSize = function(self, w, h) self.__sx, self.__sy = w, h end
    t.SetPoint = function(self, ...) self.__point = { ... } end
    t.SetAllPoints = function() end
    t.SetTexture = function(self, tex) self.__tex = tex end
    t.SetTexCoord = function(self, a, b, c, d) self.__tc = { a, b, c, d } end
    t.SetAtlas = function(self, atlas) self.atlas = atlas; return true end
    t.SetAlpha = function(self, v) self.__alpha = v end
    t.SetVertexColor = function(self, r, g, b, a) self.__vcol = { r, g, b, a } end
    t.SetColorTexture = function(self, ...) self.__colored = true end
    t.Show = function(self) self.__shown = true end
    t.Hide = function(self) self.__shown = false end
    TEX_LIST[#TEX_LIST + 1] = t
    return t
end

local function Frame()
    local f = { __shown = false }
    f.CreateTexture = function(self) return Texture() end
    f.CreateFontString = function(self) return FontString(self) end
    f.SetSize = function(self, w, h) self.__w, self.__h = w, h end
    f.SetPoint = function(self, ...) self.__point = { ... } end
    f.SetFrameStrata = function() end
    f.EnableMouse = function() end
    f.SetMovable = function() end
    f.RegisterForDrag = function() end
    f.SetScript = function(self, ev, fn) self.__scripts = self.__scripts or {}; self.__scripts[ev] = fn end
    f.Show = function(self) self.__shown = true end
    f.Hide = function(self) self.__shown = false end
    f.IsShown = function(self) return self.__shown end
    f.StartMoving = function() end
    f.StopMovingOrSizing = function() end
    return f
end

FRAMES = {}
function CreateFrame(kind, name, parent, template)
    local f = Frame()
    FRAMES[#FRAMES + 1] = f
    if name then _G[name] = f end
    return f
end
function GetLocale() return "ruRU" end
function date(fmt, ts) return "25.11.2026 14:32" end
function GetItemIcon() return nil end
"""

REC_FULL = r"""
TestRec = {
    name = "Пол Консервы", level = 60, class = "WARRIOR", classLoc = "Воин",
    faction = "Horde", race = "Орк", realm = "CAMWOW EU5 Realm 1 PvE",
    zone = "Оргриммар", zoneId = 1637,
    firstSeen = 1794300000, lastSeen = 1794300600, count = 7, source = "unit",
    gear = {
        at = 1794300000, ilvl = 57, slots = 3,
        ids = "1:12345,5:23456,16:34567",
        imp = "C0cBZcKDAgTAAAA",
    },
}
TestRecNoGear = { name = "Без Снимка", level = 22, class = "MAGE", firstSeen = 1794300000, count = 1, source = "peer" }
"""

INJECT = r"""
NSP_CARD.L = function(k) return k end
NSP_CARD.GetDB = function() return { itemNames = { ruRU = { ["12345"] = "Шлем", ["23456"] = "Кираса",
    ["34567"] = "Длинный меч с очень длинным названием, которое не влезет" } },
    itemNamesLocale = "ruRU" } end
NSP_CARD.ClassColor = function() return 0.78, 0.61, 0.43 end
NSP_CARD.ClassName = function(f) return "Воин" end
NSP_CARD.ZoneDisplay = function(id, name) return "Оргриммар" end
"""


class CardHarness(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(MOCK + "\n" + CARD_FILE.read_text(encoding="utf-8") + "\n"
                         + INJECT + "\n" + REC_FULL)

    def open(self, rec="TestRec"):
        return self.lua.eval("NSP_CARD.Open(%s)" % rec)

    def texts(self):
        """Все непустые тексты созданных FontString."""
        lua = self.lua
        count = lua.eval("function() return #FS_LIST end")()
        out = []
        for i in range(1, count + 1):
            fs = lua.eval("function(i) return FS_LIST[i] end")(i)
            t = fs["GetText"](fs)
            if t:
                out.append(t)
        return out

    def has(self, needle):
        return any(needle in t for t in self.texts())


class CardContentTests(CardHarness):
    def test_card_opens(self):
        self.assertTrue(self.open(), "CARD.Open обязан вернуть true")

    def test_name_and_class_lines_are_filled(self):
        self.open()
        self.assertTrue(self.has("Пол Консервы"), "имя игрока не показано")
        self.assertTrue(self.has("Воин"), "класс не показан")
        self.assertTrue(self.has("60"), "уровень не показан")
        self.assertTrue(self.has("HORDE"), "фракция не показана (ждали ключ HORDE)")

    def test_title_and_tooltip_hint(self):
        self.open()
        self.assertTrue(self.has("CARD_TITLE"), "заголовок карточки не выставлен")
        self.assertTrue(self.has("CARD_HINT"), "подсказка «клик по строке» не показана")

    def test_gear_shows_item_level_and_snapshot(self):
        self.open()
        self.assertTrue(self.has("CARD_GEAR"), "шапка экипировки отсутствует")
        self.assertTrue(self.has("CARD_ILVL"), "ilvl не показан")
        self.assertTrue(self.has("CARD_SNAPSHOT"), "время снимка не показано")

    def test_item_names_come_from_the_dictionary(self):
        self.open()
        self.assertTrue(self.has("Шлем"), "имя предмета из словаря не показано")
        self.assertTrue(self.has("Кираса"), "второй предмет не показан")

    def test_unknown_item_keeps_its_identity(self):
        # предмет не в словаре и клиент его не знает — показываем номер, а не пустоту
        self.lua.execute("""
TestRecUng = { name = "Новый", level = 3, class = "MAGE", count = 1, source = "unit",
               gear = { at = 1794300000, ids = "1:999999", slots = 1 } }
""")
        self.open("TestRecUng")
        self.assertTrue(self.has("CARD_ITEM"), "нет фолбэка на номер предмета")

    def test_missing_snapshot_is_stated_explicitly(self):
        self.open("TestRecNoGear")
        self.assertTrue(self.has("CARD_GEAR_NONE"),
                        "без снимка карточка обязана это сказать, а не рисовать пусто")
        shown = self.lua.eval("function() local n = 0; for i = 1, #TEX_LIST do "
                              "if TEX_LIST[i].__shown then n = n + 1 end end; return n end")()
        self.assertEqual(0, shown, "иконки вещей не должны быть видны без снимка")

    def test_build_presence_is_reported_both_ways(self):
        self.open()
        self.assertTrue(self.has("CARD_BUILD_YES"), "билд есть, а карточка молчит")
        self.open("TestRecNoGear")
        self.assertTrue(self.has("CARD_BUILD_NO"), "билда нет, а карточка обещает")

    def test_long_item_name_is_truncated_not_blanked(self):
        # Ширина колонки изменилась (место под звезду избранного), поэтому
        # проверяем САМО поведение: строка осталась, начинается с начала имени и
        # заканчивается многоточием. Точный отрезок зависит от шрифта.
        self.open()
        long_names = [t for t in self.texts() if t.startswith("Длин") or "Длинный" in t]
        self.assertTrue(long_names, "длинное имя предмета потерялось целиком")
        self.assertTrue(any(t.endswith("...") for t in long_names),
                        "длинное имя не обрезано: %r" % (long_names,))


class CardWithoutHelpersTests(unittest.TestCase):
    """Без инъекций карточка не падает: ключи локали как есть, окно строится."""

    def test_card_survives_missing_injections(self):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(MOCK + "\n" + CARD_FILE.read_text(encoding="utf-8") + "\n" + REC_FULL)
        self.assertTrue(lua.eval("NSP_CARD.Open(TestRec)"),
                        "без L/GetDB/ClassColor карточка обязана открыться")


class CardFindTests(CardHarness):
    def test_exact_match_wins_over_partial(self):
        self.lua.execute("""
TestDB = { players = {
    a = { name = "Волк" },
    b = { name = "Волчонок" },
} }
""")
        got = self.lua.execute("return NSP_CARD.Find(TestDB, 'Волк').name")
        self.assertEqual("Волк", got)

    def test_partial_match_and_empty_query(self):
        self.lua.execute("TestDB2 = { players = { a = { name = 'Волчонок' } } }")
        self.assertEqual("Волчонок", self.lua.execute("return NSP_CARD.Find(TestDB2, 'волч').name"))
        self.assertIsNone(self.lua.execute("return NSP_CARD.Find(TestDB2, '')"))


class CardNoWrapTests(CardHarness):
    """Первый же длинный ник/зона не должны съезжать второй строкой на соседнюю."""

    def test_every_card_text_disables_word_wrap(self):
        self.open()
        count = self.lua.eval("function() return #FS_LIST end")()
        wraps = [self.lua.eval("function(i) return FS_LIST[i].__wrap end")(i)
                 for i in range(1, count + 1)]
        self.assertTrue(wraps, "карточка не создала ни одной подписи")
        self.assertTrue(all(w is False for w in wraps),
                        "у части подписей карточки остался перенос: %r" % (wraps,))


class CardCyrillicSearchTests(CardHarness):
    """string.lower в Lua 5.1 не опускает кириллицу — поиск обязан делать это сам."""

    def test_uppercase_name_is_found_by_lowercase_query(self):
        self.lua.execute("TestDB3 = { players = { a = { name = 'Пол Консервы' } } }")
        self.assertIsNotNone(self.lua.execute("return NSP_CARD.Find(TestDB3, 'консервы')"),
                             "поиск по кириллице в нижнем регистре не нашёл имя")

    def test_ya_letter_at_the_range_edge(self):
        # Я = D0 AF — последний байт верхнего диапазона, отдельная ветка перевода
        self.lua.execute("TestDB4 = { players = { a = { name = 'Ястреб' } } }")
        self.assertIsNotNone(self.lua.execute("return NSP_CARD.Find(TestDB4, 'ястреб')"),
                             "буква Я не опустилась в я")

    def test_latin_search_still_works(self):
        self.lua.execute("TestDB5 = { players = { a = { name = 'Wolfy Fang' } } }")
        self.assertIsNotNone(self.lua.execute("return NSP_CARD.Find(TestDB5, 'wolfy')"))


class PaperdollLayoutTests(CardHarness):
    """Игрок в центре, вещи колонками по бокам — как в рамке персонажа."""

    def consts(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        m = re.search(r"LEFT_X, CENTER_X, RIGHT_X = (\d+), (\d+), (\d+)", src)
        self.assertIsNotNone(m, "константы колонок не найдены")
        return int(m.group(1)), int(m.group(2)), int(m.group(3))

    def icons_at(self, x):
        n = self.lua.eval("function() return #TEX_LIST end")()
        out = []
        for i in range(1, n + 1):
            tex = self.lua.eval("function(i) return TEX_LIST[i] end")(i)
            pt = tex["__point"]
            if pt is not None and len(pt) >= 2 and pt[2] == x:
                out.append(tex)
        return out

    def test_items_are_split_into_left_and_right_columns(self):
        self.open()
        left_x, center_x, right_x = self.consts()
        self.assertEqual(10, len(self.icons_at(left_x)),
                         "левая колонка должна содержать 10 слотов")
        self.assertEqual(9, len(self.icons_at(right_x)),
                         "правая колонка должна содержать 9 слотов")
        self.assertLess(left_x, center_x)
        self.assertLess(center_x, right_x)

    def test_player_text_sits_between_the_columns(self):
        self.open()
        left_x, center_x, right_x = self.consts()
        n = self.lua.eval("function() return #FS_LIST end")()
        name_x = None
        for i in range(1, n + 1):
            fs = self.lua.eval("function(i) return FS_LIST[i] end")(i)
            if fs["GetText"](fs) == "Пол Консервы":
                pt = fs["__point"]
                if pt is not None and len(pt) >= 2:
                    name_x = pt[2]
        self.assertIsNotNone(name_x, "имя игрока не нарисовано")
        self.assertEqual(center_x, name_x, "имя игрока не в центральной колонке")

    def test_empty_slots_keep_their_place(self):
        # снимок без вещей: все 19 иконок скрыты, но строки существуют — иначе
        # колонки прыгали бы при смене игрока
        self.open("TestRecNoGear")
        left_x, _, right_x = self.consts()
        icons = self.icons_at(left_x) + self.icons_at(right_x)
        self.assertEqual(19, len(icons), "слотов в карточке не 19")
        self.assertTrue(all(not i["__shown"] for i in icons), "пустые слоты показаны")


class StarGlyphTests(CardHarness):
    """Звезда — текстура клиента: в клиентском шрифте нет глифов U+2605/2606."""

    def test_no_star_glyphs_anywhere_in_the_card(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        for bad, name in ((chr(0x2605), "U+2605"), (chr(0x2606), "U+2606")):
            self.assertNotIn(bad, src, "%s в исходнике: шрифт его не рисует" % name)

    def tex(self):
        self.lua.execute("T = CreateFrame('Button'):CreateTexture(nil, 'ARTWORK')")
        return self.lua.eval("T")

    def test_falls_back_to_the_reputation_star_file(self):
        tex = self.tex()
        self.lua.eval("NSP_CARD.StarTexture(T, true)")
        self.assertEqual("Interface\\Common\\ReputationStar", tex["__tex"],
                         "фолбэк-текстура звезды не та")
        self.assertEqual((0, 0.5, 0, 0.5), tuple(tex["__tc"][i] for i in (1, 2, 3, 4)),
                         "у «включённой» звезды не тот квадрант листа")
        self.lua.eval("NSP_CARD.StarTexture(T, false)")
        self.assertEqual((0.5, 1, 0, 0.5), tuple(tex["__tc"][i] for i in (1, 2, 3, 4)),
                         "у «выключенной» звезды не тот квадрант листа")

    def test_uses_the_client_atlas_when_available(self):
        tex = self.tex()
        self.lua.execute("""
C_Texture = { GetAtlasInfo = function(a) return { width = 16, height = 16 } end }
""")
        self.lua.eval("NSP_CARD.StarTexture(T, true)")
        self.assertEqual("auctionhouse-icon-favorite", tex["atlas"], "атлас звезды не применился")


class CloseTests(CardHarness):
    """Окно обязано закрываться, и закрытие не должно отменяться тем же кликом."""

    def test_close_button_gets_an_explicit_handler(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        self.assertTrue('CloseButton, "OnClick"' in src,
                        "крестик не перехвачен: закрытие зависит от шаблона")
        self.assertTrue("CARD.Close()" in src, "нет явного закрытия")

    def test_star_does_not_overlap_the_close_button(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        m = re.search(r'star:SetPoint\("TOPRIGHT", -(\d+),', src)
        self.assertIsNotNone(m, "позиция звезды не найдена")
        star_x = int(m.group(1))
        # крестик шаблона: TOPRIGHT(-6) шириной 32 → его левый край на -38
        self.assertGreaterEqual(star_x, 6 + 32,
                                "звезда лежит поверх крестика — клик по «X» уходит в неё")

    def test_click_right_after_close_does_not_reopen(self):
        self.lua.execute("""
NOW = 100
function GetTime() return NOW end
""")
        self.assertTrue(self.lua.eval("NSP_CARD.Open(TestRec)"), "первое открытие не удалось")
        self.lua.eval("NSP_CARD.Close()")
        self.assertFalse(self.lua.eval("NSP_CARD.Open(TestRec)"),
                         "карточка открылась тем же кликом, что её закрыл")
        self.lua.execute("NOW = 101")
        self.assertTrue(self.lua.eval("NSP_CARD.Open(TestRec)"),
                        "после паузы карточка не открывается")

    def test_open_and_close_are_counted_for_diagnostics(self):
        self.lua.execute("""
NOW = 200
function GetTime() return NOW end
TestDB = { debug = {} }
NSP_CARD.GetDB = function() return TestDB end
""")
        self.lua.eval("NSP_CARD.Open(TestRec)")
        self.lua.eval("NSP_CARD.Close()")
        self.assertEqual(1, self.lua.eval("TestDB.debug.cardCloses"),
                         "закрытие не сосчитано — диагностику будет нечем читать")


class CardStackingTests(unittest.TestCase):
    """Карточка обязана быть ВЫШЕ окна списка (жалоба «показывается под ним»)."""

    def setUp(self):
        self.card = CARD_FILE.read_text(encoding="utf-8")
        self.main = MAIN_FILE.read_text(encoding="utf-8")

    # assertTrue, not assertIn: a failed assertIn prints the whole 700KB source
    # into the log and buries the message it was meant for.
    def test_card_is_on_a_higher_strata_than_the_list(self):
        self.assertTrue('w:SetFrameStrata("FULLSCREEN_DIALOG")' in self.card,
                        "карточка осталась в страте списка")
        self.assertTrue("SetFrameLevel, w, 400" in self.card,
                        "уровень кадра не поднят — окно списка перекроет карточку")

    def test_list_window_is_the_dialog_one(self):
        # Список живёт в DIALOG уровнем 100 (StackWindow(win, 100)) — карточка
        # обязана быть выше и по страте, и по уровню.
        self.assertTrue('win:SetFrameStrata("DIALOG")' in self.main)
        self.assertTrue("StackWindow(win, 100)" in self.main,
                        "уровень окна списка изменился — проверить порядок окон")


class CardWiringTests(unittest.TestCase):
    """Связка с главным файлом: без неё карточка просто не откроется."""

    def setUp(self):
        self.src = MAIN_FILE.read_text(encoding="utf-8")
        self.toc = TOC_FILE.read_text(encoding="utf-8")

    def test_toc_loads_the_card_before_the_main_chunk(self):
        self.assertIn("NearbySpy_Card.lua", self.toc, "файл карточки не подключён в TOC")
        self.assertLess(self.toc.index("NearbySpy_Card.lua"), self.toc.index("NearbySpy.lua"),
                        "карточка обязана грузиться до главного чанка")

    def test_row_click_opens_the_card(self):
        self.assertIn('row:SetScript("OnMouseUp"', self.src, "у строки нет обработчика клика")
        self.assertIn("pcall(NSP_CARD.Open, self.player)", self.src,
                      "клик не вызывает карточку")

    def test_helpers_are_injected_at_login(self):
        self.assertIn("NSP_CARD.L, NSP_CARD.GetDB = L, GetDB", self.src,
                      "хелперы карточки не инжектятся")
        self.assertIn("NSP_CARD.ZoneDisplay, NSP_CARD.Dbg = ZoneDisplay, D", self.src)

    def test_slash_command_exists(self):
        self.assertIn('elseif msg == "card" or msg:match("^card%s+") then', self.src)
        self.assertIn("NSP_CARD.Find", self.src, "команда не ищет игрока в базе")

    def test_tooltip_mentions_the_click(self):
        self.assertIn('GameTooltip:AddLine(L("CARD_HINT")', self.src,
                      "в тултипе строки нет подсказки про карточку")


if __name__ == "__main__":
    unittest.main()
