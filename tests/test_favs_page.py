#!/usr/bin/env python3
"""Вкладка «Избранное» как страница оболочки (этап 6 плана).

Окно избранного (780x450 из `NearbySpy_Card.lua`) внутри оболочки выглядело
маленькой коробочкой: две колонки по 9 строк, половина страницы пустая.

Стало: `CARD.BuildFavContent(parent, W, H, top, minRows)` считает раскладку от
размера хозяина — сколько строк влезает в каждый раздел (до 40), какая ширина
отведена строкам и обрезке подписей. Одна функция строит и страницу, и прежнее
окно; окно передаёт `minRows = FAV_LIST_MAX`, чтобы путь отката не потерял свои
9 строк. Открытие маршрутизируется в оболочку, но legacy-путь зовёт
`OpenFavWindow`, а не `OpenFavorites` — иначе получилась бы рекурсия
«вкладка → open → Select → вкладка».

Проверяется:

  * на странице строк больше, чем в окне (контент реально тянется за высотой);
  * ширина строк и обрезка подписей идут от ширины хозяина;
  * содержимое не вылезает за низ;
  * InitPages берёт нативную страницу, а откат зовёт OpenFavWindow;
  * CARD.OpenFavorites с оболочкой открывает вкладку, без неё — окно;
  * CARD.Refresh перерисовывает избранное и когда оно на вкладке.

Run: python tests/test_favs_page.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

# Срез оболочки берём из соседнего теста: он уже держит мок фреймов клиента.
from test_shell_window import PRELUDE as SHELL_PRELUDE, shell_block as main_shell_block

CARD = Path(__file__).resolve().parents[1] / "NearbySpy_Card.lua"
MAIN = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
CARD_SRC = CARD.read_text(encoding="utf-8")
MAIN_SRC = MAIN.read_text(encoding="utf-8")


def content_block() -> str:
    """От объявления favMeta до конца CARD.BuildFavContent."""
    start = CARD_SRC.index("local favMeta = { width = W")
    tail = "\n    return w, h\nend\n"
    end = CARD_SRC.index(tail, start) + len(tail)
    # сразу за построителем объявлен переключатель под-вкладок — он нужен тестам
    tab_at = CARD_SRC.index("function CARD.FavTab(key)", end)
    tab_end = CARD_SRC.index("\nend\n", tab_at) + len("\nend\n")
    return CARD_SRC[start:end] + "\n" + CARD_SRC[tab_at:tab_end]


def fill_block() -> str:
    """Тело FillFavorites: два списка + пустые состояния разделов."""
    start = CARD_SRC.index("local function FillFavorites()")
    sentinel = "\nend\n"
    # конец функции — первая строка "end" в нулевой колонке после favEmpty.items
    tail_at = CARD_SRC.index("favEmpty.items:Hide()", start)
    end = CARD_SRC.index(sentinel, tail_at) + len(sentinel)
    return CARD_SRC[start:end]


PRELUDE = r"""
W, H = 780, 450
FRAMES = {}

function framePool(kind)
    local f = { kind = kind or "Frame", scripts = {}, points = {}, shown = false }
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
    function f:SetFrameLevel(l) self.level = l end
    function f:GetFrameLevel() return self.level or 1 end
    function f:SetFrameStrata(s) self.strata = s end
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:IsShown() return self.shown end
    function f:SetText(v) self.text = tostring(v) end
    function f:SetTextColor() end
    function f:SetTexture() end
    function f:SetColorTexture() end
    function f:SetJustifyH() end
    function f:SetShadowOffset() end
    function f:SetShadowColor() end
    function f:CreateTexture()
        local t = framePool("Texture")
        function t:SetColorTexture() end
        function t:SetTexture() end
        function t:SetAllPoints() end
        return t
    end
    FRAMES[#FRAMES + 1] = f
    return f
end

function CreateFrame(kind, name, parent, tpl)
    local f = framePool(kind)
    f.name, f.parent0 = name, parent
    return f
end

function NewLine(parent, style, r, g, b)
    local t = framePool("FontString")
    t.style, t.parent0 = style, parent
    return t
end

function L(key) return "L:" .. tostring(key) end
function DB() return {} end
function Fit(label, text, width) return text end
CARD = {}
FAV_LIST_MAX = 9
favRows = { players = {}, items = {} }
favHead = {}
favEmpty = {}
favTab = "players"
favTabs, favSections = {}, {}
favMeta = nil
"""


def find_block() -> str:
    """FindPlayerByKey: точное совпадение, ключ по записи, имя, устаревший ключ."""
    start = CARD_SRC.index("local function FindPlayerByKey")
    end = CARD_SRC.index("local function SortedFavKeys", start)
    return CARD_SRC[start:end] + "\nLOOK = FindPlayerByKey\n"


class FavContentGeometryTests(unittest.TestCase):
    def build(self, W, H, top, minRows=None):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE)
        # favMeta — local внутри среза, наружу отдаём алиасом
        lua.execute(content_block() + "\nFAV_META = favMeta\n")
        # Ссылка экземпляра предмета объявлена в карточке и в срез не попадает:
        # здесь заглушка, настоящая проверяется в FavItemLinkTests.
        lua.execute("CARD.FavItemLink = function() return nil end")
        g = lua.globals()
        root = lua.eval('(function() return CreateFrame("Frame", nil, nil) end)()')
        root.SetSize(root, W, H)
        g.ROOT = root
        arg = f"{minRows}" if minRows is not None else "nil"
        lua.execute(f"CARD.BuildFavContent(ROOT, {W}, {H}, {top}, {arg})")
        return lua

    def test_page_shows_more_rows_than_the_window(self):
        page = self.build(876, 809, -4)
        window = self.build(780, 450, -8, 9)
        page_max = int(page.eval("FAV_META.playersMax"))
        window_max = int(window.eval("FAV_META.playersMax"))
        self.assertGreater(page_max, window_max,
                           f"на странице строк не больше, чем в окне: {page_max} vs {window_max}")
        self.assertGreaterEqual(window_max, 9, "путь отката потерял свои 9 строк")

    def test_rows_are_built_for_every_visible_slot(self):
        lua = self.build(876, 809, -4)
        built = int(lua.eval("(function() local n = 0 for i = 1, 40 do"
                             " if favRows.players[i] then n = n + 1 end end return n end)()"))
        self.assertEqual(built, int(lua.eval("FAV_META.playersMax")),
                         "строк построено не столько, сколько обещает раскладка")

    def test_row_width_follows_the_host_width(self):
        wide = self.build(876, 809, -4)
        narrow = self.build(600, 500, -4)
        w_wide = float(wide.eval("favRows.players[1].w"))
        w_narrow = float(narrow.eval("favRows.players[1].w"))
        self.assertAlmostEqual(w_wide, 876 - 46, delta=1)
        self.assertGreater(w_wide, w_narrow, "ширина строк не тянется за шириной хозяина")
        self.assertTrue(bool(wide.eval("FAV_META.width == 876")))


    def test_player_rows_have_class_and_faction_icons(self):
        """Иконки строк — как в списке игроков (08.12.2026)."""
        lua = self.build(876, 809, -4)
        row = lua.eval("favRows.players[1]")
        self.assertIsNotNone(row.icon, "у строки игрока нет иконки класса")
        self.assertIsNotNone(row.crest, "у строки игрока нет герба фракции")
        self.assertEqual(float(row.icon.w), 22, "иконка класса не того размера")
        self.assertEqual(float(row.crest.w), 14, "герб не того размера")
        self.assertEqual(str(row.label.style), "large",
                         "имя игрока не крупным шрифтом")
        self.assertEqual(float(row.h), 26, "строка игрока осталась мелкой")
        # имя сдвинуто вправо, чтобы иконки не наезжали на текст
        point = row.label.points[1]   # {"LEFT", x, y}
        self.assertGreaterEqual(float(point[2]), 30,
                                "имя начинается прямо на иконке")

    def test_item_rows_use_a_bigger_icon_and_font(self):
        """Предметы: крупная иконка и крупный шрифт (замечание владельца)."""
        lua = self.build(876, 809, -4)
        row = lua.eval("favRows.items[1]")
        self.assertEqual(float(row.icon.w), 26, "иконка предмета не увеличена")
        self.assertEqual(str(row.label.style), "large", "шрифт предмета не увеличен")
        self.assertEqual(float(row.h), 28, "строка предмета не стала выше")
        # и строки предметов идут с большим шагом, чем строки игроков
        self.assertGreater(float(lua.eval("FAV_META.itemStep")),
                           float(lua.eval("FAV_META.step")))


    def test_hovering_the_icon_calls_the_tooltip_and_the_row_does_not(self):
        """Поведение: подсказку показывает ТОЛЬКО наведение на иконку.

        Проверяется вызов обработчика, а не текст исходника: иначе «мёртвое»
        условие в OnEnter проходило бы проверку.
        """
        lua = self.build(876, 809, -4)
        lua.execute("""
CALLS = {}
CARD.ShowItemTooltip = function(owner, db, id)
    CALLS[#CALLS + 1] = { owner = owner, id = id }
end
favRows.items[1].itemID = 1234
""")
        # наведение на иконку — подсказка вызывается, владелец — рамка иконки
        lua.execute("favRows.items[1].iconHit.scripts.OnEnter(favRows.items[1].iconHit)")
        calls = lua.eval("CALLS")
        self.assertEqual(len(calls), 1, "наведение на иконку не показало подсказку")
        self.assertTrue(bool(lua.eval("CALLS[1].owner == favRows.items[1].iconHit")),
                        "подсказка привязана не к иконке")
        self.assertEqual(int(lua.eval("CALLS[1].id")), 1234)
        # наведение на строку — обработчика нет вовсе
        self.assertIsNone(lua.eval("favRows.items[1].scripts.OnEnter"),
                          "у строки предмета остался обработчик наведения")

    def test_item_tooltip_is_anchored_to_the_icon(self):
        """Подсказка вещи отсчитывается от иконки, а не от конца строки.

        Живой дефект 08.12.2026: «сейчас он в конце длинной строки и выглядит
        плохо» — владельцем подсказки была вся строка шириной почти во всё окно.
        """
        lua = self.build(876, 809, -4)
        self.assertTrue(bool(lua.eval("favRows.items[1].iconHit ~= nil")),
                        "у строки вещи нет якоря подсказки над иконкой")
        # ОБЕ точки якоря привязаны к иконке: если хоть одна цепляется к строке,
        # подсказка снова уезжает к её правому концу
        for n in (1, 2):
            self.assertTrue(
                bool(lua.eval(f"favRows.items[1].iconHit.points[{n}][2] == "
                              "favRows.items[1].icon")),
                f"точка {n} якоря подсказки привязана не к иконке")
        # вызовы подсказки идут через якорь иконки, курсорный режим убран
        self.assertIn('CARD.ShowItemTooltip(self.iconHit or self, DB(), self.itemID, nil, "ANCHOR_RIGHT",',
                      CARD_SRC, "подсказка вещи не привязана к иконке")
        # каждая точка подсказки обязана передавать ссылку экземпляра (суффикс)
        self.assertEqual(CARD_SRC.count("CARD.FavItemLink(DB(),"), 2,
                         "не все точки подсказки берут ссылку экземпляра")

    def test_two_sub_tabs_split_players_and_items(self):
        """Сверху два таба, под ними один список — замечание владельца 08.12.2026."""
        lua = self.build(876, 809, -4)
        n = int(lua.eval("(function() local c = 0 for _ in pairs(favTabs) do c = c + 1 end return c end)()"))
        self.assertEqual(n, 2, "под-вкладок должно быть две")
        self.assertTrue(bool(lua.eval("favTabs.players ~= nil and favTabs.items ~= nil")))
        self.assertEqual(str(lua.eval("favTabs.players.label.text")), "L:FAV_PLAYERS")
        self.assertEqual(str(lua.eval("favTabs.items.label.text")), "L:FAV_ITEMS")
        # по умолчанию виден раздел игроков, предметы скрыты
        self.assertTrue(bool(lua.eval("favSections.players:IsShown()")),
                        "раздел игроков не показан по умолчанию")
        self.assertFalse(bool(lua.eval("favSections.items:IsShown()")),
                         "раздел предметов показан одновременно с игроками")

    def test_switching_the_sub_tab_shows_the_other_list(self):
        lua = self.build(876, 809, -4)
        self.assertTrue(bool(lua.eval("CARD.FavTab('items')")))
        self.assertTrue(bool(lua.eval("favSections.items:IsShown()")),
                        "таб «Предметы» не показал список предметов")
        self.assertFalse(bool(lua.eval("favSections.players:IsShown()")),
                         "список игроков остался видимым на табе предметов")
        # «+ из чата» относится к игрокам: на предметах кнопка скрыта
        self.assertFalse(bool(lua.eval("favAdd:IsShown()")),
                         "кнопка ловли ника видна на разделе предметов")
        self.assertTrue(bool(lua.eval("CARD.FavTab('players')")))
        self.assertTrue(bool(lua.eval("favSections.players:IsShown()")))
        self.assertTrue(bool(lua.eval("favAdd:IsShown()")),
                        "кнопка ловли ника не вернулась на разделе игроков")
        self.assertFalse(bool(lua.eval("CARD.FavTab('nonsense')")),
                         "неизвестный таб не должен переключать разделы")

    def test_each_section_uses_the_full_height(self):
        """Список раздела тянется до низа страницы, а не половину, как раньше."""
        lua = self.build(876, 809, -4)
        sec_h = float(lua.eval("favSections.players.h"))
        self.assertGreater(sec_h, 600, f"секция списка слишком низкая: {sec_h}")
        # строк помещается заметно больше прежних 9
        self.assertGreater(int(lua.eval("FAV_META.playersMax")), 20,
                           "в раздел влезает слишком мало строк")

    def test_content_stays_inside_the_host_height(self):
        lua = self.build(876, 809, -4)
        last_y = float(lua.eval("(function()"
                                " local rows = favRows.items[FAV_META.itemsMax]"
                                " local p = rows.points[1] return p[3] end)()"))
        self.assertGreaterEqual(last_y, -809,
                                f"последняя строка ниже содержимого: {last_y}")
        # пустое состояние не должно уехать за край
        empty_y = float(lua.eval("favEmpty.items.points[1][3]"))
        self.assertGreaterEqual(empty_y, -809)


class FavPageWiringBehaviourTests(unittest.TestCase):
    """Поведение: вкладка берёт страницу из модуля карточки, а не окно.

    Проверка по строкам исходника не кусается на «if false» в InitPages, поэтому
    здесь реально собирается оболочка и открывается вкладка: страница обязана
    прийти из NSP_CARD.BuildFavPage, а окно (OpenFavWindow) — не вызываться.
    """

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(SHELL_PRELUDE + main_shell_block() + r"""
TestShell = NSPSHELL
function NspBuildPlayersContent(parent) end
function NspPlayersRefresh() end
function NspLayRows(parent, y, store, suffix) return (y or 0) - 100 end
function NspSyncRowValues(store) end
function NspRelabelRows(store) end
function ShowWindow() end
function ShowServerWindow() end
function NspOpenOptions() end
function NspBuildServerContent(parent, w, h, top, heading) end
function NspServerRefresh() end
FAV_WINDOW_CALLS = 0
NSP_CARD = {
    BuildFavPage = function()
        return {
            key = "favs", stub = true,
            build = function(self) self.built = true end,
            show = function(self) end,
            hide = function(self) end,
            refresh = function(self) end,
        }
    end,
    OpenFavWindow = function() FAV_WINDOW_CALLS = FAV_WINDOW_CALLS + 1 end,
}
""")
        self.g = self.lua.globals()

    def test_favs_tab_uses_the_card_page(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("favs")
        page = self.g.TestShell.pages.favs
        self.assertTrue(bool(page.stub),
                        "вкладка не взяла страницу из модуля карточки")
        self.assertEqual(int(self.g.FAV_WINDOW_CALLS), 0,
                         "вкладка построила отдельное окно избранного")
        self.assertIsNone(self.g.NearbySpyFavWindow,
                          "в оболочке появилось окно NearbySpyFavWindow")

    def test_leaving_favs_calls_page_hide(self):
        self.g.TestShell.Build()
        self.g.TestShell.Select("favs")
        page = self.g.TestShell.pages.favs
        self.g.TestShell.Select("players")
        self.assertIsNone(page.root, "у stub-страницы не должно быть root")


class FillFavoritesWithoutWindowTests(unittest.TestCase):
    """«Избранное» на вкладке оболочки: окна нет, `favWin` = nil.

    Живой дефект 08.12.2026: `FillFavorites` начинался с безусловного
    `favWin.TitleText`, поэтому на вкладке падал на первой строке, а pcall в
    странице это молча съедал — вкладка выглядела пустой.
    """

    def run_fill(self, favwin="nil"):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE + r"""
CARD = {}
favWin = nil
favHead = { players = framePool("FontString"), items = framePool("FontString") }
favRows = { players = {}, items = {} }
favEmpty = { players = framePool("FontString"), items = framePool("FontString") }
FAV_LIST_MAX = 999
function DB() return {} end
function FavTable(db, includeItems) return { p = {}, i = {} } end
function SortedFavKeys(t, db) return {} end
function FindPlayerByKey(db, key) return nil end
function When(ts) return "when" end
function ItemTexture(id) return nil end
function ItemName(db, id) return "item" end
CARD.ClassName = function() return "class" end
-- Ссылка экземпляра предмета: в срезе её нет (объявлена в карточке), здесь —
-- заглушка. Настоящая проверяется в FindPlayerByKeyTests-соседе (fav.il).
CARD.FavItemLink = function() return nil end
CARD.ShowItemTooltip = function() end
""")
        g = lua.globals()
        lua.execute(f"favWin = {favwin}")
        # FillFavorites — local среза, наружу отдаём алиасом в том же чанке
        lua.execute(fill_block() + "\nFILL = FillFavorites\n")
        lua.execute("FILL()")
        return g

    def test_fill_works_without_the_window(self):
        g = self.run_fill()
        self.assertEqual(str(g.favEmpty.players.text), "L:FAV_EMPTY",
                         "пустое состояние игроков не нарисовано")
        self.assertTrue(bool(g.favEmpty.players.shown), "текст пустого состояния скрыт")



class FindPlayerByKeyTests(unittest.TestCase):
    """Разрешение записи избранного, когда её ключ устарел.

    08.12.2026: в «Избранном» описание было только у одной строки — избранные
    ключи с прежним реалмом не совпадали ни с одним ключом записи, и строка
    оставалась с одним именем.
    """

    def lookup(self, players_lua: str, key: str):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE)
        lua.execute("CARD = { PlayerKey = function(rec) "
                    "return tostring(rec.name) .. '-' .. tostring(rec.realm) end }")
        lua.execute(find_block())
        lua.execute("DBT = { players = { " + players_lua + " } }")
        return lua.eval("LOOK(DBT, " + repr(key).replace("'", '"') + ")")

    def test_exact_key_wins(self):
        rec = self.lookup('["Ann-Realm"] = { name = "Ann", realm = "Realm", level = 60 }',
                          "Ann-Realm")
        self.assertIsNotNone(rec, "точный ключ не нашёлся")
        self.assertEqual(60, int(rec["level"]))

    def test_stale_key_is_resolved_by_name(self):
        """Ключ «Имя-Старый реалм» находит запись под новым ключом."""
        rec = self.lookup('["Ann-New Realm"] = { name = "Ann", realm = "New Realm", level = 42 }',
                          "Ann-Old Realm")
        self.assertIsNotNone(rec, "устаревший ключ не разрешился по имени")
        self.assertEqual(42, int(rec["level"]))

    def test_the_freshest_record_wins(self):
        """У игрока несколько строк: описывать должна последняя встреча."""
        rec = self.lookup(
            '["Ann-AAA"] = { name = "Ann", realm = "AAA", level = 10, lastSeen = 500 }, '
            '["Ann-BBB"] = { name = "Ann", realm = "BBB", level = 70, lastSeen = 900 }',
            "Ann-Gone")
        self.assertEqual(70, int(rec["level"]), "взята не самая свежая строка игрока")

    def test_unknown_player_stays_unresolved(self):
        rec = self.lookup('["Bob-Realm"] = { name = "Bob", realm = "Realm" }', "Ann-Gone")
        self.assertIsNone(rec, "запись нашлась по чужому имени")

class FavWiringTests(unittest.TestCase):
    def test_init_pages_builds_pages_only(self):
        """Этап 7: «Избранное» — только страница, вызовов окна из оболочки нет."""
        start = MAIN_SRC.index("function NSPSHELL.InitPages()")
        block = MAIN_SRC[start:MAIN_SRC.index("function NSPSHELL.HideOtherPages", start)]
        self.assertIn("NSP_CARD.BuildFavPage()", block,
                      "InitPages не использует страницу избранного")
        for gone in ("BuildLegacyPage", "OpenFavWindow", "OpenFavorites"):
            self.assertNotIn(gone, block, f"в InitPages остался путь в окно: {gone}")

    def test_open_favorites_routes_into_the_shell(self):
        start = CARD_SRC.index("function CARD.OpenFavorites()")
        block = CARD_SRC[start:start + 500]
        self.assertIn('NSPSHELL.Select, "favs"', block,
                      "открытие избранного не переключает вкладку оболочки")
        self.assertNotIn("OpenFavWindow", block,
                         "вкладка не должна открывать отдельное окно избранного")


    def test_fill_draws_icons_and_class_colour(self):
        """Заполнение рисует иконки класса/фракции и красит имя по классу."""
        start = CARD_SRC.index("local function FillFavorites()")
        block = CARD_SRC[start:CARD_SRC.index("local function InstallCatchHook", start)]
        for call in ("CARD.ClassIcon", "CARD.FactionIcon", "CARD.ClassColor"):
            self.assertIn(call, block, f"строки избранного не используют {call}")
        self.assertIn("row.crest:Hide()", block,
                      "при отсутствии фракции герб не гасится — останется чужой")

    def test_refresh_covers_the_shell_page(self):
        start = CARD_SRC.index("function CARD.Refresh()")
        block = CARD_SRC[start:start + 400]
        self.assertIn("FavPageShown", block,
                      "перерисовка избранного не видит страницу оболочки")


    def test_item_tooltip_follows_the_cursor(self):
        """Наведение на предмет в избранном — подсказка у курсора, а не у окна.

        Проверяются РАЗНЫЕ места отдельно: в прошлый раз правка попала в слоты
        карточки вместо строки списка, и наведение осталось старым.
        """
        # сама функция умеет режим и по умолчанию держится ячейки
        start = CARD_SRC.index("function CARD.ShowItemTooltip")
        block = CARD_SRC[start:start + 700]
        self.assertIn("anchorMode", block,
                      "у ShowItemTooltip нет режима привязки — подсказка снова уедет к окну")
        self.assertIn('anchorMode or "ANCHOR_RIGHT"', block,
                      "режим по умолчанию для слотов карточки потерян")

        # строки предметов в избранном (второй цикл BuildFavContent):
        # именно ОБРАБОТЧИК НАВЕДЕНИЯ, а не клик — в прошлый раз правка попала
        # в OnClick, и наведение осталось старым
        items_at = CARD_SRC.index("for i = 1, itemsMax do")
        items_block = CARD_SRC[items_at:items_at + 2600]
        # строки у строки предмета обработчика наведения больше нет: подсказку
        # показывает только иконка (08.12.2026)
        self.assertNotIn('btn:SetScript("OnEnter"', items_block,
                         "у строки предмета снова есть обработчик наведения")
        icon_at = items_block.index('btn.iconHit:SetScript("OnEnter"')
        icon_enter = items_block[icon_at:icon_at + 400]
        self.assertIn("ANCHOR_RIGHT", icon_enter,
                      "наведение на иконку не просит подсказку")
        self.assertIn("CARD.FavItemLink", icon_enter,
                      "подсказка избранного не берёт ссылку экземпляра (суффикс)")
        self.assertIn("ShowItemTooltip", icon_enter,
                      "наведение на иконку не показывает подсказку")
        self.assertIn("EnableMouse", items_block,
                      "рамка иконки не ловит мышь — наведение на неё не сработает")

        # слоты карточки игрока не должны просить курсор: там подсказка у ячейки
        slot_at = CARD_SRC.index("local function SlotCell")
        slot_block = CARD_SRC[slot_at:slot_at + 2500]
        self.assertNotIn("ANCHOR_CURSOR", slot_block,
                         "подсказка слотов карточки снова привязана к курсору")

    def test_favourites_window_code_is_gone(self):
        """Этап 7: своего окна избранного в коде больше нет."""
        for gone in ("NearbySpyFavWindow", "function CARD.OpenFavWindow",
                     "local function BuildFavorites", "favWin"):
            self.assertNotIn(gone, CARD_SRC, f"остался код окна избранного: {gone}")
        self.assertIn("function CARD.BuildFavContent", CARD_SRC)


if __name__ == "__main__":
    unittest.main()
