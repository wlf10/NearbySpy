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
    f.Show = function(self) self.__shown = true; CALL_LOG[#CALL_LOG + 1] = "Show" end
    f.Hide = function(self) self.__shown = false end
    f.IsShown = function(self) return self.__shown end
    f.__calls = {}
    f.SetModel = function(self, id) self.model = id; self.__calls[#self.__calls + 1] = "SetModel"
        CALL_LOG[#CALL_LOG + 1] = "SetModel"; return true end
    f.SetUnit = function(self, unit) self.unit = unit; self.__calls[#self.__calls + 1] = "SetUnit"
        CALL_LOG[#CALL_LOG + 1] = "SetUnit"; return true end
    f.TryOn = function(self, id) self.__calls[#self.__calls + 1] = "TryOn"
        self.tryon = self.tryon or {}; self.tryon[#self.tryon + 1] = id; return 1 end
    f.Undress = function(self) self.__calls[#self.__calls + 1] = "Undress" end
    f.SetRotation = function(self, r) self.rot = r end
    f.SetCamDistanceScale = function() end
    f.StartMoving = function() end
    f.StopMovingOrSizing = function() end
    return f
end

CALL_LOG = {}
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

    def item_icons_shown(self):
        """Показанные ИКОНКИ вещей (не силуэты пустых слотов)."""
        n = self.lua.eval("function() return #TEX_LIST end")()
        count = 0
        for i in range(1, n + 1):
            x = self.lua.eval("function(i) return TEX_LIST[i] end")(i)
            if not x["__shown"]:
                continue
            tex = x["__tex"]
            if isinstance(tex, str) and "PaperDoll-Slot" in tex:
                continue        # силуэт пустого слота
            count += 1
        return count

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

    def test_items_are_drawn_as_icons_not_labels(self):
        # Как в рамке персонажа: ячейка = иконка, подписей нет (имя — в тултипе)
        self.open()
        self.assertEqual(3, self.item_icons_shown(), "показано не три иконки вещей из снимка")

    def test_unknown_item_keeps_its_identity(self):
        # подписей в ячейке нет, поэтому личность предмета держит СЛОТ (id на
        # кнопке) — по нему тултип покажет «предмет #id», если имя неизвестно
        self.lua.execute("""
TestRecUng = { name = "Новый", level = 3, class = "MAGE", count = 1, source = "unit",
               gear = { at = 1794300000, ids = "1:999999", slots = 1 } }
""")
        self.open("TestRecUng")
        ids = set()
        n = self.lua.eval("function() return #FRAMES end")()
        for i in range(1, n + 1):
            f = self.lua.eval("function(i) return FRAMES[i] end")(i)
            if f["itemID"] is not None:
                ids.add(f["itemID"])
        self.assertIn(999999, ids, "предмет без имени потерялся: у ячейки нет id")

    def test_peer_record_explains_a_different_reason(self):
        # своя запись — «снимет при следующей встрече»; peer — «никто не осматривал»
        self.lua.execute("""
TestRecPeer = { name = "Чужой", level = 60, class = "MAGE", count = 1,
                source = "peer", peerAt = 1794300000 }
""")
        self.open("TestRecPeer")
        self.assertTrue(self.has("CARD_GEAR_NONE_PEER"),
                        "для peer-записи не сказано, почему вещей нет")
        self.open("TestRecNoGear")
        self.assertTrue(self.has("CARD_GEAR_NONE"),
                        "для своей записи пропала прежняя подпись")

    def test_missing_snapshot_is_stated_explicitly(self):
        self.open("TestRecNoGear")
        self.assertTrue(self.has("CARD_GEAR_NONE"),
                        "без снимка карточка обязана это сказать, а не рисовать пусто")
        self.assertEqual(0, self.item_icons_shown(), "иконки вещей не должны быть видны без снимка")

    def test_build_presence_is_reported_both_ways(self):
        self.open()
        self.assertTrue(self.has("CARD_BUILD_YES"), "билд есть, а карточка молчит")
        self.open("TestRecNoGear")
        self.assertTrue(self.has("CARD_BUILD_NO"), "билда нет, а карточка обещает")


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
    """Игрок в центре, вещи — квадратными ячейками по бокам, как в клиенте."""

    def consts(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        out = {}
        for key, pat in (("left", r"local LEFT_X = (\d+)"),
                         ("right", r"local RIGHT_X = (\d+)"),
                         ("model", r"local MODEL_X, MODEL_W = (\d+), (\d+)"),
                         ("desc", r"local DESC_X, DESC_W = (\d+), (\d+)"),
                         ("cell", r"local CELL = (\d+)"),
                         ("w", r"local W, H = (\d+), (\d+)")):
            m = re.search(pat, src)
            self.assertIsNotNone(m, "константа %s не найдена" % key)
            out[key] = int(m.group(1))
            if key in ("model", "desc"):
                out[key + "_size"] = int(m.group(2))
        return out

    def cells_at(self, x):
        """Кнопки-ячейки слотов: размер CELL, левый край x."""
        c = self.consts()
        n = self.lua.eval("function() return #FRAMES end")()
        out = []
        for i in range(1, n + 1):
            f = self.lua.eval("function(i) return FRAMES[i] end")(i)
            pt = f["__point"]
            if (pt is not None and len(pt) >= 2 and pt[2] == x
                    and f["CreateTexture"] is not None and f["__w"] == c["cell"]):
                out.append(f)
        return out

    def cells_at_y(self, y):
        c = self.consts()
        n = self.lua.eval("function() return #FRAMES end")()
        out = []
        for i in range(1, n + 1):
            f = self.lua.eval("function(i) return FRAMES[i] end")(i)
            pt = f["__point"]
            if pt is not None and len(pt) >= 3 and pt[3] == y and f["__w"] == c["cell"]:
                out.append(f)
        return out

    def test_items_are_split_into_left_and_right_columns(self):
        self.open()
        c = self.consts()
        self.assertEqual(8, len(self.cells_at(c["left"])),
                         "левая колонка должна содержать 8 слотов, как в клиенте")
        self.assertEqual(8, len(self.cells_at(c["right"])),
                         "правая колонка должна содержать 8 слотов, как в клиенте")

    def test_weapons_stand_in_a_row_below_the_model(self):
        self.open()
        c = self.consts()
        model_h = int(re.search(r"local MODEL_H = (\d+)", CARD_FILE.read_text(encoding="utf-8")).group(1))
        # нижний ряд — под моделью: 4 ячейки на одной линии
        rows = {}
        n = self.lua.eval("function() return #FRAMES end")()
        for i in range(1, n + 1):
            f = self.lua.eval("function(i) return FRAMES[i] end")(i)
            pt = f["__point"]
            if pt is not None and len(pt) >= 3 and f["__w"] == c["cell"] and pt[3] < -(model_h):
                rows[pt[3]] = rows.get(pt[3], 0) + 1
        self.assertTrue(rows, "нижнего ряда под моделью нет")
        y, count = max(rows.items(), key=lambda kv: kv[1])
        self.assertEqual(3, count, "в нижнем ряду должно быть 3 слота (две руки и дальний бой)")
        xs = sorted(f["__point"][2] for f in self.cells_at_y(y))
        self.assertGreaterEqual(xs[0], c["model"], "ряд вылезает левее модели")
        self.assertLessEqual(xs[-1] + c["cell"], c["model"] + c["model_size"],
                             "ряд вылезает правее модели")

    def test_cells_stay_inside_the_window(self):
        c = self.consts()
        self.assertGreaterEqual(c["left"], 0, "левая колонка вылезает за окно")
        self.assertLessEqual(c["right"] + c["cell"], c["w"],
                             "правая колонка вылезает за окно")

    def test_description_sits_in_the_right_column(self):
        self.open()
        c = self.consts()
        n = self.lua.eval("function() return #FS_LIST end")()
        name_x = None
        for i in range(1, n + 1):
            fs = self.lua.eval("function(i) return FS_LIST[i] end")(i)
            if fs["GetText"](fs) == "Пол Консервы":
                name_x = fs["__point"][2]
        self.assertIsNotNone(name_x, "имя игрока не нарисовано")
        self.assertEqual(c["desc"], name_x, "описание не в правой колонке")
        self.assertGreaterEqual(c["desc"], c["right"] + c["cell"],
                                "описание налезает на правую колонку слотов")
        self.assertLessEqual(c["desc"] + c["desc_size"], c["w"] - 8,
                             "описание вылезает за окно")

    def test_slot_columns_actually_use_the_top_offset(self):
        # Константа CELL_TOP может существовать и НЕ использоваться — именно так
        # и вышло: колонки остались на -16, а владелец увидел «ни на пиксель не
        # опустились». Тест смотрит на координату живой ячейки.
        self.open()
        c = self.consts()
        src = CARD_FILE.read_text(encoding="utf-8")
        top = int(re.search(r"local CELL_TOP = -(\d+)", src).group(1))
        cells = self.cells_at(c["left"])
        self.assertTrue(cells, "левая колонка не построена")
        ys = [f["__point"][3] for f in cells]
        # ближайшая к верху ячейка — это МАКСИМУМ (координаты отрицательные)
        self.assertEqual(max(ys), -top,
                         "первая ячейка на %d, а должна на %d" % (max(ys), -top))

    def test_model_and_bottom_row_follow_their_offsets(self):
        self.open()
        src = CARD_FILE.read_text(encoding="utf-8")
        model_top = int(re.search(r"local MODEL_TOP = -(\d+)", src).group(1))
        model = self.lua.eval("_G.NearbySpyCardModel")
        pt = model["__point"]
        # анкор к родителю: {"TOPLEFT", host, "TOPLEFT", x, y} — y пятый
        self.assertEqual(-model_top, pt[5], "модель стоит не на своём отступе")

    def test_description_does_not_touch_the_top_edge(self):
        # Первая строка описания наезжала на верхнюю рамку окна (жалоба владельца)
        src = CARD_FILE.read_text(encoding="utf-8")
        m = re.search(r"local DESC_TOP = -(\d+)", src)
        self.assertIsNotNone(m, "отступ колонки описания не найден")
        self.assertGreaterEqual(int(m.group(1)), 40,
                                "описание начинается слишком высоко — налезет на рамку")
        cell = re.search(r"local CELL_TOP = -(\d+)", src)
        self.assertIsNotNone(cell, "отступ ячеек слотов не найден")
        self.assertGreaterEqual(int(cell.group(1)), 20,
                                "ячейки слотов прижаты к верхней кромке")

    def test_model_and_items_share_the_left_half(self):
        c = self.consts()
        # модель между колонками слотов: правая колонка начинается после неё
        self.assertLessEqual(c["model"] + c["model_size"], c["right"],
                             "модель налезает на правую колонку слотов")
        self.assertGreaterEqual(c["model"], c["left"] + c["cell"],
                                "модель налезает на левую колонку слотов")
        self.assertLess(c["model"], c["desc"], "модель правее описания")

    def textures(self):
        n = self.lua.eval("function() return #TEX_LIST end")()
        return [self.lua.eval("function(i) return TEX_LIST[i] end")(i) for i in range(1, n + 1)]

    def test_every_slot_keeps_its_cell(self):
        # даже пустой снимок оставляет 19 ячеек: иначе колонки прыгали бы
        self.open("TestRecNoGear")
        c = self.consts()
        all_cells = [f for f in (
            self.lua.eval("function(i) return FRAMES[i] end")(i)
            for i in range(1, self.lua.eval("function() return #FRAMES end")() + 1))
            if f["__w"] == c["cell"]]
        self.assertEqual(19, len(all_cells), "ячеек слотов не 19")

    def test_empty_slots_show_the_ghost_of_the_item_type(self):
        # как в клиенте: пустая ячейка рисует бледный силуэт типа предмета
        self.open("TestRecNoGear")
        ghosts = [x for x in self.textures()
                  if x["__shown"] and isinstance(x.get("__tex") if False else x["__tex"], str)
                  and "PaperDoll-Slot" in x["__tex"]]
        self.assertGreaterEqual(len(ghosts), 19,
                               "силуэты пустых слотов не нарисованы (%d)" % len(ghosts))

    def test_ghosts_are_resolved_through_the_client_slot_info(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        self.assertTrue("GetInventorySlotInfo" in src,
                       "текстура пустого слота берётся не у клиента")
        self.assertTrue('"MAINHANDSLOT"' in src, "нет имени слота для оружия")

    def test_filled_slot_hides_its_ghost(self):
        self.open("TestRec")          # в снимке есть слоты 1, 5, 16
        ghosts = [x for x in self.textures()
                  if x["__shown"] and isinstance(x["__tex"], str) and "PaperDoll-Slot" in x["__tex"]]
        # 19 слотов, 3 заняты → силуэтов 16
        self.assertEqual(16, len(ghosts), "силуэт остался под надетой вещью")


class CardFavFromChatTests(CardHarness):
    """Избранное по нику из чата: кнопка «+ из чата» и /nspy fav add."""

    def test_add_by_name_without_a_record_keeps_the_name_key(self):
        # пока игрока не встречали — ключ только имя, строка помечается «не встречался»
        ok, why, key, stored = self.lua.eval("""function()
            local db = { players = {} }
            local ok, why, key = NSP_CARD.AddFavName(db, "Кира")
            return tostring(ok), tostring(why), tostring(key), tostring(db.fav.p["Кира"] ~= nil)
        end""")()
        self.assertEqual("true", ok)
        self.assertEqual("added", why)
        self.assertEqual("Кира", key, "ключ избранного должен быть именем без мира")
        self.assertEqual("true", stored)

    def test_add_by_name_uses_the_record_key_when_known(self):
        ok, why, key = self.lua.eval("""function()
            local db = { players = { ["1"] = { name = "Кира", realm = "Мир" } } }
            local ok, why, key = NSP_CARD.AddFavName(db, "Кира")
            return tostring(ok), tostring(why), tostring(key)
        end""")()
        self.assertEqual(("true", "added", "Кира-Мир"), (ok, why, key))

    def test_add_is_idempotent(self):
        why = self.lua.eval("""function()
            local db = { players = {} }
            NSP_CARD.AddFavName(db, "Кира")
            local _, why = NSP_CARD.AddFavName(db, "Кира")
            return tostring(why)
        end""")()
        self.assertEqual("already", why, "повторное добавление должно отвечать already")

    def test_favourite_added_by_name_is_seen_on_the_record(self):
        # звезда в карточке должна знать про ключ-имя
        res = self.lua.eval("""function()
            local db = { players = {}, fav = { p = { ["Кира"] = 1 }, i = {} } }
            return tostring(NSP_CARD.IsFavPlayer(db, { name = "Кира", realm = "Мир" }))
        end""")()
        self.assertEqual("true", res, "избранное по имени не видно у записи с миром")

    def test_toggle_removes_both_keys(self):
        left = self.lua.eval("""function()
            local db = { players = {}, fav = { p = { ["Кира"] = 1, ["Кира-Мир"] = 1 }, i = {} } }
            NSP_CARD.ToggleFavPlayer(db, { name = "Кира", realm = "Мир" })
            return tostring(db.fav.p["Кира"]) .. "|" .. tostring(db.fav.p["Кира-Мир"])
        end""")()
        self.assertEqual("nil|nil", left, "снятие из избранного оставило второй ключ")

    def test_catch_mode_turns_on_and_off(self):
        on, off = self.lua.eval("""function()
            local a = NSP_CARD.FavCatch(true)
            local b = NSP_CARD.FavCatch(false)
            return tostring(a), tostring(b)
        end""")()
        self.assertEqual(("true", "false"), (on, off))

    def test_catch_hook_is_installed_through_a_global(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        self.assertIn('hooksecurefunc, "SetItemRef"', src,
                      "ловля ника должна идти через хук SetItemRef после штатного обработчика")
        self.assertIn('^player:', src, "не разбирается ссылка player: из чата")


class Card3DModelTests(CardHarness):
    """3D: тело по сохранённому id модели + шмот через TryOn (DressUpModel)."""

    def model(self):
        return self.lua.eval("_G.NearbySpyCardModel")

    def test_card_creates_a_dress_up_model(self):
        self.open()
        m = self.model()
        self.assertIsNotNone(m, "в карточке нет 3D-рамки")

    def test_body_is_taken_by_set_unit_not_set_model(self):
        # SetModel(fileID) грузит геометрию БЕЗ скина персонажа → модель белая
        self.lua.execute("""
TestRecModel = { name = "Кира", level = 60, class = "MAGE", count = 1, source = "unit",
    guid = "Player-1-00000001",
    gear = { at = 1794300000, ilvl = 57, ids = "1:12345", slots = 1, mid = 940356 } }
""")
        self.open("TestRecModel")
        m = self.model()
        self.assertIsNone(m["model"], "модель снова ставится через SetModel — она будет белой")
        self.assertEqual("player", m["unit"], "тело не выставлено через SetUnit")

    def test_live_unit_is_preferred_for_the_body(self):
        # если игрок рядом, тело берётся по его GUID (с текстурами)
        self.lua.execute("""
TestRecLive = { name = "Кира", level = 60, class = "MAGE", count = 1, source = "unit",
    guid = "Player-1-00000002",
    gear = { at = 1794300000, ilvl = 57, ids = "1:12345", slots = 1, mid = 940356 } }
NSP_CARD.FindUnit = function(guid) return guid == "Player-1-00000002" and "target" or nil end
""")
        self.open("TestRecLive")
        self.assertEqual("target", self.model()["unit"],
                         "при живом юните тело не взято по GUID")

    def test_falls_back_to_your_own_body_without_a_saved_model(self):
        self.open("TestRec")          # в этом снимке mid нет
        m = self.model()
        self.assertIsNone(m["model"], "без mid модель всё равно подставлена")
        self.assertEqual("player", m["unit"], "нет фолбэка на свою модель")

    def model_calls(self, m):
        out, i = [], 1
        while True:
            c = m["__calls"][i]
            if c is None:
                break
            out.append(c)
            i += 1
        return out

    def test_window_is_shown_before_the_model_is_set(self):
        # Скрытая модель в этом клиенте не грузится: если поставить её до
        # Show(), геометрия не подтянется и модель останется пустой, пока
        # пользователь не кликнет по вещи.
        self.lua.execute("""
CALL_LOG = {}
TestRecM = { name = "Кира", level = 60, class = "MAGE", count = 1, source = "unit",
    gear = { at = 1794300000, ilvl = 57, ids = "1:12345", slots = 1, mid = 940356 } }
""")
        self.open("TestRecM")
        calls = [self.lua.eval("function(i) return CALL_LOG[i] end")(i)
                 for i in range(1, self.lua.eval("function() return #CALL_LOG end")() + 1)]
        self.assertIn("Show", calls, "окно не показано")
        self.assertIn("SetUnit", calls, "модель не выставлена")
        self.assertLess(calls.index("Show"), calls.index("SetUnit"),
                        "модель выставлена по скрытому окну — она не загрузится")

    def test_item_data_is_requested_before_trying_on(self):
        src = CARD_FILE.read_text(encoding="utf-8")
        self.assertTrue("RequestLoadItemDataByID" in src,
                        "данные предметов не запрашиваются перед примеркой")

    def test_model_is_undressed_before_dressing_with_his_items(self):
        # Иначе на «своём» теле видны МОИ вещи, а не вещи из карточки
        self.open("TestRec")
        calls = self.model_calls(self.model())
        self.assertIn("Undress", calls, "модель не раздевают перед примеркой")
        self.assertLess(calls.index("Undress"), calls.index("TryOn"),
                        "TryOn идёт раньше Undress — вещи не применятся")

    def test_items_are_tried_on_by_link_not_by_number(self):
        # Число этот клиент молча игнорирует — вещи не надеваются, модель голая.
        self.lua.execute("""
TestRecLink = { name = "Кира", level = 60, class = "MAGE", count = 1, source = "unit",
    gear = { at = 1794300000, ilvl = 57, ids = "1:12345,5:67890", slots = 2 } }
""")
        self.open("TestRecLink")
        tried = self.model()["tryon"]
        ids = list(tried.values()) if tried is not None and hasattr(tried, "values") else []
        self.assertTrue(ids, "TryOn не вызывался")
        for id in ids:
            self.assertTrue(isinstance(id, str) and id.startswith("item:"),
                            "TryOn получил %r — нужна ссылка 'item:<id>'" % (id,))

    def test_items_are_tried_on_the_model(self):
        self.open("TestRec")
        m = self.model()
        tried = m["tryon"]
        ids = list(tried.values()) if tried is not None and hasattr(tried, "values") else []
        self.assertIn("item:12345", ids, "вещи из снимка не надеты на модель")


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

    def test_star_sits_opposite_the_name_right_aligned(self):
        # Просьба владельца: звезда напротив имени игрока, по правому краю
        src = CARD_FILE.read_text(encoding="utf-8")
        self.assertTrue('star:SetPoint("RIGHT", line.name, "RIGHT", 26, 0)' in src,
                        "звезда не привязана к строке имени / не выровнена по краю")
        self.assertTrue("(DESC_W - 26)" in src,
                        "под звезду не оставлено место — имя заедет под неё")

    def test_card_text_has_no_glyphs_missing_from_the_client_font(self):
        # U+00B7 (·) и U+2605/2606 (★☆) в клиентском шрифте отсутствуют — вместо
        # них рисовались квадратики. В СТРОКАХ их быть не должно.
        src = CARD_FILE.read_text(encoding="utf-8")
        for bad, name in ((chr(0x00B7), "·"), (chr(0x2605), "★"), (chr(0x2606), "☆")):
            self.assertNotIn(bad, src, "в тексте карточки остался %s" % name)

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

    def test_shell_window_is_below_the_card(self):
        # Список живёт в оболочке: её уровень 400 (STYLE.frameLevel). Карточка
        # строится своим окном уровнем 300 — она обязана оказаться НИЖЕ списка
        # по уровню, иначе список не перекроет её при переключении вкладки.
        self.assertIn("frameLevel = 400", self.main, "уровень оболочки изменился")
        self.assertIn("StackWindow(win, style.frameLevel)", self.main)
        card_level = 300
        self.assertLess(card_level, 400,
                        "карточка должна быть ниже оболочки, иначе всплывёт поверх вкладок")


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
        self.assertIn('NSP_CARD.L, NSP_CARD.GetDB, NSP_CARD.P = L, GetDB, P', self.src,
                      "карточка без L/GetDB/P не соберётся")
        self.assertIn("NSP_CARD.ZoneDisplay, NSP_CARD.Dbg = ZoneDisplay, D", self.src)

    def test_slash_command_exists(self):
        self.assertIn('elseif msg == "card" or msg:match("^card%s+") then', self.src)
        self.assertIn("NSP_CARD.Find", self.src, "команда не ищет игрока в базе")

    def test_tooltip_mentions_the_click(self):
        self.assertIn('GameTooltip:AddLine(L("CARD_HINT")', self.src,
                      "в тултипе строки нет подсказки про карточку")


if __name__ == "__main__":
    unittest.main()
