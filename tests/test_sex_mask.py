#!/usr/bin/env python3
"""Пол персонажа в маске cfs: упаковка, распаковка, совместимость.

Пол — единственное поле, которое пришло ПОСЛЕ выпуска схемы v4. Класть его
отдельным слотом нельзя: 17 слотов переводят array-часть записи в следующий блок
памяти (замер: 16 слотов = 17.35 МБ, 17–32 = 30.43 МБ), да и приёмники
определяют раскладку по форме записи. Поэтому пол живёт в свободных битах 9–10
маски cfs.

Что здесь закреплено:

  1. запись `rec.sex = "Male"` поднимает биты 9–10, НЕ ломая class/faction/source
     в младших битах;
  2. чтение `p.sex` возвращает "Male"/"Female", а при коде 0 — nil («не знаем»);
  3. число слотов остаётся 16 — иначе поедет и память, и определение схемы;
  4. повторная запись поверх меняет только свои биты.

Запуск: python tests/test_sex_mask.py
"""
import unittest

from lupa.lua51 import LuaRuntime

from nsp_helpers import REC_PRELUDE


class SexMaskTest(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(REC_PRELUDE)
        # пустая запись v4 с метатаблицей: 16 слотов, как пишет аддон
        self.lua.execute("""
            function __mk()
                local t = {}
                for i = 1, NSP_REC.SLOTS do t[i] = false end
                return setmetatable(t, NSP_REC.MT)
            end
        """)

    def record(self):
        return self.lua.eval("(function() __rec = __mk(); return __rec end)()")

    def raw_cfs(self, rec):
        """Число в слоте маски cfs."""
        idx = int(self.lua.eval("NSP_REC.cfs"))
        return int(rec[idx])

    def test_records_length_is_16(self):
        """Пол не должен увеличивать раскладку: слотов по-прежнему 16."""
        self.assertEqual(int(self.lua.eval("NSP_REC.SLOTS")), 16)

    def test_male_reads_back(self):
        rec = self.record()
        self.lua.execute('__rec.sex = "Male"')
        self.assertEqual(rec.sex, "Male")

    def test_female_reads_back(self):
        rec = self.record()
        self.lua.execute('__rec.sex = "Female"')
        self.assertEqual(rec.sex, "Female")

    def test_unknown_sex_is_nil(self):
        rec = self.record()
        self.assertIsNone(rec.sex)

    def test_sex_does_not_touch_other_fields(self):
        """Биты 0–8 принадлежат class/faction/source и меняться не должны."""
        rec = self.record()
        self.lua.execute("""
            __rec.class = "PALADIN"
            __rec.faction = "Alliance"
            __rec.source = "unit"
            __rec.sex = "Female"
        """)
        self.assertEqual(getattr(rec, "class"), "PALADIN")
        self.assertEqual(rec.faction, "Alliance")
        self.assertEqual(rec.source, "unit")
        self.assertEqual(rec.sex, "Female")

    def test_overwriting_sex_keeps_masks(self):
        """Повторная запись меняет только свои биты (Male → Female → нет данных)."""
        rec = self.record()
        self.lua.execute("""
            __rec.class = "MAGE"
            __rec.faction = "Horde"
            __rec.source = "chat"
            __rec.sex = "Male"
            __rec.sex = "Female"
        """)
        self.assertEqual(rec.sex, "Female")
        self.assertEqual((self.raw_cfs(rec) // 512) % 4, 2)

        self.lua.execute("__rec.sex = nil")
        self.assertIsNone(rec.sex)
        self.assertEqual((self.raw_cfs(rec) // 512) % 4, 0)
        self.assertEqual(getattr(rec, "class"), "MAGE")
        self.assertEqual(rec.faction, "Horde")
        self.assertEqual(rec.source, "chat")

    def test_sex_codes_in_mask(self):
        """Код пола лежит в битах 9–10: Male = 1, Female = 2."""
        rec = self.record()
        self.lua.execute('__rec.sex = "Male"')
        self.assertEqual((self.raw_cfs(rec) // 512) % 4, 1)

        self.lua.execute('__rec.sex = "Female"')
        self.assertEqual((self.raw_cfs(rec) // 512) % 4, 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
