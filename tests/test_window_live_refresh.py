"""Окно обновляется на лету: записи канала растут — вкладка растёт.

Жалоба владельца (29.11.2026): «в чате приходят сообщения что добавлены по 5
новых от разных пользователей, но вкладка обмен не увеличивается».

Причин было две, и обе тихие:

1. **Новая запись канала не попадала в буфер окна.** При создании записи
   `UpsertPlayer` звал `NspRecentTouch` под условием `observed`, а пакеты обмена
   приходят с `observe = false` — значит для них вызов не делался вовсе. В окне
   такие строки появлялись только после ПОЛНОЙ пересборки буфера (смена вкладки,
   повторное открытие), а до тех пор вкладка стояла на месте.
2. **Перерисовки на лету не было вообще.** `TacticalUpdate` вызывался из OnShow,
   клика по табу и галочки «все миры». Пока окно открыто, приход записей ничего
   не перерисовывал.

Тесты: сначала статическая проверка условий (баг был именно в условии), затем
поведение склейки перерисовки на настоящем коде.
"""

from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy.lua"


def upsert_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    return src[src.index("local function UpsertPlayer(db, data)"):
               src.index("-- Opt-in, realm-local peer exchange.")]


def code_only(block: str) -> str:
    """Блок без строк-комментариев.

    Считать по сырому тексту нельзя: комментарии цитируют те же вызовы
    (`NspRecentTouch(key, db.players[key])` в пояснении к правке), и проверка
    «вызов есть в обеих ветках» проходила бы на одном комментарии.
    """
    keep = []
    for line in block.splitlines():
        stripped = line.lstrip()
        if stripped.startswith("--"):
            continue
        # хвостовой комментарий тоже отрезаем
        cut = line.find("--")
        if cut >= 0:
            line = line[:cut]
        keep.append(line)
    return "\n".join(keep)


def repaint_block() -> str:
    src = SOURCE.read_text(encoding="utf-8")
    start = src.index("function NspRequestRepaint()")
    return src[start:src.index("\nend", start) + 4]


class BufferGetsPeerRowsTests(unittest.TestCase):
    """Запись канала обязана вставать в буфер окна при создании."""

    def test_touch_is_called_without_the_observed_guard(self):
        body = code_only(upsert_block())
        self.assertNotIn(
            "observed and NspRecentTouch", body,
            "создание записи канала снова отсекается условием observed: "
            "в окно такие строки попадут только после пересборки буфера")
        # Три пути записи: создание, своя встреча (observed) и ветка канала.
        self.assertEqual(3, body.count("NspRecentTouch(key"),
                         "буфер обновляется не во всех ветках записи")

    def test_repaint_is_requested_from_both_write_paths(self):
        body = code_only(upsert_block())
        self.assertEqual(2, body.count("NspRequestRepaint()"),
                         "перерисовка запрашивается не из обеих веток UpsertPlayer")


class RepaintCoalescingTests(unittest.TestCase):
    """Склейка: одна отложенная перерисовка на пачку записей."""

    def build(self, shown=True):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("""
        tactical = {}
        NSP_CONST = {REPAINT_DELAY = 2}
        SCHEDULED = {}
        C_Timer = {After = function(delay, fn) SCHEDULED[#SCHEDULED + 1] = {delay = delay, fn = fn} end}
        PAINTS = 0
        function TacticalUpdate() PAINTS = PAINTS + 1 end
        -- Видимость списка определяется вкладкой оболочки (своего окна нет).
        LIST_SHOWN = """ + ("true" if shown else "false") + """
        function NspPlayersShown() return LIST_SHOWN == true end
        """ + repaint_block() + "\nTestRequest = NspRequestRepaint\n")
        return lua, lua.globals()

    def run_scheduled(self, g):
        pending = g["SCHEDULED"]
        # снимаем очередь: каждый запланированный колбэк выполняется один раз
        items = [(pending[i]["fn"], pending[i]["delay"]) for i in range(1, len(pending) + 1)]
        for i in range(len(pending), 0, -1):
            del pending[i]
        for fn, _ in items:
            fn()
        return items

    def test_one_repaint_per_burst(self):
        self.lua, g = self.build()
        for _ in range(5):          # пачка из пяти записей подряд
            g["TestRequest"]()
        self.assertEqual(1, len(g["SCHEDULED"]), "перерисовка не склеилась")
        self.run_scheduled(g)
        self.assertEqual(1, g["PAINTS"])

    def test_second_burst_schedules_again(self):
        self.lua, g = self.build()
        g["TestRequest"]()
        self.run_scheduled(g)
        g["TestRequest"]()
        self.assertEqual(1, len(g["SCHEDULED"]), "после перерисовки склейка не сбросилась")

    def test_hidden_window_does_nothing(self):
        self.lua, g = self.build(shown=False)
        g["TestRequest"]()
        self.assertEqual(0, len(g["SCHEDULED"]),
                         "перерисовка планируется при скрытом окне — лишняя работа")

    def test_paint_is_skipped_if_window_hid_meanwhile(self):
        self.lua, g = self.build()
        g["TestRequest"]()
        self.lua.execute("LIST_SHOWN = false")
        self.run_scheduled(g)
        self.assertEqual(0, g["PAINTS"], "перерисовали окно, которое уже закрыто")

    def test_delay_comes_from_constants(self):
        self.lua, g = self.build()
        g["TestRequest"]()
        self.assertEqual(2, g["SCHEDULED"][1]["delay"])


if __name__ == "__main__":
    unittest.main()
