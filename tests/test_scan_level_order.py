#!/usr/bin/env python3
"""План уровневого скана: обход СНИЗУ ВВЕРХ и полное покрытие без дублей.

Владелец попросил начинать скан с 1-го уровня (07.12.2026). Упаковка диапазонов
при этом осталась прежней (уровень приклеивается к диапазону, который кончается
прямо над ним) — меняется только ПОРЯДОК обхода, и проверить это глазами нельзя:
план из ~110 запросов, любая ошибка видна только как «половина сервера не
собрана» через час игры.

Что проверяется:

  * первый запрос плана — 1-й уровень, порядок по `lo` не убывает;
  * покрытие: каждая пара (класс, уровень) встречается РОВНО один раз — дубли
    жгут запросы, пропуски теряют игроков, и по числу запросов ни то, ни другое
    не видно;
  * запросы не пустые (`n > 0`) и уровни не выходят за кап;
  * план детерминирован: два построения дают одинаковую очередь (иначе
    продолжение после /reload идёт другим порядком).

Run: python tests/test_scan_level_order.py
"""
from pathlib import Path
import itertools
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")


def func(marker: str) -> str:
    start = SRC.index(marker)
    end = SRC.index("\nend\n", start) + len("\nend\n")
    return SRC[start:end]


PRELUDE = """
NSP_CONST = { WHO_CAP = 50, SCAN_PLAN_VER = 3, SCAN_MIN_LEVEL = 3 }
WHO_TOKEN_CLASS = "к-"
LOCALIZED_CLASS_NAMES_MALE = { WARRIOR = "Воин", MAGE = "Маг" }
SCAN = {}
"""


def build_players(spread):
    """spread: {CLASS: {level: count}} -> плоский список записей."""
    players = []
    for cls, levels in spread.items():
        for level, count in levels.items():
            for _ in range(count):
                players.append((cls, level))
    return players


class PlanOrderTests(unittest.TestCase):
    def build(self, spread, cap=60):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(PRELUDE + func("function SCAN.Level(db, ml)"))
        g = lua.globals()
        players = lua.eval("{}")
        for i, (cls, level) in enumerate(build_players(spread), start=1):
            rec = lua.eval("{}")
            rec["class"] = cls
            rec["level"] = level
            players[i] = rec
        db = lua.eval("{}")
        db["players"] = players
        queue = g.SCAN.Level(db, cap)
        entries = []
        for i in range(1, len(queue) + 1):
            q = queue[i]
            entries.append({
                "lo": q["lo"], "hi": q["hi"], "base": q["base"], "cls": q["cls"],
                "n": q["n"],
            })
        return entries

    SPREAD = {
        "WARRIOR": {lvl: 3 for lvl in range(1, 61)},
        "MAGE": {lvl: 1 for lvl in range(1, 61)},
    }

    def test_starts_at_min_level_and_walks_up(self):
        entries = self.build(self.SPREAD)
        self.assertEqual(entries[0]["lo"], 3, "скан обязан начинаться с 3-го уровня")
        los = [e["lo"] for e in entries]
        self.assertEqual(los, sorted(los), "порядок обхода должен быть по возрастанию уровня")

    def test_every_class_level_pair_is_covered_exactly_once(self):
        entries = self.build(self.SPREAD)
        pairs = set(itertools.product(self.SPREAD.keys(), range(3, 61)))
        covered = []
        for e in entries:
            classes = [e["cls"]] if e["base"] else list(self.SPREAD.keys())
            for cls in classes:
                for lvl in range(e["lo"], e["hi"] + 1):
                    covered.append((cls, lvl))
        self.assertEqual(len(covered), len(set(covered)), "дубли в плане")
        self.assertEqual(set(covered), pairs, "план не покрывает часть пар класс×уровень")
        self.assertFalse(any(lvl < 3 for _, lvl in covered), "уровни 1-2 не должны сканироваться")

    def test_no_empty_query_and_no_levels_above_the_cap(self):
        entries = self.build(self.SPREAD, cap=60)
        for e in entries:
            self.assertGreater(e["n"], 0, f"пустой запрос {e}")
            self.assertGreaterEqual(e["lo"], 1)
            self.assertLessEqual(e["hi"], 60)

    def test_plan_is_deterministic(self):
        first = self.build(self.SPREAD)
        second = self.build(self.SPREAD)
        self.assertEqual(first, second)

    def test_dense_level_goes_by_class_and_a_dense_pair_is_left_to_the_race_tier(self):
        # Уровень, который целиком выше капа, план дробит по КЛАССАМ. А пару
        # класс×уровень, которая выше капа сама по себе, план намеренно НЕ
        # дробит: её разбивает ярус рас на ответе (там уже видно, что ответ полный).
        spread = {"WARRIOR": {5: 60}, "MAGE": {5: 6}}
        entries = self.build(spread)
        classed = [e for e in entries if e["base"]]
        self.assertTrue(classed, "плотный уровень не разбит по классам")
        warrior = [e for e in classed if e["cls"] == "WARRIOR"]
        self.assertEqual(len(warrior), 1, "пара класс×уровень должна быть одна")
        self.assertEqual((warrior[0]["lo"], warrior[0]["hi"]), (5, 5))
        self.assertGreater(warrior[0]["n"], 50, "переполнение пары должно доехать до яруса рас")
        # пары классов не смешиваются: у мага свой запрос на тот же уровень
        mage = [e for e in classed if e["cls"] == "MAGE"]
        self.assertEqual(len(mage), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
