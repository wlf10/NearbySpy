"""Проба игрового календаря: `/nspy calprobe` → db.debug.calProbe (Lua 5.1).

Зачем тест: единственный точный источник дат событий — C_Calendar сервера, но
данные с сервера Forever не замерены. Проба читается из SavedVariables, поэтому
ошибка в разборе (потерянные дни, падение на первом же дне, отчёт не в
db.debug) невидима в чате — она всплывёт как «календарь пуст».

Проверяем:
  * без C_Calendar проба не падает, а пишет причину в rep.err;
  * дни с событиями попадают в отчёт с полями title/calType/holiday;
  * ошибка клиентского вызова попадает в rep.errors, а не роняет команду;
  * после OpenCalendar через 1.5 с снимается второй дамп (afterOpen);
  * отчёт лежит в db.debug.calProbe.

Запуск: python tests/test_cal_probe.py
"""
from pathlib import Path
import unittest

from lupa.lua51 import LuaRuntime

ADDON = Path(__file__).resolve().parents[1]
SOURCE = ADDON / "NearbySpy_AH.lua"

PRELUDE = """
QUEUE, MSGS, DB = {}, {}, {}
NOW_T = 1798200000
function time() return NOW_T end
function GetDB() return DB end
function P(m) MSGS[#MSGS + 1] = m end
function GetTime() return 0 end
C_Timer = {}
function C_Timer.After(d, fn) QUEUE[#QUEUE + 1] = fn end
function Drive()
    local n = 0
    while #QUEUE > 0 and n < 10 do
        local fn = table.remove(QUEUE, 1)
        fn()
        n = n + 1
    end
    return n
end
"""

CAL_PRELUDE = """
C_Calendar = {}
CAL_OPEN = 0
CAL_FAIL_DAY = nil
function C_Calendar.GetMonthInfo(off)
    if off == 0 then return { year = 2026, month = 12, numDays = 31, firstWeekday = 2 } end
    if off == 1 then return { year = 2027, month = 1, numDays = 31, firstWeekday = 5 } end
    error("month offset out of range")
end
CAL_EVENTS = {
    [0] = {
        [15] = { { title = "Праздник Зимнего Покрова", calendarType = "HOLIDAY", holiday = "Holiday" } },
        [22] = { { title = "Призыв к оружию: Ущелье Песни Войны", calendarType = "PVP", holiday = "" } },
    },
    [1] = {
        [1] = { { title = "Ярмарка Новолуния", calendarType = "HOLIDAY", holiday = "Holiday" } },
    },
}
function C_Calendar.GetNumDayEvents(off, day)
    if CAL_FAIL_DAY == day then error("boom") end
    local m = CAL_EVENTS[off]
    if m and m[day] then return #m[day] end
    return 0
end
function C_Calendar.GetDayEvent(off, day, i)
    return CAL_EVENTS[off][day][i]
end
function C_Calendar.OpenCalendar() CAL_OPEN = CAL_OPEN + 1 end
"""


def build(calendar=True):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    if calendar:
        lua.execute(CAL_PRELUDE)
    lua.execute(SOURCE.read_text(encoding="utf-8"))
    return lua


class CalProbeTests(unittest.TestCase):
    def test_without_calendar_api(self):
        lua = build(calendar=False)
        lua.execute("rep = NSP_AH.CalProbe()")
        self.assertTrue(lua.eval("rep.err ~= nil"), "без C_Calendar должна быть причина в rep.err")
        self.assertEqual(lua.eval("#rep.months"), 0)
        # отчёт всё равно записан в db.debug — иначе на сайте не отличить
        # «API нет» от «пробу не запускали»
        self.assertTrue(lua.eval("DB.debug ~= nil and DB.debug.calProbe ~= nil"))

    def test_events_from_days(self):
        lua = build()
        lua.execute("rep = NSP_AH.CalProbe()")
        self.assertEqual(lua.eval("#rep.months"), 2, "месяц 0 и 1 — третий отдаёт ошибку")
        self.assertEqual(lua.eval("rep.events_total"), 3)
        self.assertEqual(lua.eval("rep.months[1].year"), 2026)
        self.assertEqual(lua.eval("rep.months[1].month"), 12)
        self.assertEqual(lua.eval("rep.months[1].numDays"), 31)
        self.assertEqual(lua.eval("#rep.months[1].days"), 2)
        self.assertEqual(lua.eval("rep.months[1].days[1].d"), 15)
        self.assertEqual(lua.eval("rep.months[1].days[1].events[1].title"), "Праздник Зимнего Покрова")
        self.assertEqual(lua.eval("rep.months[1].days[1].events[1].calType"), "HOLIDAY")
        self.assertEqual(lua.eval("rep.months[1].days[2].events[1].calType"), "PVP")
        self.assertEqual(lua.eval("rep.months[2].days[1].events[1].title"), "Ярмарка Новолуния")
        # третий месяц (off=2) не отдал GetMonthInfo → ошибка в отчёте, не падение
        errs = lua.eval("table.concat(rep.errors, ' || ')")
        self.assertIn("GetMonthInfo(2)", errs, f"ошибка третьего месяца не записана: {errs}")
        # и сам отчёт сохранён в db.debug
        self.assertEqual(lua.eval("DB.debug.calProbe.events_total"), 3)

    def test_day_error_does_not_break_probe(self):
        lua = build()
        lua.execute("CAL_FAIL_DAY = 15")
        lua.execute("rep = NSP_AH.CalProbe()")
        errs = lua.eval("table.concat(rep.errors, ' || ')")
        self.assertIn("GetNumDayEvents(0,15)", errs, f"ошибка дня не записана: {errs}")
        # остальные дни всё равно собраны
        self.assertEqual(lua.eval("rep.months[1].days[1].d"), 22)
        self.assertEqual(lua.eval("rep.events_total"), 2)

    def test_second_dump_after_open_calendar(self):
        lua = build()
        lua.execute("rep = NSP_AH.CalProbe()")
        self.assertEqual(lua.eval("CAL_OPEN"), 1, "OpenCalendar должен вызываться")
        self.assertEqual(lua.eval("#QUEUE"), 1, "после OpenCalendar ставится отложенный дамп")
        lua.execute("Drive()")
        self.assertTrue(lua.eval("DB.debug.calProbe.afterOpen"), "второй дамп помечен afterOpen")
        self.assertTrue(lua.eval("DB.debug.calProbe.events_total >= 3"))


if __name__ == "__main__":
    unittest.main()
