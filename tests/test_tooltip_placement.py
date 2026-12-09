#!/usr/bin/env python3
"""Подсказка вещи в «Избранном»: рядом со строкой, а не поверх неё.

Живой дефект 08.12.2026: «навожу мышку на избранную вещь, а попап её перекрывает».
Причина — подсказка ставилась с ANCHOR_CURSOR, то есть у курсора, а курсор стоит
над самой строкой.

Проверяется настоящая функция CARD.PlaceTooltip на поддельном GameTooltip:
  * помещается справа — ставится справа от строки (TOPLEFT к TOPRIGHT, +8);
  * справа места нет, слева есть — ставится слева (TOPRIGHT к TOPLEFT, −8);
  * места нет ни там, ни там — не двигаем (возвращается false);
  * строка у нижней кромки — подсказка раскрывается вверх (BOTTOM*);
  * нет размеров подсказки или экрана — не двигаем.

Run: python tests/test_tooltip_placement.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy_Card.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def place_block() -> str:
    """CARD.PlaceTooltip целиком — настоящий код."""
    start = SRC.index("function CARD.PlaceTooltip(frame)")
    end = SRC.index("\nend\n", start) + len("\nend\n")
    return SRC[start:end]


RUNTIME = """
CARD = {}
GameTooltip = {
    w = 220, h = 140,
    points = {},
    shown = false,
    GetWidth = function(self) return self.w end,
    GetHeight = function(self) return self.h end,
    ClearAllPoints = function(self) self.points = {} end,
    SetPoint = function(self, ...) self.points[#self.points + 1] = { ... } end,
    Show = function(self) self.shown = true end,
}
function GetScreenWidth() return SCREEN_W end
function GetScreenHeight() return SCREEN_H end
function makeFrame(left, top, w, h)
    return {
        GetLeft = function() return left end,
        GetRight = function() return left + w end,
        GetTop = function() return top end,
        GetBottom = function() return top - h end,
    }
end
"""


class PlaceTooltipTests(unittest.TestCase):
    def run_place(self, frame_lua: str, sw=1920, sh=1080, tw=220, th=140):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(RUNTIME)
        lua.execute(place_block())
        lua.execute(f"SCREEN_W, SCREEN_H = {sw}, {sh}")
        lua.execute(f"GameTooltip.w, GameTooltip.h = {tw}, {th}")
        lua.execute(f"FRAME = {frame_lua}")
        moved = lua.eval("CARD.PlaceTooltip(FRAME)")
        return lua, moved

    def point(self, lua):
        """Первая точка подсказки: (point, relativeFrame, relativePoint, x, y)."""
        pts = lua.eval("GameTooltip.points[1]")
        self.assertIsNotNone(pts, "подсказка не переставлена")
        return (str(pts[1]), str(pts[2]), str(pts[3]), float(pts[4]), float(pts[5]))

    def test_goes_right_when_there_is_room(self):
        lua, moved = self.run_place("makeFrame(600, 800, 400, 24)")
        self.assertTrue(bool(moved))
        point, _, rel, x, y = self.point(lua)
        # строка: left 600..right 1000, экран 1920 → 220 px справа влезают
        self.assertEqual((point, rel, x, y), ("TOPLEFT", "TOPRIGHT", 8.0, 0.0))

    def test_goes_left_when_the_right_side_is_taken(self):
        # right = 1800 → 1800 + 8 + 220 > 1920, слева 1580 px места
        lua, moved = self.run_place("makeFrame(1600, 800, 200, 24)")
        self.assertTrue(bool(moved))
        point, _, rel, x, _ = self.point(lua)
        self.assertEqual((point, rel, x), ("TOPRIGHT", "TOPLEFT", -8.0))

    def test_nothing_moves_when_neither_side_fits(self):
        # строка шириной почти во весь экран: справа и слева нет по 228 px
        lua, moved = self.run_place("makeFrame(200, 800, 1520, 24)")
        self.assertFalse(bool(moved), "подсказка уехала без места")
        self.assertIsNone(lua.eval("GameTooltip.points[1]"),
                          "подсказку сдвинули, хотя места не было")

    def test_row_at_the_bottom_opens_upwards(self):
        # top = 130: вниз 140 px не влезает, вверх — есть
        lua, moved = self.run_place("makeFrame(600, 130, 400, 24)")
        self.assertTrue(bool(moved))
        point, _, rel, x, _ = self.point(lua)
        self.assertEqual((point, rel, x), ("BOTTOMLEFT", "BOTTOMRIGHT", 8.0))

    def test_unknown_sizes_do_not_move_anything(self):
        lua, moved = self.run_place("makeFrame(600, 800, 400, 24)", tw=0)
        self.assertFalse(bool(moved), "без ширины подсказки её всё равно переставили")

    def test_no_room_on_screen_is_reported(self):
        lua, moved = self.run_place("makeFrame(600, 800, 400, 24)", sw=0)
        self.assertFalse(bool(moved), "без размеров экрана подсказку переставили")

    def test_show_item_tooltip_places_it_after_showing(self):
        """Проводка: ShowItemTooltip обязан звать PlaceTooltip после Show.

        Без проводки сама функция верная, но подсказка остаётся у курсора — и
        снова накрывает строку.
        """
        start = SRC.index("function CARD.ShowItemTooltip(anchorFrame, db, id, retry, anchorMode, link)")
        end = SRC.index("\nend\n", start)
        body = SRC[start:end]
        self.assertIn("pcall(CARD.PlaceTooltip, anchorFrame)", body,
                      "ShowItemTooltip не переставляет подсказку")
        show_at = body.index("GameTooltip:Show()")
        place_at = body.index("pcall(CARD.PlaceTooltip, anchorFrame)")
        self.assertLess(show_at, place_at,
                        "подсказку переставляют до Show — клиент вернёт её к курсору")


if __name__ == "__main__":
    unittest.main()
