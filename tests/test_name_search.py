#!/usr/bin/env python3
"""Поиск игрока по имени в списке встреч.

Задача владельца (08.12.2026): «знаешь имя — быстро найди его в списке встреч».
В окне нет фильтров мира/класса/уровня (они на сайте), и листать 500 строк
глазами бессмысленно, поэтому появилось поле поиска в тулбаре и команда
`/nspy find <текст>`.

Три вещи, которые ломают такую фичу и потому проверяются отдельно:

  1. **Отбор**: подстрока без учёта регистра, БЕЗ шаблонов (`find` с plain) —
     иначе имя с `-` или `.` ведёт себя как регулярка и «не находится»;
  2. **Кэш списка**: список кэшируется на 3 с по ключу из режима вкладки и
     флага миров. Если поиск не входит в ключ, фильтр работает до истечения TTL,
     а потом «отвисает» — и выглядит это как «поиск не работает»;
  3. **Пустой запрос** обязан показывать всё, а не пустой список: пустая строка
     в `find` — это не «искать ничего», а «сброс».

Run: python tests/test_name_search.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import CONST_PRELUDE, RACE_PRELUDE

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def visible_block() -> str:
    start = SRC.index("local function TacticalVisible(p, now, filt)")
    return SRC[start:SRC.index("\nend", SRC.index("return true", start)) + 4]


def fold_block() -> str:
    """Настоящая NspFoldCase из аддона: она и есть предмет проверки."""
    start = SRC.index("function NspFoldCase(s)")
    return SRC[start:SRC.index("\nend\n", start) + 5]


HARNESS = """
NOW = 1794300000
time = function() return NOW end
tactical = { filter = "all", search = "" }
TACTICAL_FRESH = 300
DB = { peerAllRealms = true }
function GetDB() return DB end
function NspEffectiveTime(p) return (p.lastSeen or 0) end
"""


class SearchFilterTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CONST_PRELUDE + "\n" + RACE_PRELUDE + "\n"
                         + fold_block() + "\n" + HARNESS
                         + "\n" + visible_block() + "\n"
                         "Visible = TacticalVisible\n")
        self.g = self.lua.globals()

    def visible(self, name, search):
        self.lua.execute("tactical.search = " + repr(search))
        rec = self.lua.table_from({"name": name, "lastSeen": 1794299900})
        return bool(self.g.Visible(rec, 1794300000))

    def test_finds_by_substring_ignoring_case(self):
        self.assertTrue(self.visible("Wolfy Fang", "wolfy"))
        self.assertTrue(self.visible("wolfy Fang", "FANG".lower()))
        self.assertTrue(self.visible("Wolfy Fang", "y fa"))

    def test_misses_are_misses(self):
        self.assertFalse(self.visible("Wolfy Fang", "evice"))

    def test_empty_search_shows_everything(self):
        self.assertTrue(self.visible("Wolfy Fang", ""))

    def test_special_characters_are_literal(self):
        # find с plain: 'a-b' не должен вести себя как шаблон
        self.assertTrue(self.visible("Wolfy-a-B", "a-b"))
        self.assertFalse(self.visible("Wolfyxa bB", "a-b"))
        self.assertTrue(self.visible("Имя.Точка", "."))
        self.assertFalse(self.visible("Имя Точка", "."))

    def test_cyrillic_substring(self):
        self.assertTrue(self.visible("Джага Джага", "джага"))
        self.assertFalse(self.visible("Джага Джага", "джагa"))   # латинская 'a' в конце


def clear_button_block() -> str:
    start = SRC.index("    -- Кнопка очистки поиска (08.12.2026)")
    end = SRC.index("    sbox.placeholder = NewText(sbox, 9", start)
    return SRC[start:end]


CLEAR_PRELUDE = """
tactical = { search = "wolfy" }
UPDATES = 0
function TacticalUpdate() UPDATES = UPDATES + 1 end
function NewText(parent, size)
    local o = { text = "?" }
    function o:SetPoint() end
    function o:SetText(t) self.text = t end
    function o:SetTextColor() end
    return o
end
local sboxT = { text = "wolfy" }
function sboxT:SetText(t) self.text = t end
function sboxT:Show() end
function sboxT:Hide() end
sbox = sboxT
sbox.placeholder = { shown = false }
function sbox.placeholder:Show() self.shown = true end
function sbox.placeholder:Hide() self.shown = false end
BUTTON = nil
function CreateFrame(kind, name, parent)
    local b = { scripts = {} }
    function b:SetSize() end
    function b:SetPoint() end
    function b:SetScript(ev, fn) self.scripts[ev] = fn end
    function b:Show() self.shown = true end
    function b:Hide() self.shown = false end
    BUTTON = b
    return b
end
"""


class ClearButtonTests(unittest.TestCase):
    """Крестик очистки: один клик — и поиска нет."""

    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(CLEAR_PRELUDE + "\n" + clear_button_block())
        self.g = self.lua.globals()

    def test_clear_resets_search_and_text(self):
        self.g.BUTTON.scripts["OnClick"]()
        self.assertEqual(str(self.g.tactical.search), "")
        self.assertEqual(str(self.g.sbox.text), "")
        # список обязан пересобраться, иначе на экране останется старый результат
        self.assertEqual(int(self.g.UPDATES), 1)

    def test_clear_hides_itself_and_shows_placeholder(self):
        self.g.BUTTON.scripts["OnClick"]()
        self.assertFalse(bool(self.g.BUTTON.shown))
        self.assertTrue(bool(self.g.sbox.placeholder.shown))

    def test_glyph_is_ascii_not_the_missing_times_sign(self):
        # в шрифте клиента нет гарантии для типографского крестика, а ASCII x —
        # есть всегда. Проверяем КОД, а не комментарии: в пояснении символ уместен
        block = clear_button_block()
        code = "\n".join(l for l in block.splitlines() if not l.strip().startswith("--"))
        self.assertIn('sclear.label:SetText("x")', code)
        self.assertNotIn("\u00d7", code)


class WiringTests(unittest.TestCase):
    def test_search_is_part_of_the_list_cache_key(self):
        # иначе фильтр «отвисает» через 3 секунды и это выглядит как баг
        start = SRC.index("local cacheKey = table.concat({")
        block = SRC[start:start + 500]
        self.assertIn("tactical.search", block, "поиск не входит в ключ кэша")

    def test_edit_box_is_created(self):
        self.assertIn("tactical.searchBox", SRC)
        self.assertIn('sbox:SetScript("OnTextChanged"', SRC)
        # ввод склеивается: перерисовка на каждую букву — это 500 строк каждый раз
        self.assertIn("tactical.searchDue", SRC)

    def test_placeholder_scrolls_the_right_locale_key(self):
        loc = (SOURCE.parent / "NearbySpy_Locale.lua").read_text(encoding="utf-8")
        self.assertEqual(loc.count("UI_SEARCH"), 6, "плейсхолдер не во всех локалях")
        self.assertIn('L("UI_SEARCH")', SRC)

    def test_clear_button_is_wired_into_the_box(self):
        self.assertIn("sbox.clear = sclear", SRC)
        # текст не заезжает под крестик
        self.assertIn("SetTextInsets(4, 20, 0, 0)", SRC)
        # крестик виден только когда есть что очищать
        self.assertIn("if self.clear then", SRC)
        # и команда find его синхронизирует
        self.assertIn("tactical.searchBox.clear", SRC)

    def test_find_command_exists(self):
        self.assertIn('msg == "find" or msg:match("^find%s")', SRC)
        # запрос сворачивается NspFoldCase: string.lower не знает кириллицы
        self.assertIn("tactical.search = NspFoldCase(q)", SRC)
        self.assertIn("NSP_FOLD", SRC)


if __name__ == "__main__":
    unittest.main(verbosity=2)
