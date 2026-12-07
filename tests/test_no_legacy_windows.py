#!/usr/bin/env python3
"""Сторож: прежних окон в аддоне больше нет.

Этап 7 плана оболочки закончился удалением самих окон (список, «Сервер»,
«Настройки», «Избранное»): каждая вкладка — страница оболочки, своего окна у неё
нет. Сторож нужен потому, что вернуть окно легко «по привычке»: одна копия
старого кода в файле — и в игре снова два окна, два заголовка и борьба за Esc.

Проверяется:

  * в обоих Lua-файлах аддона нет имён прежних окон и их открывалок;
  * нет моста встраивания (Embed/Place/BuildLegacyPage);
  * все четыре вкладки строятся страницами;
  * точки входа (`/nspy`, плитка хаба, миникарта, избранное) ведут в оболочку.

Run: python tests/test_no_legacy_windows.py
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
MAIN = (ROOT / "NearbySpy.lua").read_text(encoding="utf-8")
CARD = (ROOT / "NearbySpy_Card.lua").read_text(encoding="utf-8")

# Имена фреймов прежних окон и функции, которые их открывали.
GONE = (
    "NearbySpyWindow",
    "NearbySpyServerWindow",
    "NearbySpyFavWindow",
    "NearbySpySettings",
    "function ShowWindow",
    "function ShowServerWindow",
    "ShowSettingsWindow",
    "CARD.OpenFavWindow",
    "BuildLegacyPage",
    "NSPSHELL.Embed",
    "NSPSHELL.Place",
    "NSPSHELL.embedded",
)


class NoLegacyWindowsTests(unittest.TestCase):
    def test_no_window_names_in_the_addon(self):
        for name in GONE:
            self.assertNotIn(name, MAIN, f"{name} вернулся в NearbySpy.lua")
            self.assertNotIn(name, CARD, f"{name} вернулся в NearbySpy_Card.lua")

    def test_every_tab_is_a_page(self):
        self.assertIn("function NSPSHELL.BuildPlayersPage()", MAIN)
        self.assertIn("function NSPSHELL.BuildServerPage()", MAIN)
        self.assertIn("function NSPSHELL.BuildSettingsPage()", MAIN)
        self.assertIn("function CARD.BuildFavPage()", CARD)
        # реестр собирается только из страниц
        start = MAIN.index("function NSPSHELL.InitPages()")
        block = MAIN[start:MAIN.index("function NSPSHELL.HideOtherPages", start)]
        for builder in ("BuildPlayersPage()", "BuildServerPage()", "BuildSettingsPage()",
                        "NSP_CARD.BuildFavPage()"):
            self.assertIn(builder, block, f"InitPages не строит {builder}")

    def test_entry_points_go_into_the_shell(self):
        # /nspy, /nspy server, /nspy find — только вкладки
        self.assertIn('NSPSHELL.Select("players")', MAIN)
        self.assertIn('NSPSHELL.Select("server")', MAIN)
        self.assertIn('NSPSHELL.Select("settings")', MAIN)
        # ПКМ по миникарте переключает вкладку
        self.assertIn('NSPSHELL.Toggle("players")', MAIN)
        # избранное — тоже вкладка
        self.assertIn('NSPSHELL.Select, "favs"', CARD)

    def test_window_chrome_strip_is_only_for_the_shell_itself(self):
        # Снятие нативной хромы осталось, но применяется к СВОЕМУ окну оболочки.
        # Вхождений ровно два: определение функции и вызов из Skin(win).
        self.assertIn("NSPSHELL.StripChrome(win)", MAIN)
        self.assertEqual(2, MAIN.count("NSPSHELL.StripChrome("),
                         "снятие хромы вызывается не только для своего окна")


if __name__ == "__main__":
    unittest.main()
