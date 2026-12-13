#!/usr/bin/env python3
"""`/who` по клику в мире: hardware-событие вместо окна и лупы.

Гейт клиента отвечает только на настоящий игровой ввод. Клик по миру — уже
проверенное hardware-событие (PeerTryDrain по нему отправляет peer-канал десятки
тысяч раз без отказов), поэтому проба зовёт `/who` прямо из того же обработчика
`WorldFrame OnMouseDown`: если гейт пропускает вызов из hardware-контекста, скан
пойдёт без окна и без прицеливания в кнопку — игрок играет, каждый клик
отправляет один запрос.

Три маршрута, каждый проверяется своей серией:

  * `api`    — `C_FriendList.SendWho(q)`;
  * `parse`  — текст `/who q` в строку чата + `ChatEdit_ParseText(box, 1)`;
  * `button` — `Click()` по лупе (окно открывает `EnsureWhoVisible`).

Проверяется то, что иначе видно только в игре:

  * клик действительно отправляет ровно один запрос (двойной клик не дублирует);
  * молчание сервера повторяется ограниченное число раз и затем честно
    засчитывается как провал запроса, а не как «ответ»;
  * маршрут `parse` идёт именно через `ChatEdit_ParseText`, а не через уже
    измеренный `ChatEdit_SendText`;
  * вердикт — по серии, со счётчиком блокировок клиента на запрос.

Run: python tests/test_who_hw_click.py
"""
from pathlib import Path
import re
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
    start = SRC.index(f"function {name}(")
    end = SRC.index("\nend\n", start) + len("\nend\n")
    return SRC[start:end]


CHAT_BLOCK = block(START, END) + "\n" + func("WhoTestDistinctQueries")

PRELUDE = """
NOW = 5000
function time() return NOW end
math.random = function() return 0 end
DB = { debug = {} }
function GetDB() return DB end
SAID = {}
function P(msg) SAID[#SAID + 1] = tostring(msg) end
function D(msg) end
DEFERRED = {}
C_Timer = { After = function(delay, fn) DEFERRED[#DEFERRED + 1] = fn end }
function Pump(n)
    n = n or 1
    local done = 0
    while done < n and #DEFERRED > 0 do
        local fn = table.remove(DEFERRED, 1)
        fn()
        done = done + 1
    end
    return done
end
-- отправки маршрутов
API_WHO = {}
PARSED = {}
CLICKS = {}
ENSURED = 0
BOX_TEXT = nil
local box = {}
function box:SetText(text) BOX_TEXT = text end
function box:GetText() return BOX_TEXT end
function box:Show() end
function box:Hide() end
ChatFrame1EditBox = box
WhoFrameEditBox = box
C_FriendList = {
    SendWho = function(q) API_WHO[#API_WHO + 1] = tostring(q) end,
    SetWhoToUi = function() end,
}
function ChatEdit_ParseText(eb, send) PARSED[#PARSED + 1] = { text = eb:GetText(), send = send } end
LFGWhoListFrame = { WhoSearch = { Click = function(self, btn) CLICKS[#CLICKS + 1] = tostring(btn) end } }
function EnsureWhoVisible() ENSURED = ENSURED + 1 end
FinishWhoTestCleanup = function() end
whoScan = nil
HIDES = 0
function HideWhoFrame() HIDES = HIDES + 1 end
"""

HELPERS = """
WHOC_T = WHOC
function TestHwReply(num)
    if not WHOC.hw then return false end
    local t = WHOC.hw
    t.replies = t.replies + 1
    t.lastNum = num or 50
    local e = table.remove(t.awaiting, 1)
    if e and e.reply == nil then e.reply = true e.num = num or 50 end
    return true
end
function TestHwBlocked(n)
    DB.debug.blocked = DB.debug.blocked or {}
    DB.debug.blocked["SendWho()"] = (DB.debug.blocked["SendWho()"] or 0) + (n or 1)
end
function TestLog() return WHOC.hw and WHOC.hw.log or DB.debug.whoHw end
SHOW_HANDLERS = {}
WHO_FRAMES = {}
function MakeWhoFrame(name)
    local f = { name = name, hidden = 0 }
    function f:HookScript(event, fn) SHOW_HANDLERS[#SHOW_HANDLERS + 1] = fn end
    function f:Hide() self.hidden = self.hidden + 1 end
    _G[name] = f
    WHO_FRAMES[name] = f
    return f
end
function TestSuppress(untilT) WHOC.suppressUntil = untilT end
function FireShow()
    for _, fn in ipairs(SHOW_HANDLERS) do fn() end
end
"""


class Harness(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(PRELUDE + CHAT_BLOCK + HELPERS)
        self.g = self.lua.globals()

    def said(self):
        said = self.g.SAID
        return [said[i] for i in range(1, len(said) + 1)]

    def api_sent(self):
        api = self.g.API_WHO
        return [api[i] for i in range(1, len(api) + 1)]


class ApiRouteTests(Harness):
    def test_one_click_one_query_and_a_working_verdict(self):
        self.g.WHOC_T.HWStart("1-4 2 api")
        self.assertEqual(self.g.WHOC_T.hw.route, "api")
        self.g.WHOC_T.HWClick()                 # первый клик — первый запрос
        self.assertEqual(self.api_sent(), ["1-2"])
        self.assertTrue(self.g.TestHwReply(12))
        self.assertTrue(self.g.WHOC_T.hw.log[1].reply)
        self.g.WHOC_T.HWClick()                 # второй клик — второй запрос
        self.assertEqual(self.api_sent(), ["1-2", "3-4"])
        self.assertTrue(self.g.TestHwReply(7))
        self.g.WHOC_T.HWClick()                 # запросов больше нет — итог
        verdict = self.g.DB.debug.whoHwVerdict
        self.assertEqual((verdict.hits, verdict.sent), (2, 2))
        self.assertIn("РАБОТАЕТ", verdict.text)
        self.assertEqual(len(self.g.DB.debug.whoHw), 2)

    def test_one_query_per_click(self):
        self.g.WHOC_T.HWStart("1-100 3 api")
        self.g.WHOC_T.HWClick()
        self.assertEqual(len(self.api_sent()), 1)
        self.g.WHOC_T.HWClick()
        self.assertEqual(len(self.api_sent()), 2)

    def test_silent_queries_are_not_counted_as_answers(self):
        self.g.WHOC_T.HWStart("1-4 2 api")
        self.g.WHOC_T.HWClick()                 # клик ушёл, ответа нет
        self.g.TestHwBlocked(1)                 # и клиент отказал
        self.g.WHOC_T.HWClick()                 # следующий запрос
        self.g.WHOC_T.HWClick()                 # серия кончилась → итог
        verdict = self.g.DB.debug.whoHwVerdict
        self.assertEqual(verdict.hits, 0)
        self.assertEqual(verdict.sent, 2)
        self.assertIn("МЁРТВ", verdict.text)

    def test_hasw_refuses_while_a_scan_runs(self):
        self.lua.execute("whoScan = { suggest = true, sent = 0 }")
        self.g.WHOC_T.HWStart("1-4 2 api")
        self.assertIsNone(self.g.WHOC_T.hw)
        self.assertIn("останови скан", "|".join(self.said()))

    def test_cancel_by_repeating_the_command(self):
        self.g.WHOC_T.HWStart("1-4 2 api")
        self.g.WHOC_T.HWStart("1-4 2 api")
        self.assertIsNone(self.g.WHOC_T.hw)
        self.assertIn("отменена", "|".join(self.said()))


class BurstTests(Harness):
    def test_burst_sends_several_queries_per_click(self):
        # 1-100 на 4 запроса делится на окна по 25 уровней
        self.g.WHOC_T.HWStart("1-100 4 burst3")
        self.assertEqual(self.g.WHOC_T.hw.burst, 3)
        self.g.WHOC_T.HWClick()                 # первый — сразу в клике
        self.assertEqual(self.api_sent(), ["1-25"])
        self.g.Pump(1)                          # второй через HW_BURST_DELAY
        self.assertEqual(self.api_sent(), ["1-25", "26-50"])
        self.g.Pump(1)
        self.assertEqual(self.api_sent(), ["1-25", "26-50", "51-75"])
        # четвёртый запрос — уже следующей пачкой (следующим кликом)
        self.g.WHOC_T.HWClick()
        self.assertEqual(self.api_sent(), ["1-25", "26-50", "51-75", "76-100"])

    def test_verdict_splits_answers_by_position_in_the_burst(self):
        self.g.WHOC_T.HWStart("1-100 3 burst3")
        self.g.WHOC_T.HWClick()
        self.g.Pump(1)
        self.g.Pump(1)
        self.assertTrue(self.g.TestHwReply(5))   # ответ первому в пачке
        self.assertTrue(self.g.TestHwReply(6))   # и второму
        self.g.WHOC_T.HWClick()                  # итог
        verdict = self.g.DB.debug.whoHwVerdict
        self.assertIn("по позициям в пачке", verdict.text)
        self.assertEqual(verdict.byPos[1], 1)    # ответы получили 1-й и 2-й запрос пачки
        self.assertEqual(verdict.byPos[2], 1)
        self.assertEqual(verdict.posTotal[3], 1)


class WindowGuardTests(Harness):
    def test_show_is_hidden_only_inside_the_send_window(self):
        for name in ("WhoFrame", "LFGWhoListFrame", "LFGParentFrame"):
            self.g.MakeWhoFrame(name)
        self.g.WHOC_T.GuardAll()
        # внутри интервала после отправки — гасим
        self.g.TestSuppress(5003)
        self.g.FireShow()
        self.assertEqual(self.g.WHO_FRAMES["LFGParentFrame"].hidden, 1)
        self.assertEqual(self.g.DB.debug.whoShown, 1)
        # вне интервала — не трогаем (обычный поиск игрока и окно LFG работают)
        self.g.TestSuppress(4999)
        self.g.FireShow()
        self.assertEqual(self.g.WHO_FRAMES["LFGParentFrame"].hidden, 1)

    def test_player_window_is_not_hidden(self):
        # если окно открыл сам игрок (вне окна отправки), скан его не трогает:
        # HideIfOurs гасит только своё окно
        for name in ("WhoFrame", "LFGWhoListFrame", "LFGParentFrame"):
            self.g.MakeWhoFrame(name)
        self.g.WHOC_T.GuardAll()
        self.g.TestSuppress(0)                 # окно открыто не нами
        self.g.FireShow()
        self.assertEqual(self.g.WHO_FRAMES["WhoFrame"].hidden, 0)
        self.assertFalse(self.g.WHOC_T.winByUs)
        before = self.g.HIDES
        self.g.WHOC_T.HideIfOurs()             # таймерное скрытие — мимо
        self.assertEqual(self.g.HIDES, before)
        # а своё — гасим
        self.g.TestSuppress(5003)
        self.g.FireShow()
        self.g.WHOC_T.HideIfOurs()
        self.assertEqual(self.g.HIDES, before + 1)

    def test_guards_are_installed_once(self):
        self.g.MakeWhoFrame("WhoFrame")
        self.g.WHOC_T.GuardAll()
        self.g.WHOC_T.GuardAll()
        self.assertEqual(len(self.g.SHOW_HANDLERS), 1)


class RouteTests(Harness):
    def test_parse_route_goes_through_chat_edit_parse_text(self):
        self.g.WHOC_T.HWStart("1-4 2 parse")
        self.assertEqual(self.g.WHOC_T.hw.route, "parse")
        self.g.WHOC_T.HWClick()
        parsed = self.g.PARSED
        self.assertEqual(len(parsed), 1)
        self.assertEqual(parsed[1].text, "/who 1-2")
        self.assertEqual(parsed[1].send, 1)     # 1 = «выполнить команду»
        self.assertEqual(self.api_sent(), [])   # и не через SendWho

    def test_button_route_clicks_the_magnifier(self):
        self.g.WHOC_T.HWStart("1-4 2 button")
        self.g.WHOC_T.HWClick()
        self.assertEqual(self.g.CLICKS[1], "LeftButton")
        self.assertGreaterEqual(self.g.ENSURED, 1)


class ScanRouteTests(Harness):
    """Скан с маршрутом hw: запрос уходит со следующим кликом игрока."""

    def start_scan(self):
        self.lua.execute("""
whoScan = { route = "hw", sent = 0, step = 0, results = 0, added = 0, splits = 0,
            raceSplits = 0, zone = "Test", started = 1, total = 3 }
whoQueue = {}
Q = { lo = 1, hi = 1 }
function SaveScanState() end
function FinishZoneScan(reason) FINISHED = reason whoScan = nil end
""")
        self.g.WHOC_T.ScanArm(self.g.Q, "1-1")

    def test_click_before_the_interval_is_ignored(self):
        self.start_scan()
        self.g.WHOC_T.ScanClick()           # интервал ещё не вышел
        self.assertEqual(self.api_sent(), [])
        self.assertIsNotNone(self.g.whoScan.hwPending)

    def test_click_after_the_interval_sends_the_query(self):
        self.start_scan()
        self.lua.execute("Now_set = function() return 1 end")
        self.lua.execute("whoScan.hwReadyAt = 0")
        self.g.WHOC_T.ScanClick()
        self.assertEqual(self.api_sent(), ["1-1"])
        self.assertEqual(self.g.whoScan.sent, 1)
        self.assertIsNone(self.g.whoScan.hwPending)

    def test_reply_marks_the_query_answered(self):
        self.start_scan()
        self.lua.execute("whoScan.hwReadyAt = 0")
        self.g.WHOC_T.ScanClick()
        self.g.Q.answered = True
        self.g.Pump(1)                      # таймаут ответа: отменяется
        self.assertEqual(self.g.FINISHED if self.g.FINISHED else None, None)
        self.assertGreaterEqual(self.g.whoScan.sent, 1)

    def test_silence_rearms_the_same_query_then_stops(self):
        self.start_scan()
        self.lua.execute("whoScan.hwReadyAt = 0")
        self.g.WHOC_T.ScanClick()
        self.g.Pump(3)                      # напоминание, скрытие окна, таймаут ответа
        pending = self.g.whoScan.hwPending
        self.assertIsNotNone(pending)
        self.assertEqual(pending.query, "1-1")
        # исчерпали повторы — скан обязан остановиться, а не молчать
        for _ in range(4):
            self.lua.execute("if whoScan then whoScan.hwReadyAt = 0 end")
            if self.g.whoScan is None:
                break
            self.g.WHOC_T.ScanClick()
            self.g.Pump(3)
        self.assertIsNone(self.g.whoScan)
        self.assertIn("no replies", self.g.FINISHED)

    def test_other_routes_do_not_arm_the_click(self):
        self.lua.execute("""
whoScan = { route = "level", suggest = true, sent = 0, step = 0, zone = "T", started = 1 }
""")
        self.g.WHOC_T.ScanClick()
        self.assertEqual(self.api_sent(), [])


class WiringTests(unittest.TestCase):
    def test_every_hardware_input_feeds_the_probe(self):
        # у аддона только три источника настоящего ввода: ЛКМ, ПКМ и колесо.
        # События мира (цель/каст/лут) гейту не годятся — замерено на peer-канале.
        self.assertIn('WorldFrame:HookScript("OnMouseDown"', SRC)
        self.assertIn('WorldFrame:HookScript("OnMouseUp"', SRC)
        self.assertIn('WorldFrame:HookScript("OnMouseWheel"', SRC)
        self.assertIn('WHOC.Input("left")', SRC)
        self.assertIn('WHOC.Input((tonumber(delta) or 0) > 0 and "wheel_up" or "wheel_down")', SRC)
        self.assertIn("db.debug.hwTrig", SRC)

    def test_input_counter_is_kept_by_prune(self):
        self.assertIn("hwTrig = true,", SRC)
        self.assertIn("whoToUi = true,", SRC)
        self.assertIn("popupLog = true,", SRC)

    def test_scan_hides_the_search_window(self):
        # Флаг whoToUi не выставляется НИ В КАКУЮ СТОРОНУ: C_FriendList.SetWhoToUi —
        # защищённая функция who-системы, клиент блокирует аддон за её вызов
        # («действие, доступное только интерфейсу Blizzard», 13.12.2026).
        code_only = re.sub(r"--[^\n]*", "", SRC)
        self.assertNotIn("C_FriendList.SetWhoToUi", code_only,
                         "флаг whoToUi защищённый: трогать нельзя")
        self.assertIn('whoToUi = "not-set"', SRC)
        # окно поиска гасится своим перехватом показа, а не флагом
        self.assertIn("WHOC.GuardAll()", SRC)

    def test_show_is_intercepted_before_the_window_appears(self):
        # SetWhoToUi(false) клиент игнорирует, поэтому окно гасится на OnShow —
        # и только внутри интервала после нашей отправки, чтобы не ломать
        # обычный поиск игрока и окно LFG
        guard = func("WHOC.GuardAll")
        self.assertIn('HookScript("OnShow"', guard)
        self.assertIn("WHOC.suppressUntil", guard)
        self.assertIn('WHOC.WINDOWS = { "WhoFrame", "LFGWhoListFrame", "LFGParentFrame" }', SRC)
        scan_click = func("WHOC.ScanClick")
        self.assertIn("WHOC.GuardAll()", scan_click)
        self.assertIn("WHOC.suppressUntil = time() + 3", scan_click)

    def test_scheduled_hides_are_guarded(self):
        # ни один таймер скрытия не должен закрывать чужое окно
        scan_click = func("WHOC.ScanClick")
        self.assertIn("WHOC.HideIfOurs", scan_click)
        self.assertNotIn("C_Timer.After(0.4 + math.random() * 0.6, HideWhoFrame)", scan_click)

    def test_window_is_hidden_right_after_the_send(self):
        # клиент открывает окно поиска сам и SetWhoToUi игнорирует: гасим сразу
        # после отправки, а не только после ответа
        scan_click = func("WHOC.ScanClick")
        self.assertIn("WHOC.HideIfOurs", scan_click)
        self.assertIn("C_Timer.After(0.4 + math.random() * 0.6, WHOC.HideIfOurs)", scan_click)
        for name in ("WhoFrame", "LFGWhoListFrame", "LFGParentFrame"):
            self.assertIn('"' + name + '"', SRC)

    def test_empty_replies_fall_back_to_the_window(self):
        # если клиент с выключенным окном отдаёт 0 строк, скан обязан вернуть окно,
        # а не собирать ноль данных молча
        self.assertIn("открой окно поиска вручную", SRC,
                      "пустые ответы должны сообщаться словами, а не «починкой» флага")
        self.assertIn("клиент отдаёт пустые ответы", SRC)

    def test_slash_command_is_registered(self):
        self.assertIn('msg == "whohw" or msg:match("^whohw%s")', SRC)
        self.assertIn('WHOC.HWStart(msg:match("^whohw%s*(.*)$"))', SRC)
        # автоскан: /nspy who hw — маршрут клика в мире
        self.assertIn('or msg == "who hw"', SRC)
        self.assertIn('StartZoneScan(PlayerZone() or "?", true, mode, nil, forceNew, "hw")', SRC)

    def test_pump_arms_the_click_route(self):
        pump = func("PumpWhoQueue")
        self.assertIn('whoScan.route == "hw"', pump)
        self.assertIn("WHOC.ScanArm", pump)

    def test_world_click_drives_the_scan_too(self):
        self.assertIn("WHOC.ScanClick", SRC)
        self.assertIn("route ~= \"hw\"", SRC)

    def test_help_lists_the_scan_command(self):
        self.assertIn('"/nspy who", "/nspy who hw",', SRC)

    def test_reply_hook_counts_hw_series(self):
        self.assertIn("if WHOC.hw then", SRC)
        self.assertIn("ht.lastNum = num", SRC)

    def test_prune_whitelist_keeps_hw_counters(self):
        self.assertIn("whoHw = true, whoHwVerdict = true,", SRC)


if __name__ == "__main__":
    unittest.main(verbosity=2)
