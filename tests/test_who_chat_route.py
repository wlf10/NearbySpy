#!/usr/bin/env python3
"""Маршрут «/who текстом в чате»: аддон сам набирает команду И отправляет её.

Программная отправка /who заперта клиентским гейтом с билда 70291 (кнопка
лупы, её OnClick, C_FriendList.SendWho). Четвёртый маршрут — положить
"/who <фильтр>" в строку чата и отправить как обычную команду; отправку делает
`ChatEdit_SendText`, то есть ТОТ ЖЕ вызов, что и настоящий Enter, — физическая
клавиша не нужна.

Живой прогон 07.12.2026 показал главную ловушку: клиент применяет текст в строке
НЕ мгновенно. Шаг читал "/nspy whochat" (текст предыдущей команды) вместо
"/who 1-1", и проверка отбивала шаг — снаружи это выглядело как «текст набран,
но не отправлен». Поэтому отправка двухфазная: поставить текст, через кадр
прочитать обратно, при расхождении поставить снова (прямой SetText → штатное
ChatFrame_OpenChat), и только потом «нажать Enter».

Проверяется:

  * шаг уходит в чат и отправляется ровно один раз;
  * текст, применившийся с задержкой, доводится до отправки повтором (иначе
    игрок видит «набрал и не отправил»);
  * текст, который не лёг вообще, — НЕУДАЧА шага с причиной, а не тихий пропуск:
    иначе отправится предыдущая строка, а «ответ» будет старым списком;
  * вердикт по серии (одиночный ответ — бесплатный первый запрос гейта);
  * сторожевой таймер скана повторяет молчащий запрос и останавливает скан,
    вместо того чтобы выжечь весь план;
  * аргументы пробы чистятся.

Run: python tests/test_who_chat_route.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

SOURCE = Path(__file__).resolve().parents[1] / "NearbySpy.lua"
SRC = SOURCE.read_text(encoding="utf-8")

START = "-- ============ /who через ЧАТ"
END = "-- catch the server's anti-bot message"


def block(start_marker: str, end_marker: str) -> str:
    start = SRC.index(start_marker)
    end = SRC.index(end_marker, start)
    return SRC[start:end]


def func(name: str) -> str:
    """Одна функция целиком (от `function name(` до строки `end`)."""
    start = SRC.index(f"function {name}(")
    end = SRC.index("\nend\n", start) + len("\nend\n")
    return SRC[start:end]


CHAT_BLOCK = block(START, END) + "\n" + func("WhoTestDistinctQueries")

PRELUDE = """
NOW = 1000
function time() return NOW end
math.random = function() return 0 end   -- без джиттера: детерминированные паузы
DB = { debug = {} }
function GetDB() return DB end
SAID = {}
function P(msg) SAID[#SAID + 1] = tostring(msg) end
function D(msg) end                     -- debug-канал: вне debugMode молчит
DEFERRED = {}
C_Timer = { After = function(delay, fn) DEFERRED[#DEFERRED + 1] = fn end }
-- "ok"    — текст применяется сразу
-- "late"  — применяется со следующего тика (как в живом клиенте)
-- "never" — не применяется вовсе
SET_TEXT_MODE = "ok"
PENDING_TEXT = nil
OPENS = {}
SENDS = {}
BOX_TEXT = nil
local box = {}
function box:SetText(text)
    if SET_TEXT_MODE == "never" then return end
    if SET_TEXT_MODE == "late" then PENDING_TEXT = text return end
    BOX_TEXT = text
end
function box:GetText() return BOX_TEXT end
function box:Hide() HIDDEN = true end
function box:Show() end
ChatFrame1EditBox = box
function ChatFrame_OpenChat(text) OPENS[#OPENS + 1] = text box:SetText(text) end
function ChatEdit_SendText(eb, addHistory)
    SENDS[#SENDS + 1] = { text = eb:GetText(), history = addHistory }
end
-- применить отложенный текст и выполнить до n задач таймера
function Pump(n)
    n = n or 1
    local done = 0
    while done < n and #DEFERRED > 0 do
        local fn = table.remove(DEFERRED, 1)
        fn()
        -- отложенный текст становится виден СЛЕДУЮЩЕЙ попытке: ровно так ведёт
        -- себя клиент, у которого SetText применяется не в тот же миг
        if PENDING_TEXT then BOX_TEXT = PENDING_TEXT PENDING_TEXT = nil end
        done = done + 1
    end
    return done
end
-- окно /who: в файле WhoTestForceReopen local (определён выше блока), в срезе
-- его нет — подставляем такой же по смыслу, со счётчиком
WHO_SHOWN = false
REOPENS = 0
WhoFrame = { IsShown = function() return WHO_SHOWN end }
function WhoTestForceReopen() REOPENS = REOPENS + 1 WHO_SHOWN = true return 1, 1 end
-- скан и его завершение: в файле это local, здесь — глобалы
whoScan = nil
FINISHED = {}
function FinishZoneScan(reason) FINISHED[#FINISHED + 1] = tostring(reason) whoScan = nil end
"""

HELPERS = """
WHOC_T = WHOC   -- WHOC в файле local: наружу отдаём отдельной ссылкой
function TestProbe() return WHOC.probe end
function TestReply(sig, num)
    if not WHOC.probe then return false end
    WHOC.probe.replies = WHOC.probe.replies + 1
    WHOC.probe.lastSig = sig
    WHOC.probe.lastNum = num or 7
    return true
end
function TestBlocked(n)
    DB.debug.blocked = DB.debug.blocked or {}
    DB.debug.blocked["SendWho()"] = (DB.debug.blocked["SendWho()"] or 0) + (n or 1)
end
function TestSend(query)
    local res = { done = false }
    WHOC.Send(query, function(ok, info) res.done = true res.ok = ok res.info = info end)
    return res
end
"""


class Harness(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE + CHAT_BLOCK + HELPERS)
        self.g = self.lua.globals()

    def send_texts(self):
        sends = self.g.SENDS
        return [sends[i].text for i in range(1, len(sends) + 1)]

    def say(self):
        said = self.g.SAID
        return [said[i] for i in range(1, len(said) + 1)]


class SendTests(Harness):
    def test_one_send_per_query_after_the_text_lands(self):
        res = self.g.TestSend("10-15")
        self.assertFalse(res.done)            # синхронной отправки больше нет
        self.g.Pump(1)
        self.assertTrue(res.done, "шаг не завершился")
        self.assertTrue(res.ok, res.info)
        self.assertEqual(res.info, "/who 10-15")
        self.assertEqual(self.send_texts(), ["/who 10-15"])
        # второй аргумент ChatEdit_SendText — false: не копить запросы в истории чата
        self.assertFalse(self.g.SENDS[1].history)

    def test_text_that_lands_late_is_retried_and_then_sent(self):
        # ровно живой случай: SetText не применился сразу
        self.lua.execute('SET_TEXT_MODE = "late"')
        res = self.g.TestSend("1-1")
        self.g.Pump(1)                        # первая попытка: текст ещё не лёг
        self.assertEqual(self.send_texts(), [])
        self.assertFalse(res.done)
        self.g.Pump(1)                        # текст применился → отправка
        self.assertTrue(res.done, "повтор не довёл шаг до отправки")
        self.assertTrue(res.ok, res.info)
        self.assertEqual(self.send_texts(), ["/who 1-1"])

    def test_text_that_never_lands_is_a_failed_step_with_reason(self):
        self.lua.execute('SET_TEXT_MODE = "never"')
        res = self.g.TestSend("20-20")
        self.g.Pump(6)
        self.assertTrue(res.done)
        self.assertFalse(res.ok)
        self.assertIn("в строке", res.info)
        self.assertEqual(self.send_texts(), [])   # чужой текст не отправлен

    def test_no_chat_box_is_reported(self):
        self.lua.execute("ChatFrame1EditBox = nil")
        res = self.g.TestSend("1-1")
        self.assertTrue(res.done)
        self.assertFalse(res.ok)
        self.assertIn("строки чата", res.info)

    def test_missing_send_function_is_reported(self):
        self.lua.execute("ChatEdit_SendText = nil")
        res = self.g.TestSend("1-1")
        self.assertTrue(res.done)
        self.assertFalse(res.ok)
        self.assertIn("ChatEdit_SendText", res.info)


class QueryArgTests(Harness):
    def queries(self, arg):
        res = self.g.WHOC_T.Queries(arg)   # lupa: кортеж возвратов, 0-based
        queries = res[0]
        return [queries[i] for i in range(1, len(queries) + 1)], res[1]

    def test_default_is_distinct_levels(self):
        queries, gap = self.queries("")
        self.assertEqual(gap, 22)
        self.assertEqual(len(queries), 5)
        self.assertEqual(len(set(queries)), 5, queries)

    def test_range_is_split_into_distinct_windows(self):
        queries, gap = self.queries("10-15 4 25")
        self.assertEqual(gap, 25)
        self.assertEqual(len(queries), 4)
        self.assertEqual(len(set(queries)), 4, queries)

    def test_count_and_gap_are_clamped(self):
        queries, gap = self.queries("1-30 99 1")
        self.assertEqual(len(queries), 8)
        self.assertEqual(gap, 5)
        _, gap2 = self.queries("1-30 2 9999")
        self.assertEqual(gap2, 120)

    def test_reopen_keyword_is_parsed(self):
        res = self.g.WHOC_T.Queries("1-6 3 10 reopen")
        self.assertTrue(res[2], "ключевое слово reopen не распознано")
        res2 = self.g.WHOC_T.Queries("1-6 3 10")
        self.assertFalse(res2[2])

    def test_inverted_and_out_of_range_windows_are_ignored(self):
        queries, gap = self.queries("60-1 3 30")
        self.assertEqual(gap, 30)
        self.assertEqual(queries, ["1-1", "5-5", "10-10"])


class ProbeTests(Harness):
    def start_and_send(self, arg):
        """Стартовать серию и довести отправку первого шага."""
        self.g.WHOC_T.Start(arg)
        self.g.Pump(1)

    def test_series_reports_one_line_per_step_and_verdict(self):
        self.start_and_send("1-6 3 10")
        self.assertEqual(self.send_texts(), ["/who 1-2"])
        self.assertTrue(self.g.TestReply("a,b", 12))
        self.g.Pump(1)                     # закроет шаг 1 и начнёт шаг 2
        self.g.Pump(1)                     # досылает шаг 2
        self.assertEqual(self.send_texts(), ["/who 1-2", "/who 3-4"])
        self.assertTrue(self.g.TestReply("a,b,c", 30))
        self.g.Pump(1)                     # закроет шаг 2, начнёт шаг 3
        self.g.Pump(1)                     # досылает шаг 3
        self.assertEqual(self.send_texts(), ["/who 1-2", "/who 3-4", "/who 5-6"])
        self.g.Pump(1)                     # пауза истекла → закрыть шаг 3 → итог
        self.assertIsNone(self.g.TestProbe())
        said = "\n".join(self.say())
        self.assertIn("ОТВЕТ 12 строк", said)
        self.assertIn("ОТВЕТ 30 строк", said)
        verdict = self.g.DB.debug.whoChatVerdict
        self.assertEqual(verdict.sent, 3)
        self.assertEqual(verdict.hits, 2)
        self.assertIn("НЕСТАБИЛЕН", verdict.text)
        # каждый шаг записан в SV: чат-лога в клиенте нет
        self.assertEqual(len(self.g.DB.debug.whoChat), 3)

    def test_refused_send_is_not_counted_as_a_proof(self):
        self.lua.execute('SET_TEXT_MODE = "never"')
        self.g.WHOC_T.Start("1-4 2 10")
        self.g.Pump(12)
        self.assertIn("отправить не смог", "\n".join(self.say()))
        verdict = self.g.DB.debug.whoChatVerdict
        self.assertEqual(verdict.hits, 0)
        self.assertEqual(verdict.sent, 2)     # шаги были, но ни один не ушёл
        self.assertIn("МЁРТВ", verdict.text)

    def test_reopen_closes_the_window_before_each_send(self):
        # гейт принимает отправку только сразу после показа окна: окно обязано
        # закрываться перед каждым запросом, и состояние окна пишется в лог
        self.g.WHOC_T.Start("1-6 2 10 reopen")
        self.g.Pump(1)
        self.assertEqual(self.g.REOPENS, 1)
        log = self.g.WHOC_T.probe.log
        self.assertEqual(log[1].win, "open")     # окно показала сама команда
        self.assertIn("reopen", "|".join(self.say()))
        self.g.TestReply("a", 3)
        self.g.Pump(2)
        self.assertEqual(self.g.REOPENS, 2)      # и перед вторым запросом тоже

    def test_window_state_is_reported_when_it_stays_closed(self):
        self.lua.execute("WHO_SHOWN = false WhoTestForceReopen = function() return 0, 0 end")
        self.g.WHOC_T.Start("1-6 2 10 reopen")
        self.g.Pump(1)
        self.assertEqual(self.g.WHOC_T.probe.log[1].win, "closed")

    def test_cached_redraw_is_named_not_counted_as_proof(self):
        self.start_and_send("1-6 2 10")
        self.g.TestReply("x,y", 2)
        self.g.Pump(2)
        self.g.TestReply("x,y", 2)
        self.g.Pump(3)
        self.assertIn("перерисован кэш", "\n".join(self.say()))

    def test_all_answered_is_a_working_verdict(self):
        self.start_and_send("1-4 2 10")
        self.g.TestReply("one", 1)
        self.g.Pump(2)
        self.g.TestReply("two", 2)
        self.g.Pump(3)
        verdict = self.g.DB.debug.whoChatVerdict
        self.assertEqual((verdict.hits, verdict.sent), (2, 2))
        self.assertIn("РАБОТАЕТ", verdict.text)

    def test_blocked_counter_is_attributed_to_the_step(self):
        self.start_and_send("1-4 2 10")
        self.g.TestBlocked(2)          # клиент отказал на этом шаге
        self.g.TestReply("one", 1)
        self.g.Pump(2)
        self.g.TestReply("two", 2)
        self.g.Pump(3)
        log = self.g.DB.debug.whoChat
        self.assertEqual(log[1].blocked, 2)
        self.assertEqual(log[2].blocked, 0)
        self.assertIn("блокировок клиента 2", "\n".join(self.say()))

    def test_cancel_by_repeating_the_command(self):
        self.g.WHOC_T.Start("1-6 3 10")
        self.g.WHOC_T.Start("1-6 3 10")
        self.assertIsNone(self.g.TestProbe())
        self.assertIn("проба отменена", "\n".join(self.say()))

    def test_probe_is_refused_while_a_scan_runs(self):
        self.lua.execute("whoScan = { route = 'chat', sent = 0 }")
        self.g.WHOC_T.Start("1-6 3 10")
        self.assertIsNone(self.g.TestProbe())
        self.assertEqual(self.send_texts(), [])


class WiringTests(unittest.TestCase):
    """Связка в движке скана: маршрут обязан быть виден снаружи."""

    def test_chat_route_is_gone_from_the_scan_engine(self):
        # маршрут измерен как запертый клиентом: в движке скана его быть не должно,
        # иначе он тихо живёт мёртвым кодом
        pump = func("PumpWhoQueue")
        self.assertNotIn('whoScan.route == "chat"', pump)
        self.assertNotIn("WHOC.ScanStep", pump)
        self.assertNotIn("WHOC.ScanStep", SRC)

    def test_send_really_presses_enter(self):
        # регрессия «набрал текст, но не отправил»: отправка обязана быть в коде,
        # и до неё должно доходить повторными попытками положить текст
        send = func("WHOC.Send")
        self.assertIn("ChatEdit_SendText", send)
        self.assertIn("WHOC.PUT_TRIES", send)

    def test_only_the_probe_stays_after_the_route_was_measured_dead(self):
        # маршрут закрыт клиентом (ADDON_ACTION_BLOCKED на SendWho даже при
        # закрытом окне), поэтому автоматического скана и строк в справке нет
        self.assertIn('msg == "whochat" or msg:match("^whochat%s")', SRC)
        self.assertNotIn('or msg == "who chat"', SRC)
        self.assertNotIn('StartZoneScan(PlayerZone() or "?", true, mode, nil, forceNew, "chat")', SRC)
        self.assertNotIn('"/nspy who chat"', SRC)

    def test_assisted_mode_does_not_reopen_the_window_from_code(self):
        # замер 07.12.2026: программное hide→show перед кликом ломает отправку
        # (клик блокируется), показ окна должен делать сам игрок
        pump = func("PumpWhoQueue")
        self.assertNotIn("WhoTestForceReopen()", pump)
        self.assertNotIn("whoScan.reopened", pump)

    def test_route_field_carries_only_the_world_click_route(self):
        # поле route вернулось вместе с маршрутом "hw" (клик в мире), а чат-маршрут
        # по-прежнему отсутствует
        self.assertIn("route = whoScan.route", func("SaveScanState"))
        self.assertIn("route = route or nil", func("StartZoneScan"))
        self.assertNotIn('"chat"', func("StartZoneScan"))

    def test_reply_hook_feeds_the_probe(self):
        self.assertIn("if WHOC.probe then", SRC)
        self.assertIn("WHOC.probe.lastSig", SRC)


if __name__ == "__main__":
    unittest.main(verbosity=2)
