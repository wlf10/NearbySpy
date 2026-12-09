#!/usr/bin/env python3
"""Ссылка экземпляра предмета: суффикс случайного зачарования.

Почему это важно (09.12.2026): «Базальтовое ожерелье» (id 12028) — предмет со
случайным зачарованием. У базового вида нет ни одного модификатора статов (это
видно и в клиентском DBCache, и в тултипе Wowhead: `<Random enchantment>`), а у
надетого экземпляра статы есть — они принадлежат суффиксу. Номер предмета эту
информацию теряет, ссылка (`item:12028:0:0:0:0:1009:0`) — сохраняет.

Проверяется на настоящем коде:
  * SlotMap берёт ссылку только когда она НЕСЁТ суффикс/зачарование/камень;
  * ShowItemTooltip предпочитает SetHyperlink и падает на SetItemByID без ссылки;
  * ToggleFavItem хранит ссылку рядом с отметкой, а снятие её убирает;
  * CARD.FavItemLink отдаёт сохранённую ссылку.

Run: python tests/test_item_links.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
INSPECT_SRC = (ADDON / "NearbySpy_Inspect.lua").read_text(encoding="utf-8")
CARD_SRC = (ADDON / "NearbySpy_Card.lua").read_text(encoding="utf-8")


def slice_fn(src: str, header: str) -> str:
    start = src.index(header)
    end = src.index("\nend\n", start) + len("\nend\n")
    return src[start:end]


def slotmap_block() -> str:
    """LinkIsSpecial + SlotMap — настоящий код приёмника."""
    start = INSPECT_SRC.index("local function LinkIsSpecial(link)")
    end = INSPECT_SRC.index("\nend\n", INSPECT_SRC.index("local function SlotMap(unit)")) + len("\nend\n")
    return INSPECT_SRC[start:end]


SLOT_PRELUDE = """
SLOT_FIRST, SLOT_LAST = 1, 19
UNITS = {}
function GetInventoryItemID(unit, slot)
    return UNITS[unit] and UNITS[unit][slot] and UNITS[unit][slot].id or nil
end
function GetInventoryItemLink(unit, slot)
    return UNITS[unit] and UNITS[unit][slot] and UNITS[unit][slot].link or nil
end
"""


class SlotMapLinkTests(unittest.TestCase):
    def run_slotmap(self, links: dict):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(SLOT_PRELUDE + slotmap_block() + "\nMAP = SlotMap\n")
        # таблицу собираем кодом Lua: ключи слотов ЧИСЛОВЫЕ, Python-dict даёт строки
        parts = []
        for slot, link in links.items():
            parts.append('[%d] = { id = %d, link = %s }'
                         % (slot, 12028 if slot == 2 else 12345,
                            '"%s"' % link if link else "nil"))
        lua.execute("UNITS.u = { %s }" % ", ".join(parts) if parts else "UNITS.u = {}")
        ids, count, linkmap = lua.eval("MAP('u')")
        return str(ids), int(count), str(linkmap)

    def test_plain_link_is_dropped(self):
        ids, count, linkmap = self.run_slotmap({2: "item:12028:0:0:0:0:0:0"})
        self.assertEqual(ids, "2:12028")
        self.assertEqual(count, 1)
        self.assertEqual(linkmap, "", "обычная ссылка занимает место в SV зря")

    def test_suffix_link_is_kept(self):
        ids, _, linkmap = self.run_slotmap({2: "item:12028:0:0:0:0:1009:0"})
        self.assertEqual(ids, "2:12028")
        self.assertEqual(linkmap, "2=item:12028:0:0:0:0:1009:0",
                         "ссылка с суффиксом потеряна — статы экземпляра не покажутся")

    def test_enchant_and_gem_links_are_kept(self):
        _, _, ench = self.run_slotmap({2: "item:12028:5:0:0:0:0:0:0"})
        self.assertIn("2=item:12028:5", ench, "ссылка с зачарованием потеряна")

    def test_missing_link_is_not_an_error(self):
        # предмет есть, а ссылку клиент не отдал — обычный случай: 0 ссылок на
        # 10 валидных id (замер от 19.11.2026)
        ids, count, linkmap = self.run_slotmap({2: None})
        self.assertEqual(ids, "2:12028")
        self.assertEqual(linkmap, "")


TOOLTIP_PRELUDE = """
CARD = {}
LOG = {}
GameTooltip = {
    SetOwner = function(self, owner, mode) self.owner, self.mode = owner, mode end,
    SetHyperlink = function(self, link) LOG[#LOG + 1] = "hyper:" .. link return true end,
    SetItemByID = function(self, id) LOG[#LOG + 1] = "id:" .. tostring(id) return true end,
    AddLine = function(self, text) LOG[#LOG + 1] = "line:" .. tostring(text) end,
    Show = function(self) LOG[#LOG + 1] = "show" end,
    Hide = function(self) end,
    IsShown = function(self) return true end,
    GetOwner = function(self) return self.owner end,
    GetWidth = function(self) return 200 end,
    GetHeight = function(self) return 100 end,
    ClearAllPoints = function(self) end,
    SetPoint = function(self) end,
}
function L(key) return "L:" .. tostring(key) end
function ItemName() return nil end
function GetScreenWidth() return 1920 end
function GetScreenHeight() return 1080 end
CARD.SourceLines = function() return {} end
CARD.IsFavItem = function() return false end
CARD.PlaceTooltip = function() return false end
"""


class TooltipLinkTests(unittest.TestCase):
    def run_tooltip(self, link):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(TOOLTIP_PRELUDE + slice_fn(CARD_SRC, "function CARD.ShowItemTooltip(anchorFrame, db, id, retry, anchorMode, link)"))
        frame = lua.eval("{}")
        if link is None:
            lua.execute("CALL = function(f) CARD.ShowItemTooltip(f, {}, 12028) end")
        else:
            lua.execute(
                "CALL = function(f) CARD.ShowItemTooltip(f, {}, 12028, nil, nil, "
                + repr(link).replace("'", '"') + ") end")
        lua.eval("CALL")(frame)
        log = [str(x) for x in lua.globals()["LOG"].values()]
        return log

    def test_link_wins_over_the_id(self):
        log = self.run_tooltip("item:12028:0:0:0:0:1009:0")
        self.assertIn("hyper:item:12028:0:0:0:0:1009:0", log,
                      "подсказка не использовала ссылку экземпляра")
        self.assertNotIn("id:12028", log, "ссылка есть, а подсказка всё равно по номеру")
        self.assertIn("show", log)

    def test_without_link_the_id_is_used(self):
        log = self.run_tooltip(None)
        self.assertIn("id:12028", log)
        self.assertFalse([x for x in log if x.startswith("hyper:")],
                         "без ссылки нечего подставлять в SetHyperlink")


FAV_PRELUDE = """
CARD = {}
function time() return 100 end
DBOX = { fav = { p = {}, i = {} } }
function DB() return DBOX end
"""


class FavLinkStorageTests(unittest.TestCase):
    def run_fav(self):
        lua = LuaRuntime(unpack_returned_tuples=True)
        src = (FAV_PRELUDE
               + slice_fn(CARD_SRC, "local function FavTable(db, create)")
               + slice_fn(CARD_SRC, "function CARD.ToggleFavItem(db, id, link)")
               + slice_fn(CARD_SRC, "function CARD.FavItemLink(db, id)")
               + "\nTOGGLE = CARD.ToggleFavItem\n")
        lua.execute(src)
        return lua

    def test_link_is_stored_and_cleared(self):
        lua = self.run_fav()
        lua.eval("TOGGLE")(lua.globals()["DBOX"], 12028, "item:12028:0:0:0:0:1009:0")
        self.assertEqual(str(lua.eval("CARD.FavItemLink(DBOX, 12028)")),
                         "item:12028:0:0:0:0:1009:0",
                         "ссылка экземпляра не сохранилась рядом с отметкой")
        lua.eval("TOGGLE")(lua.globals()["DBOX"], 12028)
        self.assertIsNone(lua.eval("CARD.FavItemLink(DBOX, 12028)"),
                          "снятие из избранного не убрало ссылку")

    def test_item_without_link_leaves_no_garbage(self):
        lua = self.run_fav()
        lua.eval("TOGGLE")(lua.globals()["DBOX"], 19039)
        self.assertIsNone(lua.eval("CARD.FavItemLink(DBOX, 19039)"))
        self.assertIsNotNone(lua.eval("DBOX.fav.i[19039]"), "сама отметка должна остаться")


if __name__ == "__main__":
    unittest.main()
