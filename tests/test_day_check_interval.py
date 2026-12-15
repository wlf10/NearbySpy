"""Смена суток UTC проверяется раз в 30 секунд, а не на каждом тике.

Тик идёт раз в 2 с (NSP_CONST.TICK_SECONDS = 2). Проверка суток сидит в том же
цикле, что и скан неймплейтов, и её цена — вызов GetServerTime() на каждом
тике. Владелец решил (14.12.2026): проверять раз в 30 с (каждый 15-й тик) —
переключение в новый канал не обязано быть посекундным.

После рефакторинга канала (15.12.2026) вся логика «канал жив? / сутки
сменились? / пора повторить?» живёт в машине NspChanEnsure; тик только зовёт
её раз в 30 с. Этот файл держит именно расписание, а сама машина проверяется в
tests/test_peer_chan_machine.py.
"""
import unittest
from pathlib import Path

from lupa.lua51 import LuaRuntime

SOURCE = (Path(__file__).resolve().parents[1] / "NearbySpy.lua").read_text(encoding="utf-8")


def tick_block() -> str:
    start = SOURCE.index("local function ScheduleTick()")
    end = SOURCE.index("local function CountPlayers()", start)
    return SOURCE[start:end]


PRELUDE = """
NSP_CONST = { TICK_SECONDS = 2, GUILD_REFRESH = 3600 }
newThisSession = 0
DB = { players = {}, debug = { ticks = 0, src = {} } }
function GetDB() return DB end
NOW = 1000
function time() return NOW end
function D(src, ...) end
function DbgErr(src, err) end
function ScanNameplates() return 0, 0 end
function EnsureNameplates() end
function RequestGuildRoster() end
function PlayerZone() return "?" end
function PlayerZoneId() return 0 end
NSP_JOURNAL = nil
DAY = 20801
function PeerDayKey() return DAY end
function PeerChannelName() return "nspyg1ua" end
peerStats = {}
-- машина канала: считаем вызовы, поведение машины проверяется отдельно
ENSURE_AT = {}
function NspChanEnsure(force) ENSURE_AT[#ENSURE_AT + 1] = NOW; return true end
-- таймер запоминает колбэк; тест дёргает его сам нужное число раз
NEXT = nil
C_Timer = { After = function(_, fn) NEXT = fn end }
"""


def run(ticks, day_change_at=None, wipe_debug=False, step=2, start_at=1000):
    """Прогнать `ticks` тиков по `step` секунд.

    day_change_at — на каком тике сменить сутки; wipe_debug — обнулять
    db.debug.ticks перед каждым тиком.
    """
    lua = LuaRuntime(unpack_returned_tuples=True)
    chunk = (
        PRELUDE
        + tick_block()
        + "\nNOW = %d\nScheduleTick()\n" % start_at
        + "for i = 1, %d do\n" % ticks
        + "  if %s == i then DAY = DAY + 1 end\n" % (day_change_at if day_change_at is not None else -1)
        + ("  DB.debug.ticks = nil\n" if wipe_debug else "")
        + "  local fn = NEXT; NEXT = nil; fn()\n"
        + "  NOW = NOW + %d\n" % step
        + "  if NEXT == nil then ScheduleTick() end\n"
        + "end\n"
        + "local gap = 999\n"
        + "for i = 2, #ENSURE_AT do local d = ENSURE_AT[i] - ENSURE_AT[i-1]; if d < gap then gap = d end end\n"
        + "return { ensures = tostring(#ENSURE_AT), gap = tostring(gap),\n"
        + "  first = tostring(ENSURE_AT[1]), last = tostring(ENSURE_AT[#ENSURE_AT]),\n"
        + "  ticks = tostring(peerStats.tick), dbTicks = tostring(DB.debug.ticks) }\n"
    )
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("ensures", "gap", "first", "last", "ticks", "dbTicks")}


class DayCheckIntervalTest(unittest.TestCase):
    def test_schedule_does_not_depend_on_the_debug_counter(self):
        """Расписание не должно зависеть от db.debug.ticks.

        db.debug — наблюдаемое поле, его чистит prune по белому списку. Если
        ключ пропадёт (или сбросится), расписание не должно поехать: счётчик
        тиков для логики живёт в памяти (peerStats.tick).
        """
        out = run(ticks=16, day_change_at=3, wipe_debug=True)
        self.assertEqual(out["ensures"], "2",
                         "при обнулении db.debug.ticks расписание сломалось: %s" % out)
        self.assertGreaterEqual(out["gap"], "30", "интервал между проверками < 30 с: %s" % out)
        self.assertEqual(out["ticks"], "16", "peerStats.tick не досчитал: %s" % out)

    def test_no_check_before_30_seconds(self):
        # стартовый вызов в t=0, а до 29-й секунды машину канала больше не дёргаем
        out = run(ticks=14)
        self.assertEqual(out["ensures"], "1",
                         "проверка канала сработала раньше 30 с: %s" % out)

    def test_check_fires_after_30_seconds(self):
        out = run(ticks=16)
        self.assertEqual(out["ensures"], "2",
                         "проверка канала не сработала после 30 с: %s" % out)
        self.assertEqual(out["gap"], "30", "интервал проверки не 30 с: %s" % out)

    def test_drifted_tick_does_not_shift_the_schedule(self):
        """Тик с дрейфом (3 с вместо 2) — расписание идёт по времени, а не по
        числу срабатываний: при шаге 3 с 30-секундная проверка наступает через
        11 тиков, а не через 15."""
        out = run(ticks=12, step=3)
        self.assertGreaterEqual(out["ensures"], "2",
                                "при дрейфующем тике расписание разъехалось: %s" % out)
        self.assertGreaterEqual(out["gap"], "30",
                                "при дрейфе интервал между проверками < 30 с: %s" % out)


if __name__ == "__main__":
    unittest.main(verbosity=2)
