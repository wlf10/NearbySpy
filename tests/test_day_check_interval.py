"""Смена суток UTC проверяется раз в 30 секунд, а не на каждом тике.

Тик идёт раз в 2 с (NSP_CONST.TICK_SECONDS = 2). Проверка суток сидит в том же
цикле, что и скан неймплейтов, и её цена — вызов GetServerTime() на каждом
тике. Владелец решил (14.12.2026): проверять раз в 30 с (каждый 15-й тик) —
переключение в новый канал не обязано быть посекундным.

Тест держит два поведения:
  - на тиках, не кратных 15, PeerRejoin НЕ вызывается, даже если сутки сменились;
  - на 15-м тике — вызывается, и chanDay обновляется.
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
REJOINS = 0
function PeerRejoin() REJOINS = REJOINS + 1 return true end
peerStats = {}
-- таймер запоминает колбэк; тест дёргает его сам нужное число раз
NEXT = nil
C_Timer = { After = function(_, fn) NEXT = fn end }
"""


def run(ticks, day_change_at=None, wipe_debug=False, step=2, start_at=1000):
    """Прогнать `ticks` тиков по `step` секунд; day_change_at — на каком тике
    сменить сутки; wipe_debug — обнулять db.debug.ticks перед каждым тиком."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    chunk = (
        PRELUDE
        + tick_block()
        + "\npeerStats.chanDay = DAY\nNOW = %d\nScheduleTick()\n" % start_at
        + "for i = 1, %d do\n" % ticks
        + "  if %s == i then DAY = DAY + 1 end\n" % (day_change_at if day_change_at is not None else -1)
        + ("  DB.debug.ticks = nil\n" if wipe_debug else "")
        + "  local fn = NEXT; NEXT = nil; fn()\n"
        + "  NOW = NOW + %d\n" % step
        + "  if NEXT == nil then ScheduleTick() end\n"
        + "end\n"
        + "return { rejoins = tostring(REJOINS), ticks = tostring(peerStats.tick),\n"
        + "  dbTicks = tostring(DB.debug.ticks), chanDay = tostring(peerStats.chanDay) }\n"
    )
    res = lua.execute(chunk)
    return {k: str(res[k]) for k in ("rejoins", "ticks", "dbTicks", "chanDay")}


class DayCheckIntervalTest(unittest.TestCase):
    def test_schedule_does_not_depend_on_the_debug_counter(self):
        """Расписание не должно зависеть от db.debug.ticks.

        db.debug — наблюдаемое поле, его чистит prune по белому списку. Если
        ключ пропадёт (или сбросится), расписание не должно поехать: счётчик
        тиков для логики живёт в памяти (peerStats.tick).
        """
        out = run(ticks=16, day_change_at=3, wipe_debug=True)
        self.assertEqual(out["rejoins"], "1",
                         "при обнулении db.debug.ticks расписание сломалось: %s" % out)
        self.assertEqual(out["ticks"], "16", "peerStats.tick не досчитал: %s" % out)

    def test_no_check_before_30_seconds(self):
        # сутки сменились на 3-м тике (t=4 c); до 29-й секунды перецикла быть не должно
        out = run(ticks=14, day_change_at=3)
        self.assertEqual(out["rejoins"], "0",
                         "перецикл сработал раньше 30 с: %s" % out)

    def test_check_fires_after_30_seconds(self):
        out = run(ticks=16, day_change_at=3)
        self.assertEqual(out["rejoins"], "1",
                         "проверка суток не сработала после 30 с: %s" % out)
        self.assertEqual(out["chanDay"], "20802",
                         "chanDay не обновился после перецикла: %s" % out)

    def test_drifted_tick_does_not_shift_the_schedule(self):
        """Тик с дрейфом (3 с вместо 2) — расписание идёт по времени, а не по числу
        срабатываний: при шаге 3 с 30-секундная проверка наступает через 11 тиков,
        а не через 15."""
        out = run(ticks=12, day_change_at=1, step=3)
        self.assertEqual(out["rejoins"], "1",
                         "при дрейфующем тике расписание разъехалось: %s" % out)


if __name__ == "__main__":
    unittest.main(verbosity=2)
