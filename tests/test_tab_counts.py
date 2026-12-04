"""Число на табе обязано совпадать с числом строк в списке (Lua 5.1).

Живой случай 26.11.2026 (жалоба владельца): «в табе число отличается от списка
в обмене». Причина: табы считались по ВСЕЙ базе (63 391 запись), а список
строится из буфера последних 500. На вкладке «Обмен новые» стояло 1520, а строк
в списке было 462 — расхождение структурное, а не косметическое.

Правило: число на табе = длина списка, который откроется по клику. Проверяем не
реализацию, а инвариант: для каждого режима число равно количеству строк буфера,
проходящих фильтр этого режима (буфер ≤ 500 = предел списка, поэтому список и
есть «все подходящие строки буфера»).
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"
LOCALE = ADDON / "NearbySpy_Locale.lua"

NOW = 1795717180


def cut(src: str, a: str, b: str) -> str:
    i = src.index(a)
    j = src.index(b, i)
    return src[i:j]


def ui_block() -> str:
    """NSP_RECENT + эффективное время + отбор + TacticalVisible + NspTabCounts."""
    return cut(SOURCE.read_text(encoding="utf-8"),
               "NSP_RECENT = { list = {", "-- Relative time for the contact column")


def schema_block() -> str:
    return cut(LOCALE.read_text(encoding="utf-8"), "NSP_REC = {", "\nNSP_LOCALE = {")


STUBS = """
NSP_CONST = { MAX_ROWS = 500 }
TACTICAL_FRESH = 300
NOW = 0
time = function() return NOW end
DB = { players = {}, peerAllRealms = true }
function GetDB() return DB end
tactical = { started = 0, filter = "all" }
"""

MODES = ("all", "fresh", "new", "peern")


class TabCountTests(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(STUBS)
        self.lua.execute(schema_block())
        # ⚠️ Срез сам объявляет `local tactical`, поэтому глобальная заглушка его
        # НЕ перекрывает: без явного TestTactical «начало сессии» остаётся 0, и
        # любая запись проходит фильтр «Новые». Ошибка ловилась тестом.
        self.lua.execute(ui_block() + "\nTestVisible = TacticalVisible\nTestTactical = tactical\n")
        self.g = self.lua.globals()
        self.g["NOW"] = NOW
        self.g["TestTactical"]["started"] = NOW - 3600
        self.lua.execute("for _, p in pairs(DB.players) do setmetatable(p, NSP_REC.MT) end")

    # ── помощники ────────────────────────────────────────────────────────────
    def seen(self, name, last_seen, first_seen=None):
        self.lua.execute("""
        local n, ls, fs = ...
        DB.players[n] = {name = n, lastSeen = ls, firstSeen = fs or ls, source = "seen"}
        NspRecentTouch(n, DB.players[n])
        """, name, last_seen, first_seen or last_seen)

    def peer(self, name, peer_at, new=True):
        self.lua.execute("""
        local n, pa, pn = ...
        DB.players[n] = {name = n, lastSeen = 0, peerAt = pa, peerNew = pn}
        NspRecentTouch(n, DB.players[n])
        """, name, peer_at, new)

    def tab_counts(self):
        c = self.g["NspTabCounts"](NOW)
        out = {m: c[m] for m in MODES}
        out["newAll"] = c["newAll"]
        return out

    def db_match(self, mode):
        """Сколько всего записей базы проходит фильтр — эталон для «Новых»."""
        return self.lua.execute("""
        local mode = ...
        local n = 0
        for _, p in pairs(DB.players) do
            if TestVisible(p, NOW, mode) then n = n + 1 end
        end
        return n
        """, mode)

    def buffer_match(self, mode):
        """Сколько строк буфера проходит фильтр режима.

        С 04.12.2026 это НЕ эталон для таба: предел вкладки задан временем, а не
        буфером. Оставлено для проверки инкрементального буфера (он по-прежнему
        кормит быстрый путь `NspTopPlayers` с явным limit).
        """
        return self.lua.execute("""
        local mode = ...
        local n = 0
        for i = 1, #NSP_RECENT.list do
            if TestVisible(NSP_RECENT.list[i].p, NOW, mode) then n = n + 1 end
        end
        return n
        """, mode)

    # ── инвариант ────────────────────────────────────────────────────────────
    def test_every_tab_equals_its_list(self):
        for i in range(700):
            self.seen("Seen%d" % i, NOW - 100 - i)
        for i in range(700):
            self.peer("Peer%d" % i, NOW - 200 - i)
        counts = self.tab_counts()
        # С 04.12.2026 предел списка задан ВРЕМЕНЕМ вкладки, а не числом строк,
        # поэтому число на табе = число подходящих записей всей базы (список
        # рисуется пулом строк и длину больше не ограничивает).
        for mode in ("all", "fresh", "peern"):
            with self.subTest(mode=mode):
                expected = int(self.db_match(mode))
                self.assertEqual(
                    expected, counts[mode],
                    "таб %s: число %s не равно длине списка %s"
                    % (mode, counts[mode], expected))
        self.assertEqual(self.db_match("new"), counts["newAll"])

    def test_peer_tab_finds_records_the_buffer_lost(self):
        """Регрессия 04.12.2026: флуд /who вытеснял записи канала из буфера.

        Живой случай: игрок заполнял базу через /who, вкладка «Новые» ушла за
        тысячу — и «Обмен новые» показывала единицы (в замере: 3 записи вместо
        56), потому что буфер из 500 строк покрывал 71 секунду и был занят
        нашими же находками.

        Контракт остался прежним — число на табе равно длине списка, — но списка
        больше не ограничивает буфер показа. С 04.12.2026 предел вкладки — ВРЕМЯ
        (сессия), поэтому 700 записей канала дают 700 строк и число 700.
        """
        # 500 свежих собственных встреч вытесняют все записи канала из буфера
        for i in range(500):
            self.seen("Seen%d" % i, NOW - 10 - i)
        for i in range(700):
            self.peer("Peer%d" % i, NOW - 1000 - i)
        self.assertEqual(700, self.tab_counts()["peern"],
                         "записи канала вне буфера потеряны — таб покажет ноль")
        # но сами записи из базы никуда не делись
        self.assertEqual(700, self.lua.execute("""
        local n = 0
        for _, p in pairs(DB.players) do
            if (tonumber(p.peerAt) or 0) > 0 then n = n + 1 end
        end
        return n
        """))

    def test_small_base_everything_counts(self):
        """На маленькой базе список полон, поэтому таб = число в базе."""
        for i in range(3):
            self.seen("S%d" % i, NOW - 60 - i)
        for i in range(2):
            self.peer("P%d" % i, NOW - 30 - i)
        counts = self.tab_counts()
        self.assertEqual(5, counts["all"])
        self.assertEqual(5, counts["fresh"])   # 3 своих + 2 из канала, все в окне
        self.assertEqual(3, counts["newAll"])  # «Новые» — только свои находки
        self.assertEqual(2, counts["peern"])
        for mode in ("fresh", "peern"):
            self.assertEqual(int(self.db_match(mode)), counts[mode])  # type: ignore[arg-type]

    def test_all_tab_shows_the_whole_base(self):
        """С 04.12.2026 у «Все» нет предела: список = вся база.

        Раньше здесь стоял буфер показа (500 строк), и таб показывал 500 при
        1200 подходящих — то есть врал о том, сколько строк откроется.
        """
        for i in range(1200):
            self.seen("S%d" % i, NOW - 10 - i)
        counts = self.tab_counts()
        self.assertEqual(1200, counts["all"],
                         "таб «Все» не равен длине своего списка")

    def test_foreign_records_are_not_counted_when_the_flag_is_off(self):
        self.lua.execute("DB.peerAllRealms = false")
        self.peer("Local", NOW - 10)
        self.lua.execute("""
        DB.players['Foreign'] = {name = 'Foreign', lastSeen = 0, peerAt = ..., peerNew = true, peerForeign = true}
        NspRecentTouch('Foreign', DB.players['Foreign'])
        """, NOW - 20)
        counts = self.tab_counts()
        self.assertEqual(1, counts["peern"],
                         "чужая запись посчитана, хотя список её не показывает")
        self.assertEqual(int(self.db_match("peern")), counts["peern"])  # type: ignore[arg-type]

    def test_new_tab_counts_above_the_row_limit(self):
        """«Новые» показывает сколько новых ВСЕГО, а не сколько влезло.

        Просьба владельца 26.11.2026: «для новых надо показывать счётчик больше
        500, показывать всего сколько новых, но отображаем только 500». С
        04.12.2026 отображается тоже всё: строки в пуле, предел — время.
        """
        for i in range(700):
            self.seen("N%d" % i, NOW - 10 - i, first_seen=NOW - 5)
        counts = self.tab_counts()
        self.assertEqual(700, counts["all"], "список не должен упираться в 500")
        self.assertEqual(700, counts["newAll"],
                         "таб «Новые» не показывает общее число новых")
        # Явный limit по-прежнему работает — это быстрый путь через буфер.
        self.assertEqual(500, self.lua.execute("""
        local _, shown = NspTopPlayers(DB, "lastSeen", NSP_CONST.MAX_ROWS, function(p)
            return TestVisible(p, NOW, "new")
        end)
        return shown
        """))

    def test_all_tab_has_no_number(self):
        """У «Все» числа нет: это размер базы, а не список."""
        # Проверяем по источнику: подпись таба «Все» — только ключ локали, без
        # числа. Через рендер это не поймать, не поднимая весь UI-стек.
        src = SOURCE.read_text(encoding="utf-8")
        line = [l for l in src.splitlines() if 'tactical.filters.all.label:SetText' in l]
        self.assertEqual(1, len(line), "подпись таба «Все» задаётся не один раз")
        self.assertNotIn("tabN", line[0],
                         "у таба «Все» осталось число: %s" % line[0].strip())

    def test_fresh_tab_is_new_plus_the_channel(self):
        """«Свежие» = новые + обмен + всё, что попало в 5-минутное окно.

        Решение владельца 27.11.2026: «Свежие это сумма новые + обмен и ещё что
        было до сессии». До правки «Свежие» были ТОЛЬКО окном времени и могли
        оказаться меньше каждой из вкладок, которые их составляют: за час в
        столице «Новые 900», «Обмен 400», «Свежие 60». Теперь «Свежие» —
        надмножество обеих.
        """
        # свои находки за сессию, но 20 минут назад: в 5-минутное окно не попадают
        for i in range(3):
            self.seen("Own%d" % i, NOW - 1200 - i, first_seen=NOW - 1200)
        # обмен за сессию, тоже давно
        for i in range(2):
            self.peer("Chan%d" % i, NOW - 1500 - i)
        # запись ПРОШЛОЙ сессии, но в пределах 5 минут — попадает по времени
        self.seen("Earlier", NOW - 60, first_seen=NOW - 90000)
        counts = self.tab_counts()
        self.assertEqual(3, counts["newAll"])
        self.assertEqual(2, counts["peern"])
        self.assertEqual(6, counts["fresh"],
                         "«Свежие» меньше суммы «Новые» + «Обмен»")
        self.assertGreaterEqual(counts["fresh"], counts["newAll"])
        self.assertGreaterEqual(counts["fresh"], counts["peern"])

    def test_counts_use_the_filter_argument_not_the_global_mode(self):
        """Счётчики считают все четыре режима за один проход."""
        for i in range(4):
            self.seen("S%d" % i, NOW - 10 - i)
        for i in range(2):
            self.peer("P%d" % i, NOW - 5 - i)
        self.g["TestTactical"]["filter"] = "peern"
        counts = self.tab_counts()
        self.assertEqual(6, counts["all"], "режим окна протёк в чужой счётчик")


if __name__ == "__main__":
    unittest.main()
