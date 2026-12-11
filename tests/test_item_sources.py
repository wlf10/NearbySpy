"""Item sources and favourites — Lua 5.1 harness.

Two features that must never invent data:

  - **sources**: the client has no server loot tables, so «where does it come
    from» is only what the addon itself observed — vendors whose window was
    opened (`db.world.vendors`), corpses it looted (`db.world.drops`) and
    recipes from an opened profession window (`db.world.crafts`). Nothing
    observed → the card must SAY so, not guess;
  - **favourites**: players and items, kept in SavedVariables (`db.fav`), keyed
    by name-realm and item id, so they survive a relog and a realm change with
    «?» must not split one player into two entries.

Run: lupavenv/bin/python tests/test_item_sources.py
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import ADDON_DIR

CARD_FILE = ADDON_DIR / "NearbySpy_Card.lua"
MAIN_FILE = ADDON_DIR / "NearbySpy.lua"

MOCK = r"""
FS_LIST, TEX_LIST = {}, {}
UISpecialFrames = {}
UIParent = {}
GameFontNormal, GameFontNormalSmall, GameFontNormalLarge = {tag="normal"}, {tag="small"}, {tag="large"}
TooltipLines = {}
TipNative = nil
TipOwner = nil
GameTooltip = {
    shown = false,
    SetOwner = function(self, owner) TipOwner = owner end,
    Show = function(self) self.shown = true end,
    IsShown = function(self) return self.shown end,
    GetOwner = function(self) return TipOwner end,
    SetItemByID = function(self, id) TipNative = id end,
    AddLine = function(self, text) TooltipLines[#TooltipLines + 1] = text end,
}

local function FontString()
    local fs = {}
    fs.SetText = function(self, t) self.__text = t end
    fs.GetText = function(self) return self.__text end
    fs.SetPoint = function() end
    fs.SetWidth = function() end
    fs.SetTextColor = function() end
    fs.SetJustifyH = function() end
    fs.SetWordWrap = function() end
    fs.SetFontObject = function() end
    fs.GetStringWidth = function(self, t) return #tostring(t) * 6 end
    fs.Show = function(self) self.__shown = true end
    fs.Hide = function(self) self.__shown = false end
    FS_LIST[#FS_LIST + 1] = fs
    return fs
end
local function Texture()
    local t = {}
    t.SetSize = function() end
    t.SetPoint = function() end
    t.SetAllPoints = function() end
    t.SetTexture = function(self, tex) self.__tex = tex end
    t.SetTexCoord = function(self, a, b, c, d) self.__tc = { a, b, c, d } end
    t.SetAtlas = function(self, atlas) self.atlas = atlas; return true end
    t.SetAlpha = function(self, v) self.__alpha = v end
    t.SetVertexColor = function(self, r, g, b, a) self.__vcol = { r, g, b, a } end
    t.SetColorTexture = function() end
    t.Show = function(self) self.__shown = true end
    t.Hide = function(self) self.__shown = false end
    TEX_LIST[#TEX_LIST + 1] = t
    return t
end
local function Frame()
    local f = { __shown = false }
    f.CreateTexture = function() return Texture() end
    f.CreateFontString = function() return FontString() end
    f.SetSize = function() end
    f.SetPoint = function() end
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
function CreateFrame() return Frame() end
function GetLocale() return "ruRU" end
function date() return "25.11.2026 14:32" end
function time() return 1794300600 end
function GetItemIcon() return nil end
"""

DB = r"""
TestDB = {
    itemNames = { ruRU = { ["12345"] = "Шлем", ["23456"] = "Кираса" }, },
    itemNamesLocale = "ruRU",
    fav = nil,
    world = {
        vendors = {
            v1 = { n = "Торговец А", zn = "Оргриммар", items = { [12345] = { id = 12345 } } },
        },
        drops = {
            [23456] = { n = { ["Кобольд"] = 4 }, zn = "Элвинн", last = 1794300000 },
        },
        crafts = {
            [34567] = { r = "Рецепт: стальной меч", prof = "Кузнечное дело", at = 1794300000 },
        },
    },
}
NSP_CARD.L = function(k) return k end
NSP_CARD.GetDB = function() return TestDB end
NSP_CARD.ClassColor = function() return 1, 1, 1 end
NSP_CARD.ClassName = function(f) return f end
NSP_CARD.ZoneDisplay = function() return "Оргриммар" end
"""


class CardBase(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(MOCK + "\n" + CARD_FILE.read_text(encoding="utf-8") + "\n" + DB)


class SourceTests(CardBase):
    def lines(self, item_id):
        out = self.lua.eval("NSP_CARD.SourceLines(TestDB, %d)" % item_id)
        return [out[i] for i in range(1, len(out) + 1)]

    def test_vendor_source_is_named_with_zone(self):
        lines = self.lines(12345)
        self.assertTrue(any("SRC_SOLD" in l and "Торговец А" in l and "Оргриммар" in l for l in lines),
                        "торговец не показан: %r" % (lines,))

    def test_drop_source_is_named_with_counter(self):
        lines = self.lines(23456)
        self.assertTrue(any("SRC_DROP" in l and "Кобольд" in l and "x4" in l for l in lines),
                        "источник добычи не показан: %r" % (lines,))

    def test_drop_metadata_is_not_read_as_a_source(self):
        # zn/last лежат рядом с counters; они НЕ должны попасть в список
        lines = self.lines(23456)
        self.assertFalse(any("last" in l or "Элвинн" in l for l in lines),
                         "метаданные записи выведены как источник: %r" % (lines,))

    def test_craft_source_is_named_with_profession(self):
        lines = self.lines(34567)
        self.assertTrue(any("SRC_CRAFT" in l and "стальной меч" in l and "Кузнечное" in l for l in lines),
                        "рецепт не показан: %r" % (lines,))

    def test_unknown_item_has_no_invented_source(self):
        self.assertEqual([], self.lines(999999), "для неизвестного предмета источник выдуман")

    def test_source_list_is_bounded(self):
        self.lua.execute("""
TestDB.world.crafts[12345] = { r = "Рецепт", prof = "Портняжное дело" }
TestDB.world.drops[12345] = { n = { ["Моб1"] = 1, ["Моб2"] = 2 }, last = 1, zn = "X" }
""")
        self.assertLessEqual(len(self.lines(12345)), 3, "источников показано больше лимита")


class TooltipTests(CardBase):
    """Тултип строки вещи: имя, источники и подсказка про избранное."""

    def lines(self, item_id, anchor="true"):
        self.lua.execute("TooltipLines = {}")
        # SetOwner ждёт фрейм; в моке подойдёт любой объект с методами
        self.lua.execute("Anchor = CreateFrame('Button')")
        self.lua.eval("NSP_CARD.ShowItemTooltip(Anchor, TestDB, %d)" % item_id)
        n = self.lua.eval("function() return #TooltipLines end")()
        return [self.lua.eval("function(i) return TooltipLines[i] end")(i) for i in range(1, n + 1)]

    def test_known_item_shows_name_and_source(self):
        # Имя и характеристики рисует РОДНОЙ тултип по id, наши строки идут ниже:
        # проверяем, что запрос был, а источник на месте.
        lines = self.lines(12345)
        self.assertEqual(12345, self.lua.eval("TipNative"),
                         "родной тултип по id не запрошен")
        self.assertTrue(any("SRC_SOLD" in l for l in lines), "источник не в тултипе: %r" % (lines,))

    def test_unknown_source_is_stated(self):
        lines = self.lines(999999)
        self.assertTrue(any("SRC_UNKNOWN" in l for l in lines),
                        "неизвестный источник не назван: %r" % (lines,))

    def test_hint_follows_the_favourite_state(self):
        self.assertTrue(any("CARD_FAV_ADD" in l for l in self.lines(12345)))
        self.lua.eval("NSP_CARD.ToggleFavItem(TestDB, 12345)")
        self.assertTrue(any("CARD_FAV_DEL" in l for l in self.lines(12345)),
                        "у избранного предмета нет подсказки «убрать»")


class NativeTooltipTests(CardBase):
    """Характеристики вещи — родным тултипом клиента, а не своим парсером."""

    def show(self, item_id):
        self.lua.execute("TooltipLines = {} TipNative = nil")
        self.lua.execute("Anchor2 = CreateFrame('Button')")
        self.lua.eval("NSP_CARD.ShowItemTooltip(Anchor2, TestDB, %d)" % item_id)

    def test_native_item_tooltip_is_used(self):
        self.show(12345)
        self.assertEqual(12345, self.lua.eval("TipNative"),
                         "родной тултип по id не запрошен — характеристик не будет")

    def test_our_lines_are_appended_below_the_native_ones(self):
        self.show(12345)
        n = self.lua.eval("function() return #TooltipLines end")()
        lines = [self.lua.eval("function(i) return TooltipLines[i] end")(i) for i in range(1, n + 1)]
        self.assertTrue(any("SRC_SOLD" in l for l in lines), "источник потерялся: %r" % (lines,))
        self.assertTrue(any("CARD_FAV" in l for l in lines), "подсказка избранного потерялась")

    def test_falls_back_to_a_name_line_without_the_native_call(self):
        self.lua.execute("GameTooltip.SetItemByID = nil; GameTooltip.AddLine_old = GameTooltip.AddLine")
        self.show(12345)
        n = self.lua.eval("function() return #TooltipLines end")() 
        lines = [self.lua.eval("function(i) return TooltipLines[i] end")(i) for i in range(1, n + 1)]
        self.assertTrue(any("Шлем" in l for l in lines), "без родного тултипа нет даже имени: %r" % (lines,))


class FavouriteTests(CardBase):
    def test_player_toggle_round_trip(self):
        self.lua.execute("Rec = { name = 'Волк', realm = 'CAMWOW EU5 Realm 1 PvE' }")
        self.assertFalse(self.lua.eval("NSP_CARD.IsFavPlayer(TestDB, Rec)"))
        self.assertTrue(self.lua.eval("NSP_CARD.ToggleFavPlayer(TestDB, Rec)"), "не добавилось в избранное")
        self.assertTrue(self.lua.eval("NSP_CARD.IsFavPlayer(TestDB, Rec)"))
        self.assertFalse(self.lua.eval("NSP_CARD.ToggleFavPlayer(TestDB, Rec)"), "не убралось из избранного")
        self.assertFalse(self.lua.eval("NSP_CARD.IsFavPlayer(TestDB, Rec)"))

    def test_unknown_realm_does_not_split_the_player(self):
        self.lua.execute("""
A = { name = "Волк", realm = "?" }
B = { name = "Волк" }
""")
        self.assertEqual(self.lua.eval("NSP_CARD.PlayerKey(A)"), self.lua.eval("NSP_CARD.PlayerKey(B)"),
                         "мир «?» даёт отдельный ключ — один игрок попадёт дважды")

    def test_item_toggle_round_trip(self):
        self.assertFalse(self.lua.eval("NSP_CARD.IsFavItem(TestDB, 12345)"))
        self.assertTrue(self.lua.eval("NSP_CARD.ToggleFavItem(TestDB, 12345)"))
        self.assertTrue(self.lua.eval("NSP_CARD.IsFavItem(TestDB, 12345)"))
        self.lua.eval("NSP_CARD.ToggleFavItem(TestDB, 12345)")
        self.assertFalse(self.lua.eval("NSP_CARD.IsFavItem(TestDB, 12345)"))

    def test_favourites_live_in_saved_variables_shape(self):
        self.lua.execute("Rec2 = { name = 'Лис', realm = 'R' }")
        self.lua.eval("NSP_CARD.ToggleFavPlayer(TestDB, Rec2)")
        self.lua.eval("NSP_CARD.ToggleFavItem(TestDB, 23456)")
        self.assertIsNotNone(self.lua.eval("TestDB.fav.p"), "игроки не легли в db.fav.p")
        self.assertIsNotNone(self.lua.eval("TestDB.fav.i"), "предметы не легли в db.fav.i")

    def test_favourites_open_switches_the_shell_tab(self):
        # Своего окна у избранного больше нет (этап 7): открытие переключает
        # вкладку оболочки и больше ничего не делает.
        self.lua.eval("NSP_CARD.ToggleFavItem(TestDB, 12345)")
        self.lua.execute("""
SELECTED = ""
NSPSHELL = { Select = function(key) SELECTED = key; return true end }
""")
        self.assertTrue(self.lua.eval("NSP_CARD.OpenFavorites()"), "вкладка не открылась")
        self.assertEqual("favs", str(self.lua.eval("SELECTED")))

    def test_favourites_without_the_shell_report_failure(self):
        self.lua.execute("NSPSHELL = nil")
        self.assertFalse(self.lua.eval("NSP_CARD.OpenFavorites()"),
                         "без оболочки открывать нечего — обязан вернуться false")


class LootCollectorTests(unittest.TestCase):
    """WR.CollectLoot: «с кого падает» пишется только по факту лута."""

    PRELUDE = r"""
WR = {}
WORLD_LIM = { drops = 2, perDrop = 2 }
TestDB = { world = {}, debug = {} }
function GetDB() return TestDB end
function PlayerZone() return "Элвинн" end
function DbgErr() end
function time() return 1000 end
FISH = false
LOOT_SLOTS = 2
NO_SOURCE = false
function IsFishingLoot() return FISH end
function GetNumLootItems() return LOOT_SLOTS end
function GetLootSlotLink(i) return "|cff9d9d9d|Hitem:100:0:0:0|h[Лом]|h|r" end
function UnitExists(u) return (not NO_SOURCE) and u == "target" end
function UnitName(u) return "Кобольд-рудокоп", nil end
"""

    def setUp(self):
        src = MAIN_FILE.read_text(encoding="utf-8")
        start = src.index("-- CollectLoot — ")
        end = src.index("-- ScanRecipes — ")
        # CanRead — настоящий помощник аддона: CollectLoot сравнивает имя
        # источника, а секретная строка на таком сравнении бросает исключение
        helper_start = src.index("local function CanRead(v)")
        helper_end = src.index("\nend\n", helper_start) + len("\nend\n")
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(self.PRELUDE + "\n" + src[helper_start:helper_end]
                         + "\n" + src[start:end])

    def test_loot_writes_the_source_of_the_item(self):
        self.lua.eval("WR.CollectLoot()")
        cnt = self.lua.eval("TestDB.world.drops[100].n['Кобольд-рудокоп']")
        self.assertEqual(2, cnt, "источник добычи не записан")

    def test_loot_records_the_zone(self):
        self.lua.eval("WR.CollectLoot()")
        self.assertEqual("Элвинн", self.lua.eval("TestDB.world.drops[100].zn"))

    def test_fishing_loot_is_not_recorded_as_a_kill(self):
        self.lua.execute("FISH = true")
        self.lua.eval("WR.CollectLoot()")
        self.assertIsNone(self.lua.eval("TestDB.world.drops and TestDB.world.drops[100]"),
                          "рыбалка попала в таблицу добычи с трупов")

    def test_without_a_source_name_nothing_is_written(self):
        self.lua.execute("NO_SOURCE = true")
        self.lua.eval("WR.CollectLoot()")
        self.assertIsNone(self.lua.eval("TestDB.world.drops and TestDB.world.drops[100]"),
                          "запись без источника — это догадка, её быть не должно")

    def test_sources_per_item_are_capped(self):
        self.lua.execute("WORLD_LIM.perDrop = 1")
        self.lua.eval("WR.CollectLoot()")
        self.lua.execute("UnitName = function() return 'Второй моб', nil end")
        self.lua.execute("LOOT_SLOTS = 1")
        self.lua.eval("WR.CollectLoot()")
        n = self.lua.eval("function() local c = 0; for _ in pairs(TestDB.world.drops[100].n) do c = c + 1 end; return c end")()
        self.assertLessEqual(n, 1, "источников на предмет больше лимита")


class SourceWiringTests(unittest.TestCase):
    def setUp(self):
        self.src = MAIN_FILE.read_text(encoding="utf-8")

    def test_events_for_sources_are_registered(self):
        for ev in ("TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "LOOT_OPENED"):
            self.assertIn('RegisterEvent("%s")' % ev, self.src, "нет события %s" % ev)

    def test_handlers_call_the_collectors(self):
        self.assertIn("pcall(WR.CollectLoot)", self.src, "лут не собирается")
        self.assertIn("pcall(WR.ScanRecipes)", self.src, "рецепты не собираются")

    def test_favourites_are_marked_in_the_list_and_reachable_by_command(self):
        self.assertIn('row.fav:SetText', self.src, "в строке списка нет звезды избранного")
        self.assertTrue('elseif msg == "fav"' in self.src, "нет команды /nspy fav")
        self.assertIn('AddFavName', self.src, "нет добавления в избранное по имени")
        self.assertIn("NSP_CARD.OpenFavorites", self.src, "команда не открывает окно избранного")


if __name__ == "__main__":
    unittest.main()
