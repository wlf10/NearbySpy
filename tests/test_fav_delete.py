#!/usr/bin/env python3
"""Явное удаление из избранного: крестик рядом со строкой.

Требование владельца (08.12.2026): «для избранных вещей надо добавить явное
удаление, например рядом поставить крестик, а не по клику по нему».

Почему это не косметика: раньше строка сама была кнопкой удаления — один промах
мышью выкидывал предмет из избранного, и заметить это можно было только по
пропаже. Теперь у строки два разных действия: строка показывает (карточка у
игрока, тултип у предмета), а удаляет отдельный маленький «x» справа.

Проверяется:

  * `CARD.RemoveFavKey` убирает запись и по игрокам, и по предметам, и не
    притворяется успешным на отсутствующем ключе;
  * ключ избранного запоминается на строке (`favKey`) и сбрасывается, когда
    строка гаснет — иначе крестик удалил бы ПРЕДЫДУЩЕГО игрока;
  * у обеих строк есть кнопка `del` с ASCII «x» (типографского крестика в шрифте
    клиента может не быть);
  * клик по строке предмета больше НЕ переключает избранное.

Run: python tests/test_fav_delete.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy_Card.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def func(marker: str) -> str:
    start = SRC.index(marker)
    return SRC[start:SRC.index("\nend\n", start) + len("\nend\n")]


PRELUDE = """
CARD = {}
DBT = { fav = { p = {}, i = {} } }
function DB() return DBT end
"""


class RemoveKeyTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE
                         + func("local function FavTable(db, create)")
                         + func("function CARD.RemoveFavKey(db, key, kind)")
                         + """
TestRemove = CARD.RemoveFavKey
""")
        self.g = self.lua.globals()

    def test_removes_a_favourite_player(self):
        self.g.DBT["fav"]["p"]["Wolfy Fang-?"] = 100
        self.assertTrue(self.g.TestRemove(self.g.DBT, "Wolfy Fang-?", "p"))
        self.assertIsNone(self.g.DBT["fav"]["p"]["Wolfy Fang-?"])

    def test_removes_a_favourite_item(self):
        self.g.DBT["fav"]["i"][12345] = 100
        self.assertTrue(self.g.TestRemove(self.g.DBT, 12345, "i"))
        self.assertIsNone(self.g.DBT["fav"]["i"][12345])

    def test_unknown_key_reports_failure(self):
        self.assertFalse(self.g.TestRemove(self.g.DBT, "Nobody-?", "p"))

    def test_missing_bucket_does_not_crash(self):
        self.assertFalse(self.g.TestRemove(self.lua.table_from({}), "X", "p"))

    def test_item_and_player_buckets_are_separate(self):
        self.g.DBT["fav"]["i"][7] = 1
        self.assertFalse(self.g.TestRemove(self.g.DBT, 7, "p"), "удаление игрока не должно трогать вещи")
        self.assertIsNotNone(self.g.DBT["fav"]["i"][7])


class WiringTests(unittest.TestCase):
    def test_player_row_keeps_its_fav_key(self):
        start = SRC.index("local function FillFavorites()")
        body = SRC[start:SRC.index("local ih = L(\"FAV_ITEMS\")", start)]
        self.assertIn("row.favKey = entry.key", body)
        self.assertIn("row.favKey = nil", body,
                      "у скрытой строки ключ обязан сбрасываться")

    def test_both_row_kinds_have_an_explicit_delete_button(self):
        self.assertEqual(SRC.count("del.label:SetText(\"x\")"), 2,
                         "крестик должен быть и у игроков, и у вещей")
        self.assertEqual(SRC.count("btn.del = del"), 2)
        self.assertIn("CARD.RemoveFavKey", SRC)

    def test_the_cross_is_big_and_visible(self):
        # «нашёл, они справа, мелкое всё» — крестик обязан читаться как кнопка:
        # крупный размер, своя подложка и уровень выше родительской строки
        self.assertEqual(SRC.count("del:SetSize(22, 20)"), 2)
        self.assertEqual(SRC.count("del.bg:SetColorTexture"), 2)
        self.assertIn("SetFrameLevel", SRC)

    def test_item_row_click_no_longer_removes(self):
        start = SRC.index("        btn:SetScript(\"OnClick\", function(self)\n            if self.itemID")
        body = SRC[start:start + 400]
        self.assertNotIn("ToggleFavItem", body,
                         "клик по строке предмета не должен выкидывать его из избранного")


if __name__ == "__main__":
    unittest.main(verbosity=2)
